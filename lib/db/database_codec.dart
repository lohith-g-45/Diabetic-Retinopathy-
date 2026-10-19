import 'dart:io';

import 'package:sqflite/sqflite.dart' as plain;
import 'package:sqflite_sqlcipher/sqflite.dart' as cipher;

/// The way a database file is opened. Two real implementations exist:
///  * [PlainSqfliteCodec]: the original unencrypted database (also used by every unit test);
///  * [SqlCipherCodec]: an encrypted database (SQLCipher), used by the app once its data is encrypted.
/// Unit tests cannot run real SQLCipher, so the migration logic is tested against a stand-in
/// that implements this same interface (test/support/stand_in_codec.dart).
abstract class DatabaseCodec {
  const DatabaseCodec();

  /// Opens (creating it if missing) the database at [path]. [key] is the encryption key, or null
  /// for an unencrypted file. With a wrong key an implementation must either throw here or throw on
  /// the first query - callers verify with a query straight after opening ([canOpen] does that).
  Future<plain.Database> open(
    String path, {
    String? key,
    int? version,
    plain.OnDatabaseConfigureFn? onConfigure,
    plain.OnDatabaseCreateFn? onCreate,
    plain.OnDatabaseVersionChangeFn? onUpgrade,
    bool readOnly = false,
  });

  /// Writes an encrypted copy of the unencrypted database at [plainPath] to the NEW file
  /// [encryptedPath] (which must not exist): schema, data and user_version. The source is not modified.
  Future<void> exportPlainToEncrypted({
    required String plainPath,
    required String encryptedPath,
    required String key,
  });

  /// True if the file at [path] cannot be read as an ordinary unencrypted SQLite database.
  Future<bool> looksEncrypted(String path);

  /// True if the database at [path] can be opened with [key] AND answers a query. A wrong key, a
  /// damaged file or a missing file all give false. Never throws.
  Future<bool> canOpen(String path, {String? key}) async {
    plain.Database? db;
    try {
      db = await open(path, key: key, readOnly: true);
      await db.rawQuery('SELECT count(*) FROM sqlite_master');
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        await db?.close();
      } catch (_) {}
    }
  }
}

/// The unencrypted database, through the ordinary sqflite plugin (or whatever `databaseFactory`
/// is set to, which is how the unit tests run on a desktop SQLite).
class PlainSqfliteCodec extends DatabaseCodec {
  const PlainSqfliteCodec();

  @override
  Future<plain.Database> open(
    String path, {
    String? key,
    int? version,
    plain.OnDatabaseConfigureFn? onConfigure,
    plain.OnDatabaseCreateFn? onCreate,
    plain.OnDatabaseVersionChangeFn? onUpgrade,
    bool readOnly = false,
  }) {
    if (key != null) throw ArgumentError('PlainSqfliteCodec cannot open an encrypted database');
    return plain.openDatabase(
      path,
      version: version,
      onConfigure: onConfigure,
      onCreate: onCreate,
      onUpgrade: onUpgrade,
      readOnly: readOnly,
    );
  }

  @override
  Future<void> exportPlainToEncrypted({required String plainPath, required String encryptedPath, required String key}) =>
      throw UnsupportedError('PlainSqfliteCodec cannot encrypt');

  @override
  Future<bool> looksEncrypted(String path) async => !await hasSqliteHeader(path);
}

/// An encrypted database through SQLCipher (the `sqflite_sqlcipher` plugin).
///
/// NOT exercised by the unit tests (SQLCipher needs the Android/iOS native library). It is covered
/// by integration_test/encryption_device_test.dart, which is meant to be run on a phone.
class SqlCipherCodec extends DatabaseCodec {
  const SqlCipherCodec();

  @override
  Future<plain.Database> open(
    String path, {
    String? key,
    int? version,
    plain.OnDatabaseConfigureFn? onConfigure,
    plain.OnDatabaseCreateFn? onCreate,
    plain.OnDatabaseVersionChangeFn? onUpgrade,
    bool readOnly = false,
  }) {
    return cipher.openDatabase(
      path,
      password: key, // null / empty = an ordinary unencrypted file
      version: version,
      onConfigure: onConfigure,
      onCreate: onCreate,
      onUpgrade: onUpgrade,
      readOnly: readOnly,
    );
  }

  /// SQLCipher's documented export: attach the new encrypted file with its key, copy everything with
  /// `sqlcipher_export`, then carry over `user_version` and the AUTOINCREMENT counters (the export copies
  /// rows, and an insert of explicit ids would otherwise leave a counter lower than before, so deleted ids
  /// could be reused).
  @override
  Future<void> exportPlainToEncrypted({required String plainPath, required String encryptedPath, required String key}) async {
    final db = await cipher.openDatabase(plainPath); // no password: the original, unencrypted file
    try {
      final userVersion = (await db.rawQuery('PRAGMA user_version')).first.values.first as int;
      // the path and key are program-generated (a file path and 64 hex characters), never user input
      await db.execute("ATTACH DATABASE '${_quote(encryptedPath)}' AS encrypted KEY '${_quote(key)}'");
      try {
        await db.rawQuery("SELECT sqlcipher_export('encrypted')");
        await db.execute('PRAGMA encrypted.user_version = $userVersion');
        final hasSequence = (await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'sqlite_sequence'")).isNotEmpty;
        if (hasSequence) {
          await db.execute('DELETE FROM encrypted.sqlite_sequence');
          await db.execute('INSERT INTO encrypted.sqlite_sequence SELECT name, seq FROM main.sqlite_sequence');
        }
      } finally {
        await db.execute('DETACH DATABASE encrypted');
      }
    } finally {
      await db.close();
    }
  }

  @override
  Future<bool> looksEncrypted(String path) async => !await hasSqliteHeader(path);

  static String _quote(String s) => s.replaceAll("'", "''");
}

/// True if the file starts with the ordinary SQLite header "SQLite format 3\0" (so it is NOT encrypted).
Future<bool> hasSqliteHeader(String path) async {
  final file = File(path);
  if (!await file.exists()) return false;
  final raf = await file.open();
  try {
    final head = await raf.read(16);
    const magic = [0x53, 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20, 0x66, 0x6f, 0x72, 0x6d, 0x61, 0x74, 0x20, 0x33, 0x00];
    if (head.length < 16) return false;
    for (var i = 0; i < 16; i++) {
      if (head[i] != magic[i]) return false;
    }
    return true;
  } finally {
    await raf.close();
  }
}
