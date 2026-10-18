import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/screens/visit_detail_screen.dart';
import 'package:dr_screening_app/services/dr_inference_service.dart';
import 'package:dr_screening_app/services/visit_save_service.dart';
import 'package:dr_screening_app/utils/app_log.dart';

/// "Analyse again": a visit that was saved but has no result can be analysed later.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late List<String> logged;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_reanalyse_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    logged = [];
    AppLog.sink = logged.add;
  });

  tearDown(() async {
    AppLog.sink = (line) {};
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    for (var i = 0; i < 10; i++) {
      try {
        if (await tmp.exists()) await tmp.delete(recursive: true);
        break;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  Future<Visit> seed({bool withImage = true, bool withDiagnosis = false}) async {
    final db = DatabaseHelper.instance;
    final patientId = await db.insertPatient(
      Patient(name: 'Test Patient', age: 50, gender: 'F', phone: '9000000000', createdAt: '2026-10-18T10:00:00'),
    );
    final visitId = await db.insertVisit(Visit(patientId: patientId, visitDate: '2026-10-18', eyeSide: 'L'));
    if (withImage) {
      final imageId = await db.insertImage(
        ImageRecord(
          visitId: visitId,
          localFilePath: p.join(tmp.path, 'missing.jpg'),
          source: 'uploaded',
          timestamp: '2026-10-18T10:01:00',
        ),
      );
      if (withDiagnosis) {
        await db.insertDiagnosis(
          Diagnosis(imageId: imageId, prediction: 'No DR', confidence: 0.97, modelVersion: 'mobilenetv2-aptos-v1'),
        );
      }
    }
    return (await db.getVisitsForPatient(patientId)).single;
  }

  Future<void> settle(WidgetTester tester, {bool Function()? until, int rounds = 40}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
      if (until != null && until()) return;
    }
  }

  Future<void> open(WidgetTester tester, Visit visit, VisitSaveService service) async {
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: VisitDetailScreen(visit: visit, saveService: service)));
    await settle(tester, until: () => find.text('Visit').evaluate().isEmpty && find.byType(CircularProgressIndicator).evaluate().isEmpty, rounds: 20);
  }

  VisitSaveService service({Future<DrPrediction> Function(String)? predict}) => VisitSaveService(
        predict: predict ?? (_) async => DrPrediction(label: 'Referable DR', confidence: 0.9),
        startOnlineGrading: (_, _) async => false,
      );

  final button = find.byKey(const Key('analyse-again'));

  testWidgets('a visit without a result offers "Analyse again"; tapping it stores and shows the result', (tester) async {
    final visit = (await tester.runAsync(() => seed()))!;
    await open(tester, visit, service());

    expect(find.text('No diagnosis recorded for this visit.'), findsOneWidget);
    expect(button, findsOneWidget);

    await tester.tap(button);
    await settle(tester, until: () => find.text('Referable DR').evaluate().isNotEmpty);

    expect(find.text('Referable DR'), findsOneWidget);
    expect(find.text('Confidence: 90.0%'), findsOneWidget);
    expect(button, findsNothing, reason: 'there is a result now');
    expect(find.text('No diagnosis recorded for this visit.'), findsNothing);
    final rows = await tester.runAsync(() async => (await DatabaseHelper.instance.database).query('diagnoses'));
    expect(rows, hasLength(1));
  });

  testWidgets('a failed re-analysis shows a plain message, no raw text, and the button stays available', (tester) async {
    final visit = (await tester.runAsync(() => seed()))!;
    await open(
      tester,
      visit,
      service(predict: (_) async => throw Exception('Failed to load model at /data/user/0/com.example/secret.tflite')),
    );

    await tester.tap(button);
    await settle(tester, until: () => find.text('The photo could not be analysed. Please try again.').evaluate().isNotEmpty);

    expect(find.text('The photo could not be analysed. Please try again.'), findsOneWidget);
    expect(find.textContaining('Exception'), findsNothing);
    expect(find.textContaining('/data'), findsNothing);
    expect(find.textContaining('tflite'), findsNothing);
    expect(button, findsOneWidget);
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull, reason: 'it can be tried again');
    final rows = await tester.runAsync(() async => (await DatabaseHelper.instance.database).query('diagnoses'));
    expect(rows, isEmpty);
    expect(logged.join(' | '), contains('secret.tflite'), reason: 'the detail went to the log helper only');
  });

  testWidgets('a visit that already has a result does not offer it', (tester) async {
    final visit = (await tester.runAsync(() => seed(withDiagnosis: true)))!;
    await open(tester, visit, service());
    expect(button, findsNothing);
  });

  testWidgets('a visit with no photo row does not offer it', (tester) async {
    final visit = (await tester.runAsync(() => seed(withImage: false)))!;
    await open(tester, visit, service());
    expect(find.text('No diagnosis recorded for this visit.'), findsOneWidget);
    expect(button, findsNothing);
  });
}
