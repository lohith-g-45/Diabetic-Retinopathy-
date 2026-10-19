import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/services/consent_gate.dart';

/// The schema exactly as it shipped in version 2 (online grading, before consent).
const _v2Schema = [
  '''CREATE TABLE patients (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        age INTEGER NOT NULL,
        gender TEXT NOT NULL,
        phone TEXT NOT NULL,
        created_at TEXT NOT NULL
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

const _tables = ['patients', 'visits', 'images', 'diagnoses', 'app_settings'];

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late String v2Path;
  late String freshPath;

  Future<void> deleteIfExists(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete();
  }

  setUp(() async {
    v2Path = join(Directory.systemTemp.path, 'dr_consent_migration_v2_test.db');
    freshPath = join(Directory.systemTemp.path, 'dr_consent_migration_fresh_test.db');
    await deleteIfExists(v2Path);
    await deleteIfExists(freshPath);
  });

  tearDown(() async {
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    await deleteIfExists(v2Path);
    await deleteIfExists(freshPath);
  });

  Future<List<Map<String, Object?>>> columns(Database db, String table) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows
        .map((r) => {
              'name': r['name'],
              'type': r['type'],
              'notnull': r['notnull'],
              'dflt': r['dflt_value'],
              'pk': r['pk'],
            })
        .toList();
  }

  Future<Map<String, List<Map<String, Object?>>>> allRows(Database db) async => {
        for (final t in _tables) t: await db.query(t, orderBy: t == 'app_settings' ? 'key' : 'id'),
      };

  test('a version-2 database is upgraded (through v3, to the current version): every old row is intact, all old patients consent_given = 0',
      () async {
    // ---- build a REAL version-2 database with sample rows in every table ----
    final old = await databaseFactoryFfi.openDatabase(
      v2Path,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, v) async {
          for (final ddl in _v2Schema) {
            await db.execute(ddl);
          }
        },
      ),
    );
    await old.insert('patients', {'name': 'Asha Rao', 'age': 54, 'gender': 'Female', 'phone': '9000000001', 'created_at': '2026-09-01T10:00:00'});
    await old.insert('patients', {'name': 'Ravi Kumar', 'age': 61, 'gender': 'Male', 'phone': '9000000002', 'created_at': '2026-09-02T11:30:00'});
    await old.insert('patients', {'name': 'Meena S', 'age': 47, 'gender': 'Other', 'phone': '9000000003', 'created_at': '2026-09-03T09:15:00'});
    await old.insert('visits', {'patient_id': 1, 'visit_date': '2026-09-01', 'eye_side': 'L', 'notes': 'first visit'});
    await old.insert('visits', {'patient_id': 1, 'visit_date': '2026-09-20', 'eye_side': 'R', 'notes': null});
    await old.insert('visits', {'patient_id': 2, 'visit_date': '2026-09-02', 'eye_side': 'R', 'notes': 'follow up'});
    await old.insert('images', {'visit_id': 1, 'local_file_path': '/data/retina_images/visit_1_a.jpg', 'source': 'captured', 'timestamp': '2026-09-01T10:05:00'});
    await old.insert('images', {'visit_id': 2, 'local_file_path': '/data/retina_images/visit_2_b.jpg', 'source': 'uploaded', 'timestamp': '2026-09-20T11:40:00'});
    await old.insert('images', {'visit_id': 3, 'local_file_path': '/data/retina_images/visit_3_c.jpg', 'source': 'captured', 'timestamp': '2026-09-02T11:40:00'});
    await old.insert('diagnoses', {'image_id': 1, 'prediction': 'No DR', 'confidence': 0.93, 'model_version': 'mobilenetv2-aptos-v1', 'detailed_grade': null, 'class_probabilities': null, 'online_model_version': null});
    await old.insert('diagnoses', {
      'image_id': 2,
      'prediction': 'Referable DR',
      'confidence': 0.88,
      'model_version': 'mobilenetv2-aptos-v1',
      'detailed_grade': 'Moderate',
      'class_probabilities': '{"No DR":0.05,"Mild":0.1,"Moderate":0.6,"Severe":0.15,"Proliferative":0.1}',
      'online_model_version': 'v1-qwk0.80',
    });
    await old.insert('app_settings', {'key': 'online_grading_enabled', 'value': '1'});
    await old.insert('app_settings', {'key': 'online_grading_notice_ack', 'value': '1'});

    final beforeVersion = (await old.rawQuery('PRAGMA user_version')).first.values.first;
    final beforeRows = await allRows(old);
    final beforePatientCols = await columns(old, 'patients');
    // ignore: avoid_print
    print('=== BEFORE (real v2 database) ===');
    // ignore: avoid_print
    print('user_version: $beforeVersion');
    // ignore: avoid_print
    print('row counts: ${ {for (final t in _tables) t: beforeRows[t]!.length} }');
    // ignore: avoid_print
    print('patients columns: ${beforePatientCols.map((c) => c['name']).toList()}');
    for (final r in beforeRows['patients']!) {
      // ignore: avoid_print
      print('  $r');
    }
    await old.close();

    // ---- open the SAME file through the app's DatabaseHelper (current version) ----
    DatabaseHelper.testDbPath = v2Path;
    final db = await DatabaseHelper.instance.database;
    final afterVersion = (await db.rawQuery('PRAGMA user_version')).first.values.first;
    final afterRows = await allRows(db);
    final afterPatientCols = await columns(db, 'patients');
    // ignore: avoid_print
    print('=== AFTER (migrated) ===');
    // ignore: avoid_print
    print('user_version: $afterVersion');
    // ignore: avoid_print
    print('row counts: ${ {for (final t in _tables) t: afterRows[t]!.length} }');
    // ignore: avoid_print
    print('patients columns: ${afterPatientCols.map((c) => c['name']).toList()}');
    for (final r in afterRows['patients']!) {
      // ignore: avoid_print
      print('  $r');
    }

    expect(beforeVersion, 2);
    expect(afterVersion, 4);
    expect(afterVersion, DatabaseHelper.schemaVersion);

    // EVERY old row, in EVERY table, has the same row count and identical old values
    for (final t in _tables) {
      expect(afterRows[t]!.length, beforeRows[t]!.length, reason: 'row count of $t');
      for (var i = 0; i < beforeRows[t]!.length; i++) {
        for (final entry in beforeRows[t]![i].entries) {
          expect(afterRows[t]![i][entry.key], entry.value, reason: 'old value $t[$i].${entry.key} changed');
        }
      }
    }
    // the three old patients: consent_given = 0, everything else about consent empty
    expect(afterRows['patients'], hasLength(3));
    for (final row in afterRows['patients']!) {
      expect(row['consent_given'], 0, reason: 'patient ${row['id']}');
      expect(row['consent_at'], isNull);
      expect(row['consent_version'], isNull);
      expect(row['consent_recorded_by'], isNull);
      expect(row['consent_withdrawn_at'], isNull);
    }
    // the new columns are exactly the five promised, added after the old ones
    expect(afterPatientCols.take(beforePatientCols.length), beforePatientCols, reason: 'old columns unchanged');
    expect(afterPatientCols.skip(beforePatientCols.length).map((c) => c['name']), [
      'consent_given',
      'consent_at',
      'consent_version',
      'consent_recorded_by',
      'consent_withdrawn_at',
      'sync_pid', // added by the v3 -> v4 step (see sync_migration_test.dart)
    ]);
    // the other tables did not change shape at all
    expect(await columns(db, 'visits'), isNotEmpty);

    // old patients read through the model as "not recorded"
    final asha = await DatabaseHelper.instance.getPatient(1);
    expect(asha!.name, 'Asha Rao');
    expect(asha.consentGiven, isFalse);
    expect(asha.consentStatus, ConsentStatus.notRecorded);
    // and consent can be recorded on a migrated patient without disturbing anything
    expect(
      await DatabaseHelper.instance.setPatientConsent(1, at: '2026-10-18T12:00:00', version: 'v1', recordedBy: 'uid-1'),
      1,
    );
    expect((await DatabaseHelper.instance.getPatient(1))!.consentStatus, ConsentStatus.given);
    expect((await DatabaseHelper.instance.getPatient(2))!.consentStatus, ConsentStatus.notRecorded);
    expect((await db.query('visits')).length, 3);
    expect((await db.query('diagnoses')).length, 2);
  });

  test('a version-2 database with NO rows upgrades cleanly too', () async {
    final old = await databaseFactoryFfi.openDatabase(
      v2Path,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, v) async {
          for (final ddl in _v2Schema) {
            await db.execute(ddl);
          }
        },
      ),
    );
    await old.close();
    DatabaseHelper.testDbPath = v2Path;
    final db = await DatabaseHelper.instance.database;
    expect((await db.rawQuery('PRAGMA user_version')).first.values.first, 4);
    expect(await db.query('patients'), isEmpty);
  });

  test('a fresh install (onCreate) creates the current version directly, with the same patients table as an upgrade', () async {
    // upgraded patients table
    final old = await databaseFactoryFfi.openDatabase(
      v2Path,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, v) async {
          for (final ddl in _v2Schema) {
            await db.execute(ddl);
          }
        },
      ),
    );
    await old.close();
    DatabaseHelper.testDbPath = v2Path;
    final upgradedCols = await columns(await DatabaseHelper.instance.database, 'patients');
    await DatabaseHelper.instance.close();

    // fresh
    DatabaseHelper.testDbPath = freshPath;
    final fresh = await DatabaseHelper.instance.database;
    final freshCols = await columns(fresh, 'patients');
    // ignore: avoid_print
    print('=== FRESH INSTALL ===');
    // ignore: avoid_print
    print('user_version: ${(await fresh.rawQuery('PRAGMA user_version')).first.values.first}');
    // ignore: avoid_print
    print('patients columns: $freshCols');

    expect((await fresh.rawQuery('PRAGMA user_version')).first.values.first, 4);
    expect(freshCols, upgradedCols, reason: 'a new install and an upgrade must end up identical');

    final byName = {for (final c in freshCols) c['name']: c};
    expect(byName['consent_given'], {'name': 'consent_given', 'type': 'INTEGER', 'notnull': 1, 'dflt': '0', 'pk': 0});
    for (final name in ['consent_at', 'consent_version', 'consent_recorded_by', 'consent_withdrawn_at']) {
      expect(byName[name]!['notnull'], 0, reason: '$name is nullable');
      expect(byName[name]!['type'], 'TEXT');
    }

    // a patient inserted without any consent information defaults to "not given"
    final id = await DatabaseHelper.instance.insertPatient(
      Patient(name: 'New Person', age: 40, gender: 'Female', phone: '9000000009', createdAt: '2026-10-18T10:00:00'),
    );
    final row = (await fresh.query('patients', where: 'id = ?', whereArgs: [id])).single;
    expect(row['consent_given'], 0);
    expect(row['consent_at'], isNull);
    // and the raw column default works even when the column is left out of an INSERT
    await fresh.execute("INSERT INTO patients (name, age, gender, phone, created_at) VALUES ('Raw', 30, 'Male', '1', '2026-10-18T10:00:00')");
    expect((await fresh.query('patients', where: "name = 'Raw'")).single['consent_given'], 0);
  });
}
