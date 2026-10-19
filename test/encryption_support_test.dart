import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_codec.dart';
import 'package:dr_screening_app/db/database_fingerprint.dart';
import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/db/database_key_store.dart';
import 'package:dr_screening_app/db/encryption_migrator.dart';
import 'package:dr_screening_app/db/encryption_service.dart';
import 'package:dr_screening_app/models/patient.dart';

import 'support/stand_in_codec.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('the database key', () {
    test('32 random bytes as 64 lowercase hex characters, different every time', () {
      final keys = {for (var i = 0; i < 50; i++) generateDatabaseKey()};
      expect(keys.length, 50);
      for (final k in keys) {
        expect(k, matches(RegExp(r'^[0-9a-f]{64}$')));
      }
    });

    test('uses the random source it is given (so a test can make it predictable)', () {
      expect(generateDatabaseKey(random: _Counting()), '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f');
    });

    test('readOrCreate creates once and then returns the stored key', () async {
      final store = FakeKeyStore();
      final a = await store.readOrCreate();
      final b = await store.readOrCreate();
      expect(a, b);
      expect(store.writes, 1);
    });

    test('readOrCreate never replaces an existing key', () async {
      final store = FakeKeyStore(stored: 'a' * 64);
      expect(await store.readOrCreate(), 'a' * 64);
      expect(store.writes, 0);
    });

    test('a storage that does not keep what it was given is an error, not a silent success', () async {
      final store = _Forgetful();
      await expectLater(store.readOrCreate(), throwsStateError);
    });

    test('an unusable secure storage propagates as an error to the caller (the migrator turns it into "unencrypted, visibly")', () async {
      await expectLater(FakeKeyStore(readThrows: true).readOrCreate(), throwsStateError);
    });
  });

  group('database fingerprint', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('dr_fingerprint_test'));
    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    Future<DatabaseFingerprint> make(String name, List<String> sql, {int version = 1}) async {
      final db = await databaseFactory.openDatabase(p.join(tmp.path, name));
      try {
        await db.execute('CREATE TABLE t (id INTEGER PRIMARY KEY AUTOINCREMENT, a TEXT, b REAL)');
        for (final s in sql) {
          await db.execute(s);
        }
        await db.execute('PRAGMA user_version = $version');
        return await DatabaseFingerprint.of(db);
      } finally {
        await db.close();
      }
    }

    test('identical content gives no differences, whatever the insertion order', () async {
      final a = await make('a.db', ["INSERT INTO t (id, a, b) VALUES (1, 'x', 1.5)", "INSERT INTO t (id, a, b) VALUES (2, 'y', NULL)"]);
      final b = await make('b.db', ["INSERT INTO t (id, a, b) VALUES (2, 'y', NULL)", "INSERT INTO t (id, a, b) VALUES (1, 'x', 1.5)"]);
      expect(a.differencesFrom(b), isEmpty);
      expect(a.tables['t']!.rowCount, 2);
    });

    test('a changed value, a missing row, an extra row, a different version are all noticed', () async {
      final base = await make('base.db', ["INSERT INTO t (id, a, b) VALUES (1, 'x', 1.5)", "INSERT INTO t (id, a, b) VALUES (2, 'y', 2.5)"]);
      final changed = await make('c.db', ["INSERT INTO t (id, a, b) VALUES (1, 'x', 1.5)", "INSERT INTO t (id, a, b) VALUES (2, 'y', 2.6)"]);
      final missing = await make('m.db', ["INSERT INTO t (id, a, b) VALUES (1, 'x', 1.5)"]);
      final extra = await make('e.db', ["INSERT INTO t (id, a, b) VALUES (1, 'x', 1.5)", "INSERT INTO t (id, a, b) VALUES (2, 'y', 2.5)", "INSERT INTO t (id, a, b) VALUES (3, 'z', 0)"]);
      final version = await make('v.db', ["INSERT INTO t (id, a, b) VALUES (1, 'x', 1.5)", "INSERT INTO t (id, a, b) VALUES (2, 'y', 2.5)"], version: 9);

      expect(base.differencesFrom(changed), contains('table t content differs'));
      // a row more or less also moves the AUTOINCREMENT counter, so more than one difference is reported
      expect(base.differencesFrom(missing), anyElement(startsWith('table t row count')));
      expect(base.differencesFrom(extra), anyElement(startsWith('table t row count')));
      expect(base.differencesFrom(version).single, startsWith('user_version'));
    });

    test('the AUTOINCREMENT counters are part of it (a lower counter would let a deleted id be re-used)', () async {
      final a = await make('s1.db', ["INSERT INTO t (a) VALUES ('x')", "INSERT INTO t (a) VALUES ('y')", "DELETE FROM t WHERE id = 2"]); // counter 2, one row
      final b = await make('s2.db', ["INSERT INTO t (a) VALUES ('x')"]); // counter 1, one row
      expect(a.tables['t']!.rowCount, b.tables['t']!.rowCount);
      expect(a.differencesFrom(b), contains('table sqlite_sequence content differs'));
    });

    test('a table that exists on one side only is noticed', () async {
      final a = await make('x1.db', []);
      final b = await make('x2.db', ['CREATE TABLE extra (id INTEGER)']);
      expect(a.differencesFrom(b), contains('table extra exists in only one of them'));
    });
  });

  group('EncryptionService', () {
    late Directory dir;
    late StandInCodec codec;
    late FakeKeyStore keys;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('dr_enc_service_test');
      codec = StandInCodec();
      keys = FakeKeyStore();
      DatabaseHelper.usePlan(null);
    });

    tearDown(() async {
      await DatabaseHelper.instance.close();
      DatabaseHelper.testDbPath = null;
      DatabaseHelper.usePlan(null);
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    EncryptionMigrator migrator() => EncryptionMigrator(directory: dir.path, codec: codec, plainCodec: const PlainSqfliteCodec(), keyStore: keys);
    EncryptionService service() => EncryptionService(migratorBuilder: () async => migrator());

    Future<void> createPlainWithOnePatient() async {
      DatabaseHelper.testDbPath = p.join(dir.path, 'dr_screening_app.db');
      await DatabaseHelper.instance.insertPatient(Patient(name: 'A', age: 40, gender: 'Male', phone: '1', createdAt: 't'));
      await DatabaseHelper.instance.close();
      DatabaseHelper.testDbPath = null;
    }

    test('initialize migrates and tells the database layer to use the encrypted file with its key', () async {
      await createPlainWithOnePatient();
      final s = service();

      final plan = await s.initialize();

      expect(plan.status, EncryptionStatus.encrypted);
      expect(DatabaseHelper.activePlan, same(plan));
      expect(s.status, EncryptionStatus.encrypted);
      expect(await DatabaseHelper.instance.getAllPatients(), hasLength(1));
    });

    test('a blocked database is NOT handed to the database layer', () async {
      await createPlainWithOnePatient();
      await service().initialize();
      DatabaseHelper.usePlan(null);
      keys.stored = null; // the key is lost

      final s = service();
      final plan = await s.initialize();

      expect(plan.status, EncryptionStatus.blocked);
      expect(DatabaseHelper.activePlan, isNull, reason: 'nothing is opened while the database is locked');
    });

    test('an unexpected failure leaves the files alone and reports "not encrypted"', () async {
      final s = EncryptionService(migratorBuilder: () async => throw StateError('no path provider'));
      final plan = await s.initialize();
      expect(plan.status, EncryptionStatus.notEncrypted);
      expect(plan.reason, EncryptionReason.migrationFailed);
      expect(DatabaseHelper.activePlan, isNull);
    });

    test('"delete the old copy" is refused unless the encrypted database is in use; then it works', () async {
      await createPlainWithOnePatient();
      final s = service();
      expect(await s.oldCopyAvailable(), isFalse, reason: 'before initialize there is nothing to offer');
      expect(await s.deleteOldCopy(), isNull);

      codec.fault = StandInFault.dropsARow; // the migration fails: the database stays unencrypted
      await s.initialize();
      expect(s.status, EncryptionStatus.notEncrypted);
      expect(await s.deleteOldCopy(), isNull, reason: 'there is no encrypted database to fall back on');
      expect(await File(p.join(dir.path, 'dr_screening_app.db')).exists(), isTrue, reason: 'and the original is untouched');

      codec.fault = StandInFault.none;
      final good = service();
      await good.initialize();
      expect(await good.oldCopyAvailable(), isTrue);
      expect(await good.deleteOldCopy(), 0);
      expect(await good.oldCopyAvailable(), isFalse);
      expect(await File(p.join(dir.path, 'dr_screening_app_enc.db')).exists(), isTrue);
    });

    test('"Delete all data" removes the old copy even when the database is not encrypted', () async {
      await createPlainWithOnePatient();
      await File(p.join(dir.path, 'dr_screening_app.db.pre_encryption.bak')).writeAsBytes([1, 2, 3]);
      final s = service();
      expect(await s.deleteOldCopyForWipe(), 0);
      expect(await File(p.join(dir.path, 'dr_screening_app.db.pre_encryption.bak')).exists(), isFalse);
    });
  });

  group('the status text', () {
    String describe(EncryptionStatus s, [String? reason]) =>
        EncryptionService.describe(DatabasePlan(path: '/secret/path/db', codec: const PlainSqfliteCodec(), status: s, reason: reason, key: 'f' * 64));

    test('says what is and is not protected', () {
      final on = describe(EncryptionStatus.encrypted);
      expect(on, contains('encryption: ON'));
      expect(on, contains('Photographs are not encrypted'));
    });

    test('OFF always says it is off and why, in plain words', () {
      expect(describe(EncryptionStatus.notEncrypted, EncryptionReason.keystoreUnavailable), contains('encryption: OFF'));
      expect(describe(EncryptionStatus.notEncrypted, EncryptionReason.keystoreUnavailable), contains('secure key storage could not be used'));
      expect(describe(EncryptionStatus.notEncrypted, EncryptionReason.verificationFailed), contains('did not match the original'));
      expect(describe(EncryptionStatus.notEncrypted, EncryptionReason.migrationFailed), contains('nothing was changed'));
    });

    test('blocked says nothing was deleted or replaced', () {
      for (final reason in [EncryptionReason.keyMissing, EncryptionReason.wrongKey]) {
        final text = describe(EncryptionStatus.blocked, reason);
        expect(text, contains('Nothing has been deleted or replaced'));
        expect(text, contains('no new empty database was created'));
      }
    });

    test('no status text ever contains the key or a file path', () {
      for (final s in EncryptionStatus.values) {
        final text = describe(s, EncryptionReason.wrongKey);
        expect(text, isNot(contains('f' * 8)));
        expect(text, isNot(contains('/secret/path')));
        expect(text, isNot(contains('dr_screening')));
      }
    });
  });
}

class _Counting implements Random {
  int _n = 0;
  @override
  int nextInt(int max) => _n++ % max;
  @override
  bool nextBool() => false;
  @override
  double nextDouble() => 0;
}

class _Forgetful extends DatabaseKeyStore {
  @override
  Future<String?> read() async => null;
  @override
  Future<void> write(String key) async {}
}
