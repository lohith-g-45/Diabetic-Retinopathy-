import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart' as plain;

import 'package:dr_screening_app/db/database_codec.dart';
import 'package:dr_screening_app/db/database_key_store.dart';

/// How a [StandInCodec] export should misbehave.
enum StandInFault {
  none,

  /// Writes half of the file, then throws (power loss / crash in the middle of the copy).
  interruptedHalfWritten,

  /// Writes a complete copy, but with one row missing (a copy that does not match the original).
  dropsARow,

  /// Writes a complete copy that does not look encrypted.
  notEncrypted,
}

/// A test double for [SqlCipherCodec]. Real SQLCipher cannot run in unit tests (it needs the Android/iOS
/// native library), so this keeps the same interface and the same RULES, on top of the desktop SQLite that
/// `sqflite_common_ffi` provides:
///
///  * an "encrypted" file is an ordinary SQLite file whose header `application_id` holds a number derived
///    from the key (the proof that the key fits). The header travels with the file, so renaming it is safe;
///  * opening such a file with no key, or with a different key, FAILS and changes nothing;
///  * `exportPlainToEncrypted` writes a new file (`VACUUM INTO`) and stamps it with the key proof;
///  * `looksEncrypted` is true only for stamped files.
///
/// It does NOT encrypt any bytes. What it lets the tests exercise is the real orchestration code
/// (copy, verify, rename, rollback, interrupted copy, wrong/lost key). The real codec is covered by
/// integration_test/encryption_device_test.dart, to be run on a phone.
class StandInCodec extends DatabaseCodec {
  StandInCodec({this.fault = StandInFault.none});

  StandInFault fault;

  int exportCalls = 0;

  /// The proof stored in the file header for [key]: positive, never 0.
  static int proofFor(String key) {
    final bytes = sha256.convert(utf8.encode(key)).bytes;
    final n = ((bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3]) & 0x7fffffff;
    return n == 0 ? 1 : n;
  }

  Future<int> _applicationId(String path) async {
    final db = await plain.openDatabase(path, readOnly: true);
    try {
      return (await db.rawQuery('PRAGMA application_id')).first.values.first as int;
    } finally {
      await db.close();
    }
  }

  @override
  Future<plain.Database> open(
    String path, {
    String? key,
    int? version,
    plain.OnDatabaseConfigureFn? onConfigure,
    plain.OnDatabaseCreateFn? onCreate,
    plain.OnDatabaseVersionChangeFn? onUpgrade,
    bool readOnly = false,
  }) async {
    final existed = await File(path).exists();
    if (existed) {
      final proof = await _applicationId(path);
      if (key == null && proof != 0) throw StateError('file is not a database (it is encrypted)');
      if (key != null && proof != proofFor(key)) throw StateError('file is not a database (wrong key)');
    }
    final db = await plain.openDatabase(
      path,
      version: version,
      onConfigure: onConfigure,
      onCreate: onCreate,
      onUpgrade: onUpgrade,
      readOnly: readOnly && existed,
    );
    if (!existed && key != null) {
      await db.execute('PRAGMA application_id = ${proofFor(key)}'); // a new encrypted database: stamp it
    }
    return db;
  }

  @override
  Future<void> exportPlainToEncrypted({required String plainPath, required String encryptedPath, required String key}) async {
    exportCalls++;
    if (await File(encryptedPath).exists()) throw StateError('the target must not exist');

    if (fault == StandInFault.interruptedHalfWritten) {
      final bytes = await File(plainPath).readAsBytes();
      await File(encryptedPath).writeAsBytes(bytes.sublist(0, bytes.length ~/ 2));
      throw const FileSystemException('simulated crash in the middle of the copy');
    }

    final source = await plain.openDatabase(plainPath, readOnly: true);
    try {
      final escaped = encryptedPath.replaceAll("'", "''");
      await source.execute("VACUUM INTO '$escaped'");
    } finally {
      await source.close();
    }

    final copy = await plain.openDatabase(encryptedPath);
    try {
      if (fault != StandInFault.notEncrypted) await copy.execute('PRAGMA application_id = ${proofFor(key)}');
      if (fault == StandInFault.dropsARow) {
        await copy.execute('DELETE FROM patients WHERE id = (SELECT MIN(id) FROM patients)');
      }
    } finally {
      await copy.close();
    }
  }

  @override
  Future<bool> looksEncrypted(String path) async {
    if (!await File(path).exists()) return false;
    try {
      return await _applicationId(path) != 0;
    } catch (_) {
      return false;
    }
  }
}

/// A key store held in memory, with switches to simulate a broken or empty Keystore.
class FakeKeyStore extends DatabaseKeyStore {
  FakeKeyStore({this.stored, this.readThrows = false, this.writeThrows = false});

  String? stored;
  bool readThrows;
  bool writeThrows;
  int writes = 0;
  int reads = 0;

  @override
  Future<String?> read() async {
    reads++;
    if (readThrows) throw StateError('secure storage unavailable');
    return stored;
  }

  @override
  Future<void> write(String key) async {
    if (writeThrows) throw StateError('secure storage unavailable');
    writes++;
    stored = key;
  }
}
