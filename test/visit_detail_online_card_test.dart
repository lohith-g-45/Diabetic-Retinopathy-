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

/// The real visit detail screen over a real (temporary) database: the offline
/// result must stay as it was and come first, with the online card below it.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_visit_detail_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
  });

  tearDown(() async {
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<Visit> seedVisit({Diagnosis Function(int imageId)? diagnosis}) async {
    final db = DatabaseHelper.instance;
    final patientId = await db.insertPatient(
      Patient(name: 'Test Patient', age: 50, gender: 'F', phone: '9000000000', createdAt: '2026-10-18T10:00:00', consentGiven: true, consentAt: '2026-10-18T09:00:00', consentVersion: 'v1', consentRecordedBy: 'uid-test'),
    );
    final visitId = await db.insertVisit(Visit(patientId: patientId, visitDate: '2026-10-18', eyeSide: 'L'));
    final imageId = await db.insertImage(
      ImageRecord(
        visitId: visitId,
        localFilePath: p.join(tmp.path, 'missing.jpg'),
        source: 'uploaded',
        timestamp: '2026-10-18T10:01:00',
      ),
    );
    if (diagnosis != null) await db.insertDiagnosis(diagnosis(imageId));
    return (await db.getVisitsForPatient(patientId)).single;
  }

  /// The screen reads the database with real I/O, whose completions arrive in
  /// real time while widget tests run on fake time: alternate "wait a little in
  /// real time" and "pump a frame" until the loading spinner is gone.
  Future<void> openVisit(WidgetTester tester, Visit visit) async {
    // The screen is a lazily built list led by a square image, so on the default
    // 800x600 test surface the cards would be below the fold and never built.
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: VisitDetailScreen(visit: visit)));
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
    }
    // let the online card finish reading its own setting
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
  }

  testWidgets('offline result first and unchanged; online card below it (switch off by default)', (tester) async {
    final visit = await tester.runAsync(
      () => seedVisit(
        diagnosis: (id) => Diagnosis(
          imageId: id,
          prediction: 'Referable DR',
          confidence: 0.912,
          modelVersion: 'mobilenetv2-aptos-v1',
        ),
      ),
    );
    await openVisit(tester, visit!);

    final offlineTitle = find.text('Referable DR');
    final onlineTitle = find.text('Detailed grading (online)');
    expect(offlineTitle, findsOneWidget);
    expect(find.text('Confidence: 91.2%'), findsOneWidget);
    expect(find.text('Model: mobilenetv2-aptos-v1'), findsOneWidget);
    expect(onlineTitle, findsOneWidget);
    expect(find.byKey(const Key('online-card-off')), findsOneWidget, reason: 'switch is off by default');

    expect(
      tester.getTopLeft(offlineTitle).dy,
      lessThan(tester.getTopLeft(onlineTitle).dy),
      reason: 'the on-device result must come first',
    );
  });

  testWidgets('a stored online grade is shown below the offline result, and a disagreement is flagged by the banner',
      (tester) async {
    final visit = await tester.runAsync(
      () => seedVisit(
        diagnosis: (id) => Diagnosis(
          imageId: id,
          prediction: 'No DR',
          confidence: 0.88,
          modelVersion: 'mobilenetv2-aptos-v1',
          detailedGrade: 'Moderate',
          classProbabilities: const {'No DR': 0.05, 'Mild': 0.1, 'Moderate': 0.6, 'Severe': 0.15, 'Proliferative': 0.1},
          onlineModelVersion: 'v1-qwk0.80',
        ),
      ),
    );
    await openVisit(tester, visit!);

    expect(find.text('No DR'), findsWidgets);
    expect(find.text('Confidence: 88.0%'), findsOneWidget);
    expect(find.byKey(const Key('online-card-done')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('online-card-top-class'))).data, 'Moderate');
    expect(find.byKey(const Key('uncertainty-banner')), findsOneWidget);
    expect(find.text('The on-device and online results disagree.'), findsOneWidget);
    expect(find.textContaining('Results differ'), findsNothing, reason: 'the old box is gone');
    expect(
      tester.getTopLeft(find.byKey(const Key('uncertainty-banner'))).dy,
      lessThan(tester.getTopLeft(find.text('Detailed grading (online)')).dy),
    );
  });

  testWidgets('a visit with no diagnosis shows no online card', (tester) async {
    final visit = await tester.runAsync(() => seedVisit());
    await openVisit(tester, visit!);
    expect(find.text('No diagnosis recorded for this visit.'), findsOneWidget);
    expect(find.text('Detailed grading (online)'), findsNothing);
  });
}
