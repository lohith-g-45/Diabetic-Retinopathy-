// Phase 1 regression check for the on-device binary DR model integration.
//
// Runs on a real device (not plain `flutter test`, which can't exercise
// the real tflite_flutter interpreter or sqflite platform channels).
// Deliberately additive-only — verification, not a rewrite.
//
// Note: the two sample images below are real labeled retina photos the
// project sourced and hand-verified earlier this sprint, NOT literally
// pulled from the APTOS validation set (that raw dataset was never
// downloaded onto this machine) — they're the closest real substitute
// actually available to test against.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/services/dr_inference_service.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const noDrPath = '/sdcard/Download/no_dr_test_case.jpg';
  const referableDrPath = '/sdcard/Download/referable_dr_test_case.jpg';

  testWidgets('dr_model.tflite loads and predict() runs on known samples', (tester) async {
    debugPrint('--- 1. Model load + predict() ---');

    final noDrResult = await DrInferenceService.instance.predict(noDrPath);
    debugPrint(
      'Sample [known No DR]      -> label="${noDrResult.label}", '
      'confidence=${(noDrResult.confidence * 100).toStringAsFixed(1)}%',
    );

    final drResult = await DrInferenceService.instance.predict(referableDrPath);
    debugPrint(
      'Sample [known Referable DR] -> label="${drResult.label}", '
      'confidence=${(drResult.confidence * 100).toStringAsFixed(1)}%',
    );

    expect(noDrResult.label, 'No DR');
    expect(drResult.label, 'Referable DR');
    // The corrected-confidence fix: a "No DR" call must show HIGH
    // confidence in "No DR", not the low raw P(DR) value.
    expect(noDrResult.confidence, greaterThan(0.5));
  });

  testWidgets('Diagnosis row is saved and read back correctly from the DB', (tester) async {
    debugPrint('--- 2. Database save/retrieve ---');

    // Disposable DB file, separate from the app's real data.
    DatabaseHelper.testDbPath =
        '/data/data/io.github.lohithg45.drscreening/cache/verification_test.db';
    await DatabaseHelper.instance.close();

    final prediction = await DrInferenceService.instance.predict(referableDrPath);

    final patientId = await DatabaseHelper.instance.insertPatient(
      Patient(
        name: 'Verification Patient',
        age: 50,
        gender: 'Other',
        phone: '0000000000',
        createdAt: DateTime.now().toIso8601String(),
      ),
    );
    final visitId = await DatabaseHelper.instance.insertVisit(
      Visit(
        patientId: patientId,
        visitDate: DateTime.now().toIso8601String().split('T').first,
        eyeSide: 'L',
      ),
    );
    final imageId = await DatabaseHelper.instance.insertImage(
      ImageRecord(
        visitId: visitId,
        localFilePath: referableDrPath,
        source: 'uploaded',
        timestamp: DateTime.now().toIso8601String(),
      ),
    );
    await DatabaseHelper.instance.insertDiagnosis(
      Diagnosis(
        imageId: imageId,
        prediction: prediction.label,
        confidence: prediction.confidence,
        modelVersion: DrInferenceService.modelVersion,
      ),
    );

    // Read back the RAW row, not just the typed model, to see exactly
    // what's actually sitting in the database.
    final db = await DatabaseHelper.instance.database;
    final rawRows = await db.query('diagnoses', where: 'image_id = ?', whereArgs: [imageId]);
    debugPrint('Raw diagnoses row: ${rawRows.first}');

    final readBack = await DatabaseHelper.instance.getDiagnosisForImage(imageId);
    debugPrint(
      'Read back via getDiagnosisForImage() -> prediction="${readBack?.prediction}", '
      'confidence=${readBack?.confidence}, model_version="${readBack?.modelVersion}"',
    );

    expect(readBack, isNotNull);
    expect(readBack!.prediction, prediction.label);
    expect(readBack.confidence, prediction.confidence);
    expect(readBack.modelVersion, DrInferenceService.modelVersion);

    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
  });
}
