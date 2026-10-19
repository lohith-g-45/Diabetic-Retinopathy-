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
import 'package:dr_screening_app/screens/dashboard_screen.dart';
import 'package:dr_screening_app/screens/patient_detail_screen.dart';
import 'package:dr_screening_app/screens/visit_detail_screen.dart';
import 'package:dr_screening_app/utils/app_log.dart';

/// What a doctor sees when the database misbehaves: a plain message and "Try again" (or a plain snackbar),
/// never an exception, never a crash, and the screen works again once the problem is gone.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late List<String> logged;
  late int patientId;
  late Visit visit;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_db_error_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    logged = [];
    AppLog.sink = logged.add;
    final db = DatabaseHelper.instance;
    patientId = await db.insertPatient(Patient(name: 'Asha Rao', age: 54, gender: 'Female', phone: '9000000001', createdAt: '2026-09-01T10:00:00'));
    final visitId = await db.insertVisit(Visit(patientId: patientId, visitDate: '2026-10-18', eyeSide: 'L'));
    final imageId = await db.insertImage(ImageRecord(visitId: visitId, localFilePath: p.join(tmp.path, 'missing.jpg'), source: 'captured', timestamp: 't'));
    await db.insertDiagnosis(Diagnosis(imageId: imageId, prediction: 'No DR', confidence: 0.93, modelVersion: 'mobilenetv2-aptos-v1'));
    visit = (await db.getVisitsForPatient(patientId)).single;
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

  Future<void> sql(WidgetTester tester, String statement) async {
    await tester.runAsync(() async => (await DatabaseHelper.instance.database).execute(statement));
  }

  Future<void> settle(WidgetTester tester, {bool Function()? until, int rounds = 30}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
      if (until != null && until()) return;
    }
  }

  Future<void> show(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: screen));
  }

  final errorView = find.byKey(const Key('error-retry-view'));
  final retry = find.byKey(const Key('error-retry-button'));

  void expectNothingTechnical(WidgetTester tester) {
    final shown = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? '').join(' | ');
    for (final bad in ['Exception', 'DatabaseException', 'no such table', 'SqliteException', 'sqlite', 'SQL', 'patients_hidden', '#0']) {
      expect(shown, isNot(contains(bad)), reason: 'the screen must not show "$bad"');
    }
  }

  group('Patient list (dashboard)', () {
    Widget dashboard({Future<void> Function()? signOut}) => DashboardScreen(currentEmail: () => 'doctor@example.com', signOut: signOut);

    testWidgets('a failing load: plain message and Try again; no crash; recovers when the problem is gone', (tester) async {
      await sql(tester, 'ALTER TABLE patients RENAME TO patients_hidden');
      await show(tester, dashboard());
      await settle(tester, until: () => errorView.evaluate().isNotEmpty);

      expect(errorView, findsOneWidget);
      expect(find.text('Could not load the patient list. Please try again.'), findsOneWidget);
      expectNothingTechnical(tester);
      expect(tester.takeException(), isNull);
      expect(logged.join('\n'), contains('load patient list'), reason: 'the detail went to the log helper');

      await sql(tester, 'ALTER TABLE patients_hidden RENAME TO patients');
      await tester.tap(retry);
      await settle(tester, until: () => find.text('Asha Rao').evaluate().isNotEmpty);

      expect(errorView, findsNothing);
      expect(find.text('Asha Rao'), findsOneWidget);
    });

    testWidgets('empty database: says so; a search with no match says that instead', (tester) async {
      await sql(tester, 'DELETE FROM diagnoses');
      await sql(tester, 'DELETE FROM images');
      await sql(tester, 'DELETE FROM visits');
      await sql(tester, 'DELETE FROM patients');
      await show(tester, dashboard());
      await settle(tester, until: () => find.byKey(const Key('empty-patients')).evaluate().isNotEmpty);
      expect(find.text('No patients yet. Tap + to add one.'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'zzz');
      await settle(tester, until: () => find.text('No patients match your search.').evaluate().isNotEmpty);
      expect(find.text('No patients match your search.'), findsOneWidget);
    });

    testWidgets('a sign-out that fails shows a plain message and stays signed in', (tester) async {
      await show(tester, dashboard(signOut: () async => throw StateError('network down at /secret/path')));
      await settle(tester, until: () => find.text('Asha Rao').evaluate().isNotEmpty);

      await tester.tap(find.byTooltip('Sign out (doctor@example.com)'));
      await settle(tester, rounds: 6);

      expect(find.text('Could not sign out. Please try again.'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.text('Asha Rao'), findsOneWidget, reason: 'still on the list');
    });
  });

  group('Patient screen', () {
    Future<Patient> patient(WidgetTester tester) async => (await tester.runAsync(() => DatabaseHelper.instance.getPatient(patientId)))!;

    testWidgets('a failing visit list: plain message and Try again; recovers', (tester) async {
      await sql(tester, 'ALTER TABLE visits RENAME TO visits_hidden');
      await show(tester, PatientDetailScreen(patient: await patient(tester)));
      await settle(tester, until: () => errorView.evaluate().isNotEmpty);

      expect(find.text('Could not load the visits. Please try again.'), findsOneWidget);
      expectNothingTechnical(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Asha Rao'), findsWidgets, reason: 'the patient\'s details are still there');

      await sql(tester, 'ALTER TABLE visits_hidden RENAME TO visits');
      await tester.tap(retry);
      await settle(tester, until: () => errorView.evaluate().isEmpty && find.textContaining('Eye: L').evaluate().isNotEmpty);

      expect(errorView, findsNothing);
      expect(find.textContaining('Eye: L'), findsOneWidget);
    });

    testWidgets('one visit whose photo/result cannot be read does not break the list', (tester) async {
      await sql(tester, 'ALTER TABLE images RENAME TO images_hidden');
      await show(tester, PatientDetailScreen(patient: await patient(tester)));
      await settle(tester, until: () => find.textContaining('Eye: L').evaluate().isNotEmpty);

      expect(find.textContaining('Eye: L'), findsOneWidget, reason: 'the visit is listed, without photo and result');
      expect(errorView, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('deleting a patient that fails: plain message, nothing changed, screen still usable', (tester) async {
      await sql(tester, "CREATE TRIGGER block_patient_delete BEFORE DELETE ON patients BEGIN SELECT RAISE(ABORT, 'simulated failure'); END");
      await show(tester, PatientDetailScreen(patient: await patient(tester)));
      await settle(tester, until: () => find.textContaining('Eye: L').evaluate().isNotEmpty);

      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Patient'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await settle(tester, until: () => find.textContaining('Could not delete the patient').evaluate().isNotEmpty);

      expect(find.text('Could not delete the patient. Nothing was changed. Please try again.'), findsOneWidget);
      expect(find.textContaining('simulated'), findsNothing);
      expect(find.byType(PopupMenuButton<String>), findsOneWidget, reason: 'the menu is back (not stuck on a spinner)');
      final rows = await tester.runAsync(() async => (await DatabaseHelper.instance.database).query('patients'));
      expect(rows, hasLength(1));
    });
  });

  group('Visit screen', () {
    testWidgets('a failing load: plain message and Try again; recovers', (tester) async {
      await sql(tester, 'ALTER TABLE images RENAME TO images_hidden');
      await show(tester, VisitDetailScreen(visit: visit));
      await settle(tester, until: () => errorView.evaluate().isNotEmpty);

      expect(find.text('Could not load this visit. Please try again.'), findsOneWidget);
      expectNothingTechnical(tester);
      expect(tester.takeException(), isNull);

      await sql(tester, 'ALTER TABLE images_hidden RENAME TO images');
      await tester.tap(retry);
      await settle(tester, until: () => find.text('No DR').evaluate().isNotEmpty);

      expect(errorView, findsNothing);
      expect(find.text('Confidence: 93.0%'), findsOneWidget);
    });

    testWidgets('deleting a visit that fails: plain message, nothing changed, the delete button is back', (tester) async {
      await sql(tester, "CREATE TRIGGER block_visit_delete BEFORE DELETE ON visits BEGIN SELECT RAISE(ABORT, 'simulated failure'); END");
      await show(tester, VisitDetailScreen(visit: visit));
      await settle(tester, until: () => find.text('No DR').evaluate().isNotEmpty);

      await tester.tap(find.byTooltip('Delete visit'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await settle(tester, until: () => find.textContaining('Could not delete the visit').evaluate().isNotEmpty);

      expect(find.text('Could not delete the visit. Nothing was changed. Please try again.'), findsOneWidget);
      expect(find.byTooltip('Delete visit'), findsOneWidget);
      final rows = await tester.runAsync(() async => (await DatabaseHelper.instance.database).query('visits'));
      expect(rows, hasLength(1));
    });
  });
}
