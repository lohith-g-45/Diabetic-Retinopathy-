import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';

int _count(List<Map<String, Object?>> rows) => rows.first.values.first! as int;

/// The schema exactly as shipped in version 1 (before online grading).
const _v1Schema = [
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
        FOREIGN KEY (image_id) REFERENCES images (id)
      )''',
];

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late String oldDbPath;
  late String freshDbPath;

  Future<void> deleteIfExists(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete();
  }

  setUp(() async {
    oldDbPath = join(Directory.systemTemp.path, 'dr_migration_old_test.db');
    freshDbPath = join(Directory.systemTemp.path, 'dr_migration_fresh_test.db');
    await deleteIfExists(oldDbPath);
    await deleteIfExists(freshDbPath);
  });

  tearDown(() async {
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    await deleteIfExists(oldDbPath);
    await deleteIfExists(freshDbPath);
  });

  Future<List<Map<String, Object?>>> tableInfo(Database db, String table) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows
        .map((r) => {'name': r['name'], 'type': r['type'], 'notnull': r['notnull'], 'pk': r['pk']})
        .toList();
  }

  test('version-1 database is upgraded (through v2) to the current version and keeps every row', () async {
    // ---- build a database with the OLD schema and sample rows ----
    final old = await databaseFactoryFfi.openDatabase(
      oldDbPath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, v) async {
          for (final ddl in _v1Schema) {
            await db.execute(ddl);
          }
        },
      ),
    );
    await old.insert('patients', {'name': 'Asha Rao', 'age': 54, 'gender': 'F', 'phone': '9000000001', 'created_at': '2026-09-01T10:00:00'});
    await old.insert('patients', {'name': 'Ravi Kumar', 'age': 61, 'gender': 'M', 'phone': '9000000002', 'created_at': '2026-09-02T11:30:00'});
    await old.insert('visits', {'patient_id': 1, 'visit_date': '2026-09-01', 'eye_side': 'L', 'notes': 'first visit'});
    await old.insert('visits', {'patient_id': 2, 'visit_date': '2026-09-02', 'eye_side': 'R', 'notes': null});
    await old.insert('images', {'visit_id': 1, 'local_file_path': '/data/retina_images/visit_1_a.jpg', 'source': 'captured', 'timestamp': '2026-09-01T10:05:00'});
    await old.insert('images', {'visit_id': 2, 'local_file_path': '/data/retina_images/visit_2_b.jpg', 'source': 'uploaded', 'timestamp': '2026-09-02T11:40:00'});
    await old.insert('diagnoses', {'image_id': 1, 'prediction': 'No DR', 'confidence': 0.93, 'model_version': 'mobilenetv2-aptos-v1'});
    await old.insert('diagnoses', {'image_id': 2, 'prediction': 'Referable DR', 'confidence': 0.88, 'model_version': 'mobilenetv2-aptos-v1'});

    final beforeVersion = (await old.rawQuery('PRAGMA user_version')).first.values.first;
    final beforeCols = await tableInfo(old, 'diagnoses');
    final beforeDiag = await old.query('diagnoses', orderBy: 'id');
    final beforeCounts = {
      for (final t in ['patients', 'visits', 'images', 'diagnoses'])
        t: _count(await old.rawQuery('SELECT COUNT(*) FROM $t')),
    };
    final beforeTables = (await old.rawQuery("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name"))
        .map((r) => r['name'])
        .toList();
    // ignore: avoid_print
    print('=== BEFORE (old schema) ===');
    // ignore: avoid_print
    print('user_version: $beforeVersion   tables: $beforeTables');
    // ignore: avoid_print
    print('diagnoses columns: ${beforeCols.map((c) => c['name']).toList()}');
    for (final r in beforeDiag) {
      // ignore: avoid_print
      print('  $r');
    }
    await old.close();

    // ---- open the SAME file through the app's DatabaseHelper (v2) ----
    DatabaseHelper.testDbPath = oldDbPath;
    final db = await DatabaseHelper.instance.database;

    final afterVersion = (await db.rawQuery('PRAGMA user_version')).first.values.first;
    final afterCols = await tableInfo(db, 'diagnoses');
    final afterDiag = await db.query('diagnoses', orderBy: 'id');
    final afterTables = (await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name"))
        .map((r) => r['name'])
        .toList();
    // ignore: avoid_print
    print('=== AFTER (migrated) ===');
    // ignore: avoid_print
    print('user_version: $afterVersion   tables: $afterTables');
    // ignore: avoid_print
    print('diagnoses columns: ${afterCols.map((c) => c['name']).toList()}');
    for (final r in afterDiag) {
      // ignore: avoid_print
      print('  $r');
    }

    expect(beforeVersion, 1);
    expect(afterVersion, DatabaseHelper.schemaVersion);
    expect(afterVersion, 4);

    // every existing row kept, with identical old values
    for (final t in ['patients', 'visits', 'images', 'diagnoses']) {
      expect(_count(await db.rawQuery('SELECT COUNT(*) FROM $t')), beforeCounts[t], reason: t);
    }
    expect(afterDiag.length, 2);
    for (var i = 0; i < beforeDiag.length; i++) {
      for (final k in beforeDiag[i].keys) {
        expect(afterDiag[i][k], beforeDiag[i][k], reason: 'old column $k of row $i changed');
      }
      expect(afterDiag[i]['detailed_grade'], isNull);
      expect(afterDiag[i]['class_probabilities'], isNull);
      expect(afterDiag[i]['online_model_version'], isNull);
    }
    expect(afterCols.map((c) => c['name']), containsAll(['detailed_grade', 'class_probabilities', 'online_model_version']));
    expect(afterTables, contains('app_settings'));

    // old rows still read through the model, with no online grade
    final d = await DatabaseHelper.instance.getDiagnosisForImage(2);
    expect(d!.prediction, 'Referable DR');
    expect(d.hasOnlineGrade, isFalse);

    // the new columns are usable
    final changed = await DatabaseHelper.instance.updateOnlineGrade(
      2,
      grade: 'Moderate',
      probabilities: {'No DR': 0.05, 'Mild': 0.1, 'Moderate': 0.6, 'Severe': 0.15, 'Proliferative': 0.1},
      modelVersion: 'v1-qwk0.80',
    );
    expect(changed, 1);
    final upd = await DatabaseHelper.instance.getDiagnosisForImage(2);
    expect(upd!.detailedGrade, 'Moderate');
    expect(upd.classProbabilities!['Moderate'], 0.6);
    expect(upd.onlineModelVersion, 'v1-qwk0.80');
    expect(upd.prediction, 'Referable DR', reason: 'offline result must be untouched');
    expect(upd.confidence, 0.88);
    final untouched = await DatabaseHelper.instance.getDiagnosisForImage(1);
    expect(untouched!.hasOnlineGrade, isFalse);
    // no row -> 0 updated (visit deleted while the upload was in flight)
    expect(
      await DatabaseHelper.instance.updateOnlineGrade(999, grade: 'x', probabilities: {}, modelVersion: 'v'),
      0,
    );
    // ignore: avoid_print
    print('after online update, image 2: ${(await db.query('diagnoses', where: 'image_id = 2')).first}');

    // settings round trip, default absent
    expect(await DatabaseHelper.instance.getSetting('online_grading_enabled'), isNull);
    await DatabaseHelper.instance.setSetting('online_grading_enabled', '1');
    expect(await DatabaseHelper.instance.getSetting('online_grading_enabled'), '1');
    await DatabaseHelper.instance.setSetting('online_grading_enabled', '0');
    expect(await DatabaseHelper.instance.getSetting('online_grading_enabled'), '0');
  });

  test('a fresh install and an upgraded database end up with the same schema', () async {
    // upgraded
    final old = await databaseFactoryFfi.openDatabase(
      oldDbPath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, v) async {
          for (final ddl in _v1Schema) {
            await db.execute(ddl);
          }
        },
      ),
    );
    await old.close();
    DatabaseHelper.testDbPath = oldDbPath;
    final upgraded = await DatabaseHelper.instance.database;
    final upgradedDiag = await tableInfo(upgraded, 'diagnoses');
    final upgradedPatients = await tableInfo(upgraded, 'patients');
    final upgradedSettings = await tableInfo(upgraded, 'app_settings');
    await DatabaseHelper.instance.close();

    // fresh
    DatabaseHelper.testDbPath = freshDbPath;
    final fresh = await DatabaseHelper.instance.database;
    expect(await tableInfo(fresh, 'diagnoses'), upgradedDiag);
    expect(await tableInfo(fresh, 'patients'), upgradedPatients);
    expect(await tableInfo(fresh, 'app_settings'), upgradedSettings);
    expect((await fresh.rawQuery('PRAGMA user_version')).first.values.first, 4);
  });

  test('Diagnosis tolerates a damaged class_probabilities value', () {
    final d = Diagnosis.fromMap({
      'id': 1,
      'image_id': 1,
      'prediction': 'No DR',
      'confidence': 0.9,
      'model_version': 'm',
      'detailed_grade': 'Mild',
      'class_probabilities': '{not json',
      'online_model_version': 'v',
    });
    expect(d.classProbabilities, isNull);
    expect(d.hasOnlineGrade, isFalse);
    expect(d.prediction, 'No DR');
  });
}
