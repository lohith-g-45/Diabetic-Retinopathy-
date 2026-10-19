import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';

/// Deleting a patient or a visit must leave no photo file behind. The app writes
/// photos in exactly one place (the photo folder; upload copies are built in memory,
/// the picker's cache copies are removed by the cache sweeper), and these tests prove
/// that deleting the records removes every file those records point at.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late Directory photos;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_delete_files_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    photos = await Directory(p.join(tmp.path, 'retina_images')).create();
  });

  tearDown(() async {
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  /// A patient with [visits] visits; each visit has [imagesPerVisit] real photo files and a result.
  Future<({int patientId, List<String> files, List<int> visitIds})> seed(String name, {int visits = 2, int imagesPerVisit = 1}) async {
    final db = DatabaseHelper.instance;
    final patientId = await db.insertPatient(
      Patient(name: name, age: 50, gender: 'Female', phone: '9000000000', createdAt: '2026-10-18T10:00:00'),
    );
    final files = <String>[];
    final visitIds = <int>[];
    for (var v = 0; v < visits; v++) {
      final visitId = await db.insertVisit(Visit(patientId: patientId, visitDate: '2026-10-1${v + 1}', eyeSide: v.isEven ? 'L' : 'R'));
      visitIds.add(visitId);
      for (var i = 0; i < imagesPerVisit; i++) {
        final file = File(p.join(photos.path, '${name}_v${v}_i$i.jpg'))..writeAsBytesSync([1, 2, 3]);
        files.add(file.path);
        final imageId = await db.insertImage(
          ImageRecord(visitId: visitId, localFilePath: file.path, source: 'captured', timestamp: '2026-10-18T10:01:00'),
        );
        await db.insertDiagnosis(Diagnosis(imageId: imageId, prediction: 'No DR', confidence: 0.9, modelVersion: 'm'));
      }
    }
    return (patientId: patientId, files: files, visitIds: visitIds);
  }

  List<String> filesLeft() => photos.listSync(recursive: true).whereType<File>().map((f) => p.basename(f.path)).toList()..sort();

  test('deleting a patient removes every photo of every visit, and only theirs', () async {
    final a = await seed('alice', visits: 3, imagesPerVisit: 2);
    final b = await seed('bob', visits: 1);
    expect(filesLeft(), hasLength(7));

    await DatabaseHelper.instance.deletePatient(a.patientId);

    for (final f in a.files) {
      expect(File(f).existsSync(), isFalse, reason: f);
    }
    expect(filesLeft(), ['bob_v0_i0.jpg'], reason: 'the other patient\'s photo stays');
    expect(File(b.files.single).existsSync(), isTrue);
    final db = await DatabaseHelper.instance.database;
    expect((await db.query('visits', where: 'patient_id = ?', whereArgs: [a.patientId])), isEmpty);
    expect((await db.query('images')).length, 1);
    expect((await db.query('diagnoses')).length, 1);
  });

  test('deleting a visit removes that visit\'s photos and keeps the others', () async {
    final a = await seed('alice', visits: 2, imagesPerVisit: 2);

    await DatabaseHelper.instance.deleteVisit(a.visitIds.first);

    expect(filesLeft(), ['alice_v1_i0.jpg', 'alice_v1_i1.jpg']);
    expect(await DatabaseHelper.instance.getVisitsForPatient(a.patientId), hasLength(1));
  });

  test('a photo that is already gone does not stop the records being deleted', () async {
    final a = await seed('alice', visits: 2);
    File(a.files.first).deleteSync();

    await DatabaseHelper.instance.deletePatient(a.patientId);

    expect(filesLeft(), isEmpty);
    expect(await DatabaseHelper.instance.getPatient(a.patientId), isNull);
  });

  test('the photo folder is empty after every patient is deleted (no other file location is used)', () async {
    final a = await seed('alice');
    final b = await seed('bob', visits: 3);
    await DatabaseHelper.instance.deletePatient(a.patientId);
    await DatabaseHelper.instance.deletePatient(b.patientId);
    expect(filesLeft(), isEmpty);
    // nothing else was created next to the database either
    final others = tmp.listSync().map((e) => p.basename(e.path)).where((n) => !n.startsWith('test.db') && n != 'retina_images');
    expect(others, isEmpty);
  });
}
