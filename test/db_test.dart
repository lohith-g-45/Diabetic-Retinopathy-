import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';

void main() {
  setUpAll(() {
    // Route sqflite through the FFI-backed native SQLite build so the
    // DatabaseHelper can run in a plain `flutter test` process.
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late String testDbPath;

  setUp(() async {
    // Fresh, disposable db file per test — separate from the app's real
    // database file, and wiped before every run so no state leaks in.
    testDbPath = join(Directory.systemTemp.path, 'dr_screening_app_test.db');
    final file = File(testDbPath);
    if (await file.exists()) {
      await file.delete();
    }
    DatabaseHelper.testDbPath = testDbPath;
  });

  tearDown(() async {
    await DatabaseHelper.instance.close();
    final file = File(testDbPath);
    if (await file.exists()) {
      await file.delete();
    }
  });

  test('insert and retrieve patient, visit, image, diagnosis', () async {
    final dbHelper = DatabaseHelper.instance;

    // ---- Patient ----
    final patient = Patient(
      name: 'Test Patient',
      age: 45,
      gender: 'Male',
      phone: '9999999999',
      createdAt: DateTime.now().toIso8601String(),
    );
    final patientId = await dbHelper.insertPatient(patient);
    final savedPatient = await dbHelper.getPatient(patientId);
    debugPrint('Patient: ${savedPatient?.toMap()}');
    expect(savedPatient, isNotNull);
    expect(savedPatient!.name, 'Test Patient');
    expect(savedPatient.age, 45);
    expect(savedPatient.gender, 'Male');
    expect(savedPatient.phone, '9999999999');

    // ---- Visit ----
    final visit = Visit(
      patientId: patientId,
      visitDate: DateTime.now().toIso8601String().split('T').first,
      eyeSide: 'L',
      notes: null,
    );
    final visitId = await dbHelper.insertVisit(visit);
    final visitsForPatient = await dbHelper.getVisitsForPatient(patientId);
    debugPrint('Visits for patient: ${visitsForPatient.map((v) => v.toMap())}');
    expect(visitsForPatient.length, 1);
    expect(visitsForPatient.first.id, visitId);
    expect(visitsForPatient.first.eyeSide, 'L');

    // ---- Image ----
    final image = ImageRecord(
      visitId: visitId,
      localFilePath: '/fake/path/image.jpg',
      source: 'uploaded',
      timestamp: DateTime.now().toIso8601String(),
    );
    final imageId = await dbHelper.insertImage(image);
    final imagesForVisit = await dbHelper.getImagesForVisit(visitId);
    debugPrint('Images for visit: ${imagesForVisit.map((i) => i.toMap())}');
    expect(imagesForVisit.length, 1);
    expect(imagesForVisit.first.id, imageId);
    expect(imagesForVisit.first.source, 'uploaded');

    // ---- Diagnosis ----
    final diagnosis = Diagnosis(
      imageId: imageId,
      prediction: 'No Referable DR',
      confidence: 0.87,
      modelVersion: 'v0-test',
    );
    await dbHelper.insertDiagnosis(diagnosis);
    final savedDiagnosis = await dbHelper.getDiagnosisForImage(imageId);
    debugPrint('Diagnosis: ${savedDiagnosis?.toMap()}');
    expect(savedDiagnosis, isNotNull);
    expect(savedDiagnosis!.prediction, 'No Referable DR');
    expect(savedDiagnosis.confidence, 0.87);
    expect(savedDiagnosis.modelVersion, 'v0-test');

    // ---- Search ----
    final searchResults = await dbHelper.searchPatientsByName('Test');
    debugPrint('Search results for "Test": ${searchResults.map((p) => p.toMap())}');
    expect(searchResults.length, 1);
    expect(searchResults.first.id, patientId);
  });
}
