import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:sqflite/sqflite.dart' show getDatabasesPath;

import '../utils/app_log.dart';
import 'database_codec.dart';
import 'database_helper.dart';
import 'database_key_store.dart';
import 'encryption_migrator.dart';

/// Start-up and Settings entry point for database encryption: runs the migration once, remembers the
/// resulting [DatabasePlan], tells [DatabaseHelper] how to open the database, and offers the explicit
/// "delete the old unencrypted copy" action.
class EncryptionService {
  EncryptionService({Future<EncryptionMigrator> Function()? migratorBuilder})
      : _migratorBuilder = migratorBuilder ?? _defaultMigrator;

  static final EncryptionService instance = EncryptionService();

  final Future<EncryptionMigrator> Function() _migratorBuilder;

  EncryptionMigrator? _migrator;
  DatabasePlan? _plan;

  static Future<EncryptionMigrator> _defaultMigrator() async => EncryptionMigrator(
        directory: await getDatabasesPath(),
        codec: const SqlCipherCodec(),
        plainCodec: const PlainSqfliteCodec(),
        keyStore: SecureDatabaseKeyStore(),
      );

  /// The result of the last [initialize], or null before it ran.
  DatabasePlan? get plan => _plan;

  /// Runs the migration (if needed), then tells [DatabaseHelper] how to open the database - unless it is
  /// blocked (key lost / wrong), in which case NOTHING is opened. Never throws.
  Future<DatabasePlan> initialize() async {
    try {
      final migrator = _migrator ??= await _migratorBuilder();
      final plan = await migrator.prepare();
      _plan = plan;
      if (plan.status != EncryptionStatus.blocked) {
        await DatabaseHelper.instance.close();
        DatabaseHelper.usePlan(plan);
      }
      return plan;
    } catch (e, st) {
      // Something unforeseen: do not touch the existing files; run on the original database, visibly unencrypted.
      AppLog.w('initialize database encryption', error: e, stack: st);
      final fallback = DatabasePlan(
        path: '',
        codec: const PlainSqfliteCodec(),
        status: EncryptionStatus.notEncrypted,
        reason: EncryptionReason.migrationFailed,
      );
      _plan = fallback;
      return fallback;
    }
  }

  EncryptionStatus? get status => _plan?.status;

  /// A kept copy of the old unencrypted database exists AND the encrypted database is the one in use.
  Future<bool> oldCopyAvailable() async {
    final plan = _plan;
    if (plan == null || plan.status != EncryptionStatus.encrypted) return false;
    try {
      return await (_migrator ??= await _migratorBuilder()).oldCopyExists();
    } catch (e) {
      AppLog.w('look for old unencrypted copy', error: e);
      return false;
    }
  }

  /// Deletes the kept old unencrypted copy. Refused (returns null) unless the encrypted database is in use
  /// and verified, so there is always one good copy left. Otherwise returns how many files could not be deleted.
  Future<int?> deleteOldCopy() async {
    if (!await oldCopyAvailable()) return null;
    return (_migrator ??= await _migratorBuilder()).deleteOldCopy();
  }

  /// For "Delete all data on this phone": the old unencrypted copy holds patient data too, so it goes
  /// regardless of the encryption state. Returns how many files could not be deleted.
  Future<int> deleteOldCopyForWipe() async {
    try {
      return await (_migrator ??= await _migratorBuilder()).deleteOldCopy();
    } catch (e) {
      AppLog.w('delete old unencrypted copy for wipe', error: e);
      return 0;
    }
  }

  @visibleForTesting
  void resetForTest() {
    _migrator = null;
    _plan = null;
  }

  /// Plain-language status for Settings. No key material, no paths.
  static String describe(DatabasePlan? plan) {
    if (plan == null) return 'Database encryption: not checked yet.';
    switch (plan.status) {
      case EncryptionStatus.encrypted:
        return 'Database encryption: ON. The patient database file is encrypted on this phone. '
            'Photographs are not encrypted.';
      case EncryptionStatus.notEncrypted:
        final why = switch (plan.reason) {
          EncryptionReason.keystoreUnavailable => "this phone's secure key storage could not be used",
          EncryptionReason.verificationFailed => 'the encrypted copy did not match the original, so nothing was changed',
          _ => 'the database could not be encrypted, so nothing was changed',
        };
        return 'Database encryption: OFF ($why). The app works as before and will try again next time it starts.';
      case EncryptionStatus.blocked:
        return blockedMessage(plan.reason);
    }
  }

  /// Shown instead of the app when an encrypted database exists but cannot be opened.
  static String blockedMessage(String? reason) {
    final why = reason == EncryptionReason.wrongKey
        ? "the key stored on this phone does not open it"
        : "its key is missing from this phone's secure storage";
    return 'The patient database is encrypted, but $why. Nothing has been deleted or replaced, and no new empty '
        'database was created. Try again; if this keeps happening, do not reinstall the app - the data is still on the phone.';
  }
}
