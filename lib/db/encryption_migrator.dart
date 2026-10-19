import 'dart:io';

import 'package:path/path.dart' as p;

import '../utils/app_log.dart';
import 'database_codec.dart';
import 'database_fingerprint.dart';
import 'database_key_store.dart';

enum EncryptionStatus {
  /// The patient database file is encrypted.
  encrypted,

  /// The database is NOT encrypted (see [DatabasePlan.reason]). The app still works and shows this in Settings.
  notEncrypted,

  /// An encrypted database exists but cannot be opened (key lost or wrong). The app must NOT continue as if
  /// the data were gone, and must never create an empty database over it.
  blocked,
}

/// Fixed reason codes (never contain patient data or key material).
abstract final class EncryptionReason {
  static const String keyMissing = 'key_missing';
  static const String wrongKey = 'wrong_key';
  static const String keystoreUnavailable = 'keystore_unavailable';
  static const String migrationFailed = 'migration_failed';
  static const String verificationFailed = 'verification_failed';
}

/// Which file to open, how, and with which key. Produced once at start-up by [EncryptionMigrator.prepare].
class DatabasePlan {
  const DatabasePlan({
    required this.path,
    required this.codec,
    required this.status,
    this.key,
    this.reason,
    this.oldCopyExists = false,
  });

  final String path;
  final DatabaseCodec codec;

  /// The encryption key, or null when the file is not encrypted. Never log or display it.
  final String? key;
  final EncryptionStatus status;

  /// An [EncryptionReason] code when [status] is not [EncryptionStatus.encrypted].
  final String? reason;

  /// A kept copy of the old UNENCRYPTED database exists (see [EncryptionMigrator.oldCopyPrefix]).
  final bool oldCopyExists;
}

/// Moves the patient database from an unencrypted file to an encrypted one, safely.
///
/// Files, in the database folder ([directory]):
///  * `dr_screening_app.db` - the original, unencrypted database (the source of truth until verified);
///  * `dr_screening_app_enc.db.tmp` - the encrypted copy while it is being written and checked;
///  * `dr_screening_app_enc.db` - the verified encrypted database. It only ever appears by renaming a
///    verified `.tmp`, so any file with this name is complete;
///  * `dr_screening_app.db.pre_encryption.bak` - the old unencrypted file, KEPT after a verified migration
///    until the user deletes it explicitly. It is never deleted automatically.
///
/// Crash safety: an interrupted copy leaves only the `.tmp` (deleted and redone next start) and the intact
/// original. If the app dies between "rename .tmp to .enc.db" and "move the original to .bak", the next start
/// finds both and finishes the job.
///
/// What is NEVER done: creating an empty database where an encrypted one exists but cannot be opened, deleting
/// the original before the copy is verified, deleting the old copy without the user asking.
class EncryptionMigrator {
  EncryptionMigrator({
    required this.directory,
    required this.codec,
    required this.plainCodec,
    required this.keyStore,
    this.plainName = 'dr_screening_app.db',
    this.encryptedName = 'dr_screening_app_enc.db',
  });

  final String directory;

  /// Opens encrypted files (and creates the migrated copy).
  final DatabaseCodec codec;

  /// Opens the original unencrypted file.
  final DatabaseCodec plainCodec;
  final DatabaseKeyStore keyStore;
  final String plainName;
  final String encryptedName;

  String get plainPath => p.join(directory, plainName);
  String get encryptedPath => p.join(directory, encryptedName);
  String get _tmpPath => '$encryptedPath.tmp';

  /// Everything kept from the old unencrypted database starts with this (the .bak and its side files).
  String get oldCopyPrefix => '$plainName.pre_encryption.bak';
  String get _backupPath => p.join(directory, oldCopyPrefix);

  Future<DatabasePlan> prepare() async {
    // An interrupted earlier copy: it was never trusted, so it is simply thrown away.
    await _deleteWithSideFiles(_tmpPath);

    if (await File(encryptedPath).exists()) return _openExisting();

    final hasPlain = await File(plainPath).exists();

    // 1. a key, from the Keystore. If that is impossible the database stays unencrypted - visibly.
    final String key;
    try {
      key = await keyStore.readOrCreate();
    } catch (e) {
      AppLog.w('database key unavailable', error: e);
      return _plain(EncryptionReason.keystoreUnavailable);
    }

    // 2. fresh install: nothing to migrate, the database will be created encrypted.
    if (!hasPlain) {
      return DatabasePlan(path: encryptedPath, codec: codec, key: key, status: EncryptionStatus.encrypted, oldCopyExists: await oldCopyExists());
    }

    // 3. an existing unencrypted database: copy, verify, only then switch.
    try {
      await codec.exportPlainToEncrypted(plainPath: plainPath, encryptedPath: _tmpPath, key: key);
      final problem = await _verify(key);
      if (problem != null) {
        await _deleteWithSideFiles(_tmpPath);
        // [problem] names tables and counts only (never row content), and the helper keeps one line of it
        AppLog.w('encrypted copy failed verification', error: problem);
        return _plain(EncryptionReason.verificationFailed);
      }
      await File(_tmpPath).rename(encryptedPath); // atomic: from here on a complete encrypted database exists
    } catch (e, st) {
      AppLog.w('encrypt database', error: e, stack: st);
      await _deleteWithSideFiles(_tmpPath);
      return _plain(EncryptionReason.migrationFailed);
    }
    await _keepOldCopy(); // best effort; if it fails, the next start finishes it
    return DatabasePlan(path: encryptedPath, codec: codec, key: key, status: EncryptionStatus.encrypted, oldCopyExists: await oldCopyExists());
  }

  /// An encrypted database already exists: it needs its key, and it must open with it.
  Future<DatabasePlan> _openExisting() async {
    final String? key;
    try {
      key = await keyStore.read();
    } catch (e) {
      AppLog.w('database key unreadable', error: e);
      return _blocked(EncryptionReason.keyMissing);
    }
    if (key == null || key.isEmpty) return _blocked(EncryptionReason.keyMissing);
    if (!await codec.canOpen(encryptedPath, key: key)) return _blocked(EncryptionReason.wrongKey);

    // A crash between the two renames leaves the original next to a verified encrypted database.
    if (await File(plainPath).exists()) await _keepOldCopy();
    return DatabasePlan(path: encryptedPath, codec: codec, key: key, status: EncryptionStatus.encrypted, oldCopyExists: await oldCopyExists());
  }

  DatabasePlan _plain(String reason) => DatabasePlan(
        path: plainPath,
        codec: plainCodec,
        status: EncryptionStatus.notEncrypted,
        reason: reason,
      );

  DatabasePlan _blocked(String reason) => DatabasePlan(
        path: encryptedPath,
        codec: codec,
        status: EncryptionStatus.blocked,
        reason: reason,
      );

  /// null if the encrypted copy is good, otherwise a short description of the problem (no data in it).
  Future<String?> _verify(String key) async {
    if (!await codec.looksEncrypted(_tmpPath)) return 'the copy is readable without a key';
    final source = await plainCodec.open(plainPath, readOnly: true);
    final copy = await codec.open(_tmpPath, key: key, readOnly: true);
    try {
      final integrity = (await copy.rawQuery('PRAGMA integrity_check')).first.values.first;
      if (integrity != 'ok') return 'integrity check failed';
      final differences = (await DatabaseFingerprint.of(source)).differencesFrom(await DatabaseFingerprint.of(copy));
      return differences.isEmpty ? null : differences.join('; ');
    } finally {
      await source.close();
      await copy.close();
    }
  }

  /// Renames the original unencrypted database (and its side files) to the kept old copy.
  Future<void> _keepOldCopy() async {
    try {
      var target = _backupPath;
      if (await _anyExists(target)) target = '$_backupPath.${DateTime.now().millisecondsSinceEpoch}'; // never overwrite a kept copy
      for (final suffix in const ['', '-journal', '-wal', '-shm']) {
        final from = File('$plainPath$suffix');
        if (await from.exists()) await from.rename('$target$suffix');
      }
    } catch (e) {
      AppLog.w('keep old unencrypted copy', error: e);
    }
  }

  Future<bool> _anyExists(String path) async {
    for (final suffix in const ['', '-journal', '-wal', '-shm']) {
      if (await File('$path$suffix').exists()) return true;
    }
    return false;
  }

  Future<void> _deleteWithSideFiles(String path) async {
    for (final suffix in const ['', '-journal', '-wal', '-shm']) {
      try {
        final f = File('$path$suffix');
        if (await f.exists()) await f.delete();
      } catch (e) {
        AppLog.w('delete leftover file', error: e);
      }
    }
  }

  // ---- the kept old unencrypted copy ----

  /// Files of the kept old copy (empty if there is none).
  Future<List<File>> oldCopyFiles() async {
    final dir = Directory(directory);
    if (!await dir.exists()) return [];
    return [
      await for (final e in dir.list(followLinks: false))
        if (e is File && p.basename(e.path).startsWith(oldCopyPrefix)) e,
    ];
  }

  Future<bool> oldCopyExists() async => (await oldCopyFiles()).isNotEmpty;

  /// Deletes the kept old unencrypted copy and its side files. Only ever called because the user asked
  /// (Settings) or chose "Delete all data". Returns how many files could NOT be deleted.
  Future<int> deleteOldCopy() async {
    var failed = 0;
    for (final f in await oldCopyFiles()) {
      try {
        await f.delete();
      } catch (e) {
        AppLog.w('delete old unencrypted copy', error: e);
        failed++;
      }
    }
    return failed;
  }
}
