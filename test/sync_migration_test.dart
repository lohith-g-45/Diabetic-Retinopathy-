import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';

/// The schema exactly as it shipped in version 3 (consent, before the sync outbox).
const _v3Schema = [
  '''CREATE TABLE patients (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        age INTEGER NOT NULL,
        gender TEXT NOT NULL,
        phone TEXT NOT NULL,
        created_at TEXT NOT NULL,
        consent_given INTEGER NOT NULL DEFAULT 0,
        consent_at TEXT,
        consent_version TEXT,
        consent_recorded_by TEXT,
        consent_withdrawn_at TEXT
      )''',
  '''CREATE TABLE visits (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL,
        visit_date TEXT NOT NULL,
        eye_side TEXT NOT NULL,
        notes TEXT,
        FOREIGN KEY (patient_id) REFERENCES patients (id)
      )''',
  '''CREATE TABLE images (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        visit_id INTEGER NOT NULL,
        local_file_path TEXT NOT NULL,
        source TEXT NOT NULL,
        timestamp TEXT NOT NULL,
        FOREIGN KEY (visit_id) REFERENCES visits (id)
      )''',
  '''CREATE TABLE diagnoses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        image_id INTEGER NOT NULL,
        prediction TEXT NOT NULL,
        confidence REAL NOT NULL,
        model_version TEXT NOT NULL,
        detailed_grade TEXT,
        class_probabilities TEXT,
        online_model_version TEXT,
        FOREIGN KEY (image_id) REFERENCES images (id)
      )''',
  '''CREATE TABLE app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )''',
];

const _oldTables = ['patients', 'visits', 'images', 'diagnoses', 'app_settings'];

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late String v3Path;
  late String freshPath;

  Future<void> deleteIfExists(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete();
  }

  setUp(() async {
    v3Path = join(Directory.systemTemp.path, 'dr_sync_migration_v3_test.db');
    freshPath = join(Directory.systemTemp.path, 'dr_sync_migration_fresh_test.db');
    await deleteIfExists(v3Path);
    await deleteIfExists(freshPath);
  });

  tearDown(() async {
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    await deleteIfExists(v3Path);
    await deleteIfExists(freshPath);
  });

  Future<Database> openV3({bool withRows = true}) async {
    final db = await databaseFactoryFfi.openDatabase(
      v3Path,
      options: OpenDatabaseOptions(
        version: 3,
        onCreate: (db, v) async {
          for (final ddl in _v3Schema) {
            await db.execute(ddl);
          }
        },
      ),
    );
    if (!withRows) return db;
    // one patient with a v1 consent, one with a v2 consent, one withdrawn, one never asked
    await db.insert('patients', {'name': 'Asha Rao', 'age': 54, 'gender': 'Female', 'phone': '9000000001', 'created_at': '2026-09-01T10:00:00', 'consent_given': 1, 'consent_at': '2026-10-01T09:00:00', 'consent_version': 'v1', 'consent_recorded_by': 'uid-a'});
    await db.insert('patients', {'name': 'Ravi Kumar', 'age': 61, 'gender': 'Male', 'phone': '9000000002', 'created_at': '2026-09-02T11:30:00', 'consent_given': 1, 'consent_at': '2026-10-05T09:00:00', 'consent_version': 'v2', 'consent_recorded_by': 'uid-a'});
    await db.insert('patients', {'name': 'Meena S', 'age': 47, 'gender': 'Other', 'phone': '9000000003', 'created_at': '2026-09-03T09:15:00', 'consent_given': 0, 'consent_at': '2026-10-02T09:00:00', 'consent_version': 'v1', 'consent_recorded_by': 'uid-b', 'consent_withdrawn_at': '2026-10-09T09:00:00'});
    await db.insert('patients', {'name': 'Old Patient', 'age': 70, 'gender': 'Male', 'phone': '9000000004', 'created_at': '2026-08-01T08:00:00'});
    await db.insert('visits', {'patient_id': 1, 'visit_date': '2026-09-01', 'eye_side': 'L', 'notes': 'first visit'});
    await db.insert('visits', {'patient_id': 2, 'visit_date': '2026-09-20', 'eye_side': 'R', 'notes': null});
    await db.insert('visits', {'patient_id': 3, 'visit_date': '2026-09-02', 'eye_side': 'R', 'notes': 'follow up'});
    await db.insert('images', {'visit_id': 1, 'local_file_path': '/data/retina_images/visit_1.jpg', 'source': 'captured', 'timestamp': '2026-09-01T10:05:00'});
    await db.insert('images', {'visit_id': 2, 'local_file_path': '/data/retina_images/visit_2.jpg', 'source': 'uploaded', 'timestamp': '2026-09-20T11:40:00'});
    await db.insert('images', {'visit_id': 3, 'local_file_path': '/data/retina_images/visit_3.jpg', 'source': 'captured', 'timestamp': '2026-09-02T11:40:00'});
    await db.insert('diagnoses', {'image_id': 1, 'prediction': 'No DR', 'confidence': 0.93, 'model_version': 'mobilenetv2-aptos-v1'});
    await db.insert('diagnoses', {'image_id': 2, 'prediction': 'Referable DR', 'confidence': 0.88, 'model_version': 'mobilenetv2-aptos-v1', 'detailed_grade': 'Moderate', 'class_probabilities': '{"No DR":0.05}', 'online_model_version': 'v1-qwk0.80'});
    await db.insert('app_settings', {'key': 'online_grading_enabled', 'value': '1'});
    return db;
  }

  Future<Map<String, List<Map<String, Object?>>>> allRows(Database db) async =>
      {for (final t in _oldTables) t: await db.query(t, orderBy: t == 'app_settings' ? 'key' : 'id')};

  Future<List<Map<String, Object?>>> columns(Database db, String table) async => (await db.rawQuery('PRAGMA table_info($table)'))
      .map((r) => {'name': r['name'], 'type': r['type'], 'notnull': r['notnull'], 'dflt': r['dflt_value'], 'pk': r['pk']})
      .toList();

  test('a version-3 database is upgraded to version 4: every old row survives, sync_pid starts empty, the outbox is empty',
      () async {
    final old = await openV3();
    final beforeVersion = (await old.rawQuery('PRAGMA user_version')).first.values.first;
    final beforeRows = await allRows(old);
    final beforePatientCols = await columns(old, 'patients');
    // ignore: avoid_print
    print('=== BEFORE (real v3 database) ===');
    // ignore: avoid_print
    print('user_version: $beforeVersion   row counts: ${ {for (final t in _oldTables) t: beforeRows[t]!.length} }');
    // ignore: avoid_print
    print('patients columns: ${beforePatientCols.map((c) => c['name']).toList()}');
    for (final r in beforeRows['patients']!) {
      // ignore: avoid_print
      print('  $r');
    }
    await old.close();

    DatabaseHelper.testDbPath = v3Path;
    final db = await DatabaseHelper.instance.database;
    final afterVersion = (await db.rawQuery('PRAGMA user_version')).first.values.first;
    final afterRows = await allRows(db);
    final afterPatientCols = await columns(db, 'patients');
    final tables = (await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name")).map((r) => r['name']).toList();
    // ignore: avoid_print
    print('=== AFTER (migrated) ===');
    // ignore: avoid_print
    print('user_version: $afterVersion   tables: $tables');
    // ignore: avoid_print
    print('row counts: ${ {for (final t in _oldTables) t: afterRows[t]!.length} }   sync_outbox rows: ${(await db.query('sync_outbox')).length}');
    // ignore: avoid_print
    print('patients columns: ${afterPatientCols.map((c) => c['name']).toList()}');
    for (final r in afterRows['patients']!) {
      // ignore: avoid_print
      print('  $r');
    }

    expect(beforeVersion, 3);
    expect(afterVersion, 4);
    expect(afterVersion, DatabaseHelper.schemaVersion);

    // every old row of every old table: same count, identical old values (incl. all consent fields)
    for (final t in _oldTables) {
      expect(afterRows[t]!.length, beforeRows[t]!.length, reason: 'row count of $t');
      for (var i = 0; i < beforeRows[t]!.length; i++) {
        for (final entry in beforeRows[t]![i].entries) {
          expect(afterRows[t]![i][entry.key], entry.value, reason: 'old value $t[$i].${entry.key} changed');
        }
      }
    }
    // the only new patients column is sync_pid, after the old ones, empty for everybody
    expect(afterPatientCols.take(beforePatientCols.length), beforePatientCols);
    expect(afterPatientCols.skip(beforePatientCols.length).map((c) => c['name']), ['sync_pid']);
    for (final row in afterRows['patients']!) {
      expect(row['sync_pid'], isNull, reason: 'created later, on first use');
    }
    // consent survived exactly: v1 stays v1 (online grading yes, sharing no)
    final asha = (await DatabaseHelper.instance.getPatient(1))!;
    expect(asha.consentVersion, 'v1');
    expect(asha.consentAllowsSharing, isFalse);
    expect((await DatabaseHelper.instance.getPatient(2))!.consentAllowsSharing, isTrue);
    expect((await DatabaseHelper.instance.getPatient(3))!.consentAllowsSharing, isFalse);
    expect((await DatabaseHelper.instance.getPatient(4))!.consentAllowsSharing, isFalse);

    // the new table exists and is empty; the old tables did not change shape
    expect(tables, contains('sync_outbox'));
    expect(await db.query('sync_outbox'), isEmpty);
    expect((await DatabaseHelper.instance.outboxCounts()).values.every((c) => c == 0), isTrue);

    // and both new things work on migrated data
    final pid = await DatabaseHelper.instance.ensureSyncPid(1);
    expect(pid, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect((await db.query('patients', where: 'id = 1')).single['name'], 'Asha Rao');
  });

  test('a version-3 database with no rows upgrades cleanly too', () async {
    final old = await openV3(withRows: false);
    await old.close();
    DatabaseHelper.testDbPath = v3Path;
    final db = await DatabaseHelper.instance.database;
    expect((await db.rawQuery('PRAGMA user_version')).first.values.first, 4);
    expect(await db.query('patients'), isEmpty);
    expect(await db.query('sync_outbox'), isEmpty);
  });

  test('a fresh install creates version 4 directly, and its tables equal the upgraded ones', () async {
    final old = await openV3(withRows: false);
    await old.close();
    DatabaseHelper.testDbPath = v3Path;
    final upgraded = await DatabaseHelper.instance.database;
    final upgradedPatients = await columns(upgraded, 'patients');
    final upgradedOutbox = await columns(upgraded, 'sync_outbox');
    final upgradedOutboxSql = (await upgraded.rawQuery("SELECT sql FROM sqlite_master WHERE name = 'sync_outbox'")).single['sql'];
    await DatabaseHelper.instance.close();

    DatabaseHelper.testDbPath = freshPath;
    final fresh = await DatabaseHelper.instance.database;
    // ignore: avoid_print
    print('=== FRESH INSTALL: user_version ${(await fresh.rawQuery('PRAGMA user_version')).first.values.first}; sync_outbox columns: ${(await columns(fresh, 'sync_outbox')).map((c) => c['name']).toList()}');
    expect((await fresh.rawQuery('PRAGMA user_version')).first.values.first, 4);
    expect(await columns(fresh, 'patients'), upgradedPatients);
    expect(await columns(fresh, 'sync_outbox'), upgradedOutbox);
    expect((await fresh.rawQuery("SELECT sql FROM sqlite_master WHERE name = 'sync_outbox'")).single['sql'], upgradedOutboxSql);

    final cols = {for (final c in upgradedOutbox) c['name']: c};
    expect(cols.keys, containsAll(['record_type', 'record_id', 'patient_id', 'image_id', 'payload', 'status', 'attempts', 'next_attempt_at', 'last_error', 'created_at', 'synced_at']));
    expect(cols['status']!['notnull'], 1);
    expect(cols['record_id']!['type'], 'INTEGER');

    // the database itself refuses a status outside pending / synced / failed
    await expectLater(
      fresh.insert('sync_outbox', {'record_type': 'diagnosis', 'record_id': 1, 'patient_id': 1, 'image_id': 1, 'payload': '{}', 'status': 'bogus', 'created_at': 't'}),
      throwsA(anything),
    );
    // and a second row with the same (record_type, record_id) is refused: the server's UNIQUE rule, mirrored
    await fresh.insert('sync_outbox', {'record_type': 'diagnosis', 'record_id': 5, 'patient_id': 1, 'image_id': 1, 'payload': '{}', 'created_at': 't'});
    await expectLater(
      fresh.insert('sync_outbox', {'record_type': 'diagnosis', 'record_id': 5, 'patient_id': 2, 'image_id': 2, 'payload': '{}', 'created_at': 't'}),
      throwsA(anything),
    );
  });
}
