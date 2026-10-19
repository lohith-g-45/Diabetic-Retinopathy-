import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_codec.dart';
import 'package:dr_screening_app/db/database_fingerprint.dart';
import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/db/database_key_store.dart';
import 'package:dr_screening_app/db/encryption_migrator.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';

import 'support/stand_in_codec.dart';

/// The REAL migration code (copy, verify, rename, rollback, interrupted copy, wrong/lost key) against a
/// stand-in for SQLCipher (see stand_in_codec.dart). The real SQLCipher codec is covered by
/// integration_test/encryption_device_test.dart, to be run on a phone.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory dir;
  late StandInCodec codec;
  late FakeKeyStore keys;
  late String plainPath;
  late String encPath;
  late String tmpPath;
  late String bakPath;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dr_enc_migrator_test');
    codec = StandInCodec();
    keys = FakeKeyStore();
    plainPath = p.join(dir.path, 'dr_screening_app.db');
    encPath = p.join(dir.path, 'dr_screening_app_enc.db');
    tmpPath = '$encPath.tmp';
    bakPath = '$plainPath.pre_encryption.bak';
  });

  tearDown(() async {
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    DatabaseHelper.usePlan(null);
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  EncryptionMigrator migrator() => EncryptionMigrator(directory: dir.path, codec: codec, plainCodec: const PlainSqfliteCodec(), keyStore: keys);


  /// A real version-4 database with data in every table, created by the app's own code.
  Future<void> createPlainDatabase() async {
    DatabaseHelper.testDbPath = plainPath;
    final db = DatabaseHelper.instance;
    for (final (i, name) in ['Asha Rao', 'Ravi Kumar', 'Meena S'].indexed) {
      final pid = await db.insertPatient(Patient(name: name, age: 50 + i, gender: i == 1 ? 'Male' : 'Female', phone: '900000000$i', createdAt: '2026-09-0${i + 1}T10:00:00'));
      await db.setPatientConsent(pid, at: '2026-10-0${i + 1}T09:00:00', version: i == 0 ? 'v1' : 'v2', recordedBy: 'uid-$i');
      await db.ensureSyncPid(pid);
      final vid = await db.insertVisit(Visit(patientId: pid, visitDate: '2026-10-1${i + 1}', eyeSide: i.isEven ? 'L' : 'R', notes: 'note $i'));
      final iid = await db.insertImage(ImageRecord(visitId: vid, localFilePath: '/data/retina_images/v$i.jpg', source: 'captured', timestamp: '2026-10-1${i + 1}T10:05:00'));
      await db.insertDiagnosis(Diagnosis(imageId: iid, prediction: i == 1 ? 'Referable DR' : 'No DR', confidence: 0.9 - i / 10, modelVersion: 'mobilenetv2-aptos-v1'));
      await db.upsertOutbox(recordType: 'diagnosis', patientId: pid, imageId: iid, payloadJson: '{"n":$i}', now: '2026-10-19T10:00:00');
    }
    await db.setSetting('online_grading_enabled', '1');
    // delete the newest patient so an AUTOINCREMENT counter is ahead of the highest remaining id
    await db.deletePatient(3);
    await db.close();
    DatabaseHelper.testDbPath = null;
  }

  Future<DatabaseFingerprint> fingerprintOf(String file, {String? key}) async {
    final db = await codec.open(file, key: key, readOnly: true);
    try {
      return await DatabaseFingerprint.of(db);
    } finally {
      await db.close();
    }
  }

  Future<DatabaseFingerprint> plainFingerprint(String file) async {
    final db = await const PlainSqfliteCodec().open(file, readOnly: true);
    try {
      return await DatabaseFingerprint.of(db);
    } finally {
      await db.close();
    }
  }

  /// file name -> hash of its bytes, for everything in the folder.
  Future<Map<String, String>> snapshot() async => {
        for (final f in dir.listSync().whereType<File>()) p.basename(f.path): sha256.convert(await f.readAsBytes()).toString(),
      };

  group('fresh install', () {
    test('a key is created and stored once; the database will be created encrypted at the encrypted path', () async {
      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.encrypted);
      expect(plan.path, encPath);
      expect(plan.key, isNotNull);
      expect(plan.key, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(keys.writes, 1);
      expect(keys.stored, plan.key);
      expect(plan.oldCopyExists, isFalse);
      expect(dir.listSync(), isEmpty, reason: 'the database is created by the app, not by the migrator');

      // the app then creates its schema through the plan
      DatabaseHelper.usePlan(plan);
      final db = DatabaseHelper.instance;
      final id = await db.insertPatient(Patient(name: 'New', age: 40, gender: 'Male', phone: '1', createdAt: 't'));
      await db.close();
      expect(await codec.looksEncrypted(encPath), isTrue);
      expect(await File(plainPath).exists(), isFalse, reason: 'no unencrypted file is ever created');
      expect(id, 1);
    });

    test('a second start re-uses the same key and creates nothing new', () async {
      final first = await migrator().prepare();
      DatabaseHelper.usePlan(first);
      await DatabaseHelper.instance.insertPatient(Patient(name: 'New', age: 40, gender: 'Male', phone: '1', createdAt: 't'));
      await DatabaseHelper.instance.close();

      final second = await migrator().prepare();
      expect(second.status, EncryptionStatus.encrypted);
      expect(second.key, first.key);
      expect(keys.writes, 1, reason: 'the key is generated exactly once');
    });
  });

  group('migrating an existing unencrypted database', () {
    test('copy, verify, switch: all rows identical, the original kept as the old copy, nothing deleted', () async {
      await createPlainDatabase();
      final original = await plainFingerprint(plainPath);
      final originalBytes = sha256.convert(await File(plainPath).readAsBytes()).toString();
      // ignore: avoid_print
      print('ORIGINAL: v${original.userVersion} ${original.tables.map((k, v) => MapEntry(k, v.rowCount))}');

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.encrypted);
      expect(plan.path, encPath);
      expect(plan.oldCopyExists, isTrue);
      expect(await File(encPath).exists(), isTrue);
      expect(await File(tmpPath).exists(), isFalse, reason: 'the temporary copy was renamed away');
      expect(await File(plainPath).exists(), isFalse, reason: 'the unencrypted original was moved aside...');
      expect(await File(bakPath).exists(), isTrue, reason: '...and KEPT, not deleted');
      expect(sha256.convert(await File(bakPath).readAsBytes()).toString(), originalBytes, reason: 'the kept copy is byte-for-byte the original');

      final encrypted = await fingerprintOf(encPath, key: plan.key);
      // ignore: avoid_print
      print('ENCRYPTED: v${encrypted.userVersion} ${encrypted.tables.map((k, v) => MapEntry(k, v.rowCount))}');
      expect(encrypted.differencesFrom(original), isEmpty, reason: 'same version, same tables, same row counts, same content hashes');
      expect(encrypted.tables.keys, containsAll(['patients', 'visits', 'images', 'diagnoses', 'app_settings', 'sync_outbox', 'sqlite_sequence']));
      expect(encrypted.tables['patients']!.rowCount, 2);
      expect(await codec.looksEncrypted(encPath), isTrue);
      expect(await codec.canOpen(encPath), isFalse, reason: 'cannot be opened without the key');
      expect(await codec.canOpen(encPath, key: 'e' * 64), isFalse, reason: 'nor with a different key');
      expect(await codec.canOpen(encPath, key: plan.key), isTrue);
    });

    test('the app reads all its data through the plan, and the id counter did not go backwards', () async {
      await createPlainDatabase();
      final plan = await migrator().prepare();
      DatabaseHelper.usePlan(plan);
      final db = DatabaseHelper.instance;

      final patients = await db.getAllPatients();
      expect(patients.map((p) => p.name), ['Asha Rao', 'Ravi Kumar']);
      expect(patients.first.consentVersion, 'v1');
      expect(patients.last.consentAllowsSharing, isTrue);
      expect(await db.getVisitsForPatient(2), hasLength(1));
      expect((await db.getDiagnosisForImage(2))!.prediction, 'Referable DR');
      expect(await db.getSetting('online_grading_enabled'), '1');
      expect(await db.outboxCounts(), {'pending': 2, 'synced': 0, 'failed': 0});

      final newId = await db.insertPatient(Patient(name: 'After', age: 40, gender: 'Male', phone: '1', createdAt: 't'));
      expect(newId, 4, reason: 'patient 3 was deleted before the migration; its id must not be re-used');
    });

    test('the next start finds the encrypted database and does not migrate again', () async {
      await createPlainDatabase();
      await migrator().prepare();
      final before = await snapshot();
      final exports = codec.exportCalls;

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.encrypted);
      expect(plan.oldCopyExists, isTrue);
      expect(codec.exportCalls, exports);
      expect(await snapshot(), before, reason: 'no file changed');
    });
  });

  group('crash safety and rollback', () {
    test('a copy interrupted half-way: the original is untouched and still used, the partial file is gone, a retry works',
        () async {
      await createPlainDatabase();
      final originalBytes = await snapshot();
      codec.fault = StandInFault.interruptedHalfWritten;

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.notEncrypted);
      expect(plan.reason, EncryptionReason.migrationFailed);
      expect(plan.path, plainPath);
      expect(plan.key, isNull);
      expect(await snapshot(), originalBytes, reason: 'the original is byte-for-byte unchanged and no partial file is left');
      expect(await File(encPath).exists(), isFalse);

      // the unencrypted original is still fully usable
      DatabaseHelper.usePlan(plan);
      expect(await DatabaseHelper.instance.getAllPatients(), hasLength(2));
      await DatabaseHelper.instance.close();
      DatabaseHelper.usePlan(null);

      // next start, nothing wrong any more
      codec.fault = StandInFault.none;
      final retried = await migrator().prepare();
      expect(retried.status, EncryptionStatus.encrypted);
      expect(await File(encPath).exists(), isTrue);
    });

    test('a leftover half-written temporary file from an earlier crash is deleted before anything else', () async {
      await createPlainDatabase();
      await File(tmpPath).writeAsBytes([1, 2, 3, 4]);
      await File('$tmpPath-journal').writeAsBytes([9]);

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.encrypted);
      expect(await File('$tmpPath-journal').exists(), isFalse);
      expect(await File(tmpPath).exists(), isFalse);
    });

    test('a copy that does not match the original is REJECTED: nothing switches, the original stays in use', () async {
      await createPlainDatabase();
      final before = await snapshot();
      codec.fault = StandInFault.dropsARow;

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.notEncrypted);
      expect(plan.reason, EncryptionReason.verificationFailed);
      expect(plan.path, plainPath);
      expect(await snapshot(), before);
      expect(await File(encPath).exists(), isFalse);
      expect(await File(tmpPath).exists(), isFalse);
    });

    test('a copy that is readable without a key is REJECTED (it would not be encrypted)', () async {
      await createPlainDatabase();
      final before = await snapshot();
      codec.fault = StandInFault.notEncrypted;

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.notEncrypted);
      expect(plan.reason, EncryptionReason.verificationFailed);
      expect(await snapshot(), before);
    });

    test('power loss between "rename the copy" and "move the original aside": the next start finishes the job', () async {
      await createPlainDatabase();
      // reproduce the state after the first rename: a verified encrypted database AND the original
      final key = await keys.readOrCreate();
      await codec.exportPlainToEncrypted(plainPath: plainPath, encryptedPath: encPath, key: key);
      expect(await File(plainPath).exists(), isTrue);
      final originalBytes = sha256.convert(await File(plainPath).readAsBytes()).toString();

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.encrypted);
      expect(await File(plainPath).exists(), isFalse);
      expect(sha256.convert(await File(bakPath).readAsBytes()).toString(), originalBytes);
      expect(plan.oldCopyExists, isTrue);
    });

    test('an existing kept copy is never overwritten by a second one', () async {
      await createPlainDatabase();
      await File(bakPath).writeAsBytes([7, 7, 7]);
      final key = await keys.readOrCreate();
      await codec.exportPlainToEncrypted(plainPath: plainPath, encryptedPath: encPath, key: key);

      await migrator().prepare();

      expect(await File(bakPath).readAsBytes(), [7, 7, 7], reason: 'the earlier kept copy is untouched');
      final kept = dir.listSync().whereType<File>().map((f) => p.basename(f.path)).where((n) => n.startsWith('dr_screening_app.db.pre_encryption.bak')).toList();
      expect(kept, hasLength(2), reason: 'the second one got its own name');
    });
  });

  group('key problems never lose or replace data', () {
    Future<void> makeEncrypted() async {
      await createPlainDatabase();
      await migrator().prepare();
    }

    test('WRONG key: blocked with a clear reason; no file is changed, deleted or created', () async {
      await makeEncrypted();
      keys.stored = 'f' * 64; // a different key
      keys.writes = 0;
      final before = await snapshot();

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.blocked);
      expect(plan.reason, EncryptionReason.wrongKey);
      expect(await snapshot(), before, reason: 'byte-for-byte identical: nothing created, replaced or deleted');
      expect(keys.writes, 0, reason: 'a new key is never generated over an existing encrypted database');
    });

    test('LOST key (the Keystore has none): blocked; no new key, no new empty database', () async {
      await makeEncrypted();
      keys.stored = null;
      keys.writes = 0;
      final before = await snapshot();

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.blocked);
      expect(plan.reason, EncryptionReason.keyMissing);
      expect(await snapshot(), before);
      expect(keys.writes, 0);
    });

    test('the Keystore throws while an encrypted database exists: blocked, not "start fresh"', () async {
      await makeEncrypted();
      final before = await snapshot();
      keys.readThrows = true;

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.blocked);
      expect(plan.reason, EncryptionReason.keyMissing);
      expect(await snapshot(), before);
    });

    test('a blocked plan cannot be opened by the app: DatabaseHelper refuses and creates NOTHING', () async {
      await makeEncrypted();
      keys.stored = null;
      final plan = await migrator().prepare();
      final before = await snapshot();

      DatabaseHelper.usePlan(plan);
      await expectLater(DatabaseHelper.instance.database, throwsStateError);

      expect(await snapshot(), before);
    });

    test('an unusable Keystore on an existing unencrypted database: it stays unencrypted, visibly, and works', () async {
      await createPlainDatabase();
      keys.readThrows = true;
      final before = await snapshot();

      final plan = await migrator().prepare();

      expect(plan.status, EncryptionStatus.notEncrypted);
      expect(plan.reason, EncryptionReason.keystoreUnavailable);
      expect(plan.path, plainPath);
      expect(await snapshot(), before);
      DatabaseHelper.usePlan(plan);
      expect(await DatabaseHelper.instance.getAllPatients(), hasLength(2));
    });

    test('an unusable Keystore on a fresh install: unencrypted, visibly (the app still works)', () async {
      keys.writeThrows = true;
      final plan = await migrator().prepare();
      expect(plan.status, EncryptionStatus.notEncrypted);
      expect(plan.reason, EncryptionReason.keystoreUnavailable);
      expect(plan.path, plainPath);
    });

    test('a Keystore that "forgets" the key it was just given is not trusted', () async {
      final forgetful = _ForgetfulKeyStore();
      final plan = await EncryptionMigrator(directory: dir.path, codec: codec, plainCodec: const PlainSqfliteCodec(), keyStore: forgetful).prepare();
      expect(plan.status, EncryptionStatus.notEncrypted, reason: 'a database must never be encrypted with a key that was not kept');
      expect(plan.reason, EncryptionReason.keystoreUnavailable);
    });
  });

  group('the old unencrypted copy', () {
    test('it is never deleted automatically, however often the app starts', () async {
      await createPlainDatabase();
      await migrator().prepare();
      for (var i = 0; i < 3; i++) {
        final plan = await migrator().prepare();
        expect(plan.oldCopyExists, isTrue);
      }
      expect(await File(bakPath).exists(), isTrue);
    });

    test('deleting it (on request) removes it and its side files and nothing else', () async {
      await createPlainDatabase();
      await migrator().prepare();
      await File('$bakPath-journal').writeAsBytes([1]);
      final encBytes = await File(encPath).readAsBytes();

      final failed = await migrator().deleteOldCopy();

      expect(failed, 0);
      expect(await File(bakPath).exists(), isFalse);
      expect(await File('$bakPath-journal').exists(), isFalse);
      expect(await File(encPath).readAsBytes(), encBytes, reason: 'the encrypted database is untouched');
      expect(await migrator().oldCopyExists(), isFalse);
      // and the app still opens it
      final plan = await migrator().prepare();
      expect(plan.status, EncryptionStatus.encrypted);
      expect(plan.oldCopyExists, isFalse);
    });
  });
}

/// A key store that accepts a write but returns nothing afterwards.
class _ForgetfulKeyStore extends DatabaseKeyStore {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String key) async {}
}
