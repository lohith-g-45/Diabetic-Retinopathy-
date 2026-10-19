import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/consent/consent_text.dart';
import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/screens/patient_detail_screen.dart';
import 'package:dr_screening_app/services/consent_gate.dart';
import 'package:dr_screening_app/services/consent_service.dart';

/// The real Patient screen (consent card, Record / Withdraw consent, the consent
/// screen) over a real temporary database.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late DateTime now;
  String? uid;
  late int patientId;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_patient_consent_ui_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    now = DateTime(2026, 10, 18, 12);
    uid = 'firebase-uid-123';
    final db = DatabaseHelper.instance;
    patientId = await db.insertPatient(
      Patient(name: 'Asha Rao', age: 54, gender: 'Female', phone: '9000000001', createdAt: '2026-09-01T10:00:00'),
    );
    // an existing visit with a photo and a result, to prove consent changes never touch them
    final visitId = await db.insertVisit(Visit(patientId: patientId, visitDate: '2026-09-01', eyeSide: 'L'));
    final imageId = await db.insertImage(
      ImageRecord(visitId: visitId, localFilePath: p.join(tmp.path, 'missing.jpg'), source: 'captured', timestamp: '2026-09-01T10:05:00'),
    );
    await db.insertDiagnosis(
      Diagnosis(imageId: imageId, prediction: 'No DR', confidence: 0.93, modelVersion: 'mobilenetv2-aptos-v1'),
    );
  });

  tearDown(() async {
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

  ConsentService service() => ConsentService(currentUid: () => uid, clock: () => now);

  Future<void> settle(WidgetTester tester, {bool Function()? until, int rounds = 30}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
      if (until != null && until()) return;
    }
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final patient = (await tester.runAsync(() => DatabaseHelper.instance.getPatient(patientId)))!;
    await tester.pumpWidget(MaterialApp(home: PatientDetailScreen(patient: patient, consentService: service())));
    await settle(tester, until: () => find.byType(CircularProgressIndicator).evaluate().isEmpty, rounds: 20);
  }

  Future<Patient> stored(WidgetTester tester) async =>
      (await tester.runAsync(() => DatabaseHelper.instance.getPatient(patientId)))!;

  Future<Map<String, int>> counts(WidgetTester tester) async => (await tester.runAsync(() async {
        final db = await DatabaseHelper.instance.database;
        return {
          for (final t in ['patients', 'visits', 'images', 'diagnoses'])
            t: (await db.rawQuery('SELECT COUNT(*) AS c FROM $t')).single['c'] as int,
        };
      }))!;

  String statusText(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('consent-status'))).data!;

  final recordButton = find.byKey(const Key('consent-record-button'));
  final withdrawButton = find.byKey(const Key('consent-withdraw-button'));

  /// patient screen -> consent screen -> tick -> Record consent
  Future<void> recordThroughUi(WidgetTester tester) async {
    await tester.tap(recordButton);
    await tester.pumpAndSettle();
    expect(find.text('Patient consent'), findsOneWidget, reason: 'the consent screen opened');
    await tester.tap(find.byKey(const Key('consent-checkbox')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('consent-record')));
    await settle(tester, until: () => find.text('Patient consent').evaluate().isEmpty);
  }

  testWidgets('a patient without consent: status "Not recorded", only "Record consent" is offered', (tester) async {
    await open(tester);

    expect(statusText(tester), 'Not recorded. Online grading is off for this patient.');
    expect(recordButton, findsOneWidget);
    expect(withdrawButton, findsNothing);
    expect(find.text('On-device screening does not need consent.'), findsOneWidget);
    expect(find.text('New Visit'), findsOneWidget, reason: 'screening is not blocked');
  });

  testWidgets('Record consent opens the consent screen: full text, unticked box, button disabled until ticked',
      (tester) async {
    await open(tester);
    await tester.tap(recordButton);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('consent-text')), findsOneWidget);
    expect(find.text(kConsentTitle), findsOneWidget);
    for (final paragraph in kConsentParagraphs) {
      expect(find.text(paragraph), findsOneWidget);
    }
    expect(tester.widget<CheckboxListTile>(find.byKey(const Key('consent-checkbox'))).value, isFalse, reason: 'never pre-ticked');
    expect(tester.widget<FilledButton>(find.byKey(const Key('consent-record'))).onPressed, isNull);

    await tester.tap(find.byKey(const Key('consent-checkbox')));
    await tester.pump();
    expect(tester.widget<FilledButton>(find.byKey(const Key('consent-record'))).onPressed, isNotNull);
  });

  testWidgets('recording consent through the UI stores it, shows the date and offers "Withdraw consent"', (tester) async {
    await open(tester);

    await recordThroughUi(tester);

    expect(find.text('Consent recorded'), findsOneWidget);
    expect(statusText(tester), 'Given on 18 Oct 2026 (consent text $kConsentVersion)');
    expect(withdrawButton, findsOneWidget);
    expect(recordButton, findsNothing);
    final p = await stored(tester);
    expect(p.consentStatus, ConsentStatus.given);
    expect(p.consentRecordedBy, 'firebase-uid-123');
    expect(p.consentVersion, kConsentVersion);
  });

  testWidgets('cancelling the consent screen records nothing', (tester) async {
    await open(tester);
    await tester.tap(recordButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('consent-checkbox')));
    await tester.pump();

    await tester.tap(find.byKey(const Key('consent-cancel')));
    await tester.pumpAndSettle();

    expect(statusText(tester), 'Not recorded. Online grading is off for this patient.');
    expect((await stored(tester)).consentGiven, isFalse);
  });

  testWidgets('nobody signed in: a plain message, the consent screen stays open, NOTHING is stored', (tester) async {
    uid = null;
    await open(tester);
    await tester.tap(recordButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('consent-checkbox')));
    await tester.pump();

    await tester.tap(find.byKey(const Key('consent-record')));
    await settle(tester, until: () => find.text(kNoSignedInUserMessage).evaluate().isNotEmpty);

    expect(find.text(kNoSignedInUserMessage), findsOneWidget);
    expect(find.textContaining('NoSignedIn'), findsNothing);
    expect(find.text('Patient consent'), findsOneWidget, reason: 'still on the consent screen');
    final p = await stored(tester);
    expect(p.consentGiven, isFalse);
    expect(p.consentRecordedBy, isNull, reason: 'no empty or fake value');
    expect(tester.widget<FilledButton>(find.byKey(const Key('consent-record'))).onPressed, isNotNull, reason: 'it can be tried again');
  });

  testWidgets('withdrawing asks first; Cancel changes nothing', (tester) async {
    await tester.runAsync(() => service().record(patientId));
    await open(tester);
    expect(statusText(tester), startsWith('Given on 18 Oct 2026'));

    await tester.tap(withdrawButton);
    await tester.pumpAndSettle();
    expect(find.text('Withdraw consent?'), findsOneWidget);
    expect(find.textContaining('Online detailed grading will stop for Asha Rao'), findsOneWidget);
    expect(find.textContaining('existing records stay on this phone'), findsOneWidget);

    await tester.tap(find.byKey(const Key('withdraw-cancel')));
    await tester.pumpAndSettle();

    expect(statusText(tester), startsWith('Given'));
    expect((await stored(tester)).consentGiven, isTrue);
  });

  testWidgets('confirming a withdrawal records the date, stops online grading and KEEPS every record', (tester) async {
    await tester.runAsync(() => service().record(patientId));
    final before = await counts(tester);
    await open(tester);

    now = DateTime(2026, 10, 20, 9, 30);
    await tester.tap(withdrawButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('withdraw-confirm')));
    await settle(tester, until: () => find.text('Consent withdrawn').evaluate().isNotEmpty);

    expect(find.text('Consent withdrawn'), findsOneWidget);
    expect(statusText(tester), 'Withdrawn on 20 Oct 2026. Online grading is off for this patient.');
    expect(recordButton, findsOneWidget, reason: 'consent can be recorded again');
    expect(withdrawButton, findsNothing);

    final p = await stored(tester);
    expect(p.consentStatus, ConsentStatus.withdrawn);
    expect(p.consentGiven, isFalse);
    expect(p.consentWithdrawnAt, now.toIso8601String());
    expect(await counts(tester), before, reason: 'no patient, visit, image or result was deleted');
    // the visit history on the screen is still there
    expect(find.textContaining('No DR'), findsWidgets);
  });

  testWidgets('re-consent after a withdrawal creates a new date and clears the withdrawal', (tester) async {
    await tester.runAsync(() => service().record(patientId));
    now = DateTime(2026, 10, 20, 9, 30);
    await tester.runAsync(() => service().withdraw(patientId));
    await open(tester);
    expect(statusText(tester), startsWith('Withdrawn on 20 Oct 2026'));

    now = DateTime(2026, 11, 2, 15, 45);
    await recordThroughUi(tester);

    expect(statusText(tester), 'Given on 2 Nov 2026 (consent text $kConsentVersion)');
    final p = await stored(tester);
    expect(p.consentAt, now.toIso8601String());
    expect(p.consentWithdrawnAt, isNull);
    expect(p.consentStatus, ConsentStatus.given);
  });

  testWidgets('editing the patient from this screen keeps the consent', (tester) async {
    await tester.runAsync(() => service().record(patientId));
    await open(tester);

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit Patient'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('consent-checkbox')), findsNothing, reason: 'no consent step when editing');
    await tester.enterText(find.widgetWithText(TextFormField, 'Name'), 'Asha Rao-Iyer');
    await tester.pump();
    await tester.tap(find.byKey(const Key('update-patient')));
    await settle(tester, until: () => find.text('Patient updated').evaluate().isNotEmpty);

    expect(statusText(tester), startsWith('Given on 18 Oct 2026'));
    final p = await stored(tester);
    expect(p.name, 'Asha Rao-Iyer');
    expect(p.consentGiven, isTrue);
    expect(p.consentRecordedBy, 'firebase-uid-123');
  });
}
