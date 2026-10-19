import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/consent/consent_text.dart';
import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/screens/patient_detail_screen.dart';
import 'package:dr_screening_app/services/consent_service.dart';

/// A patient who agreed under consent text v1 keeps online grading, but is not eligible for
/// sharing until consent is recorded again (under v2).
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late int patientId;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_patient_sync_consent_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    patientId = await DatabaseHelper.instance.insertPatient(
      Patient(name: 'Asha Rao', age: 54, gender: 'Female', phone: '9000000001', createdAt: '2026-09-01T10:00:00'),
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

  ConsentService service() => ConsentService(currentUid: () => 'firebase-uid-123', clock: () => DateTime(2026, 10, 19, 12));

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

  final note = find.byKey(const Key('consent-old-version-note'));
  final again = find.byKey(const Key('consent-rerecord-button'));

  testWidgets('a v1 consent: online grading is covered, sharing is not - and the card says so', (tester) async {
    await tester.runAsync(() => DatabaseHelper.instance.setPatientConsent(patientId, at: '2026-10-01T09:00:00', version: 'v1', recordedBy: 'u'));
    await open(tester);

    expect(tester.widget<Text>(find.byKey(const Key('consent-status'))).data, 'Given on 1 Oct 2026 (consent text v1)');
    expect(note, findsOneWidget);
    expect(tester.widget<Text>(note).data, contains('covers online grading but not sharing'));
    expect(again, findsOneWidget);
    expect(find.byKey(const Key('consent-withdraw-button')), findsOneWidget);
  });

  testWidgets('recording consent again stores v2, the note disappears, and the patient is eligible for sharing', (tester) async {
    await tester.runAsync(() => DatabaseHelper.instance.setPatientConsent(patientId, at: '2026-10-01T09:00:00', version: 'v1', recordedBy: 'u'));
    await open(tester);

    await tester.tap(again);
    await tester.pumpAndSettle();
    expect(find.text('Patient consent'), findsOneWidget);
    expect(find.textContaining('The server does not keep your photograph.'), findsOneWidget);
    expect(find.textContaining('share de-identified results'), findsOneWidget);
    await tester.tap(find.byKey(const Key('consent-checkbox')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('consent-record')));
    await settle(tester, until: () => find.text('Patient consent').evaluate().isEmpty);

    expect(note, findsNothing);
    expect(again, findsNothing);
    expect(tester.widget<Text>(find.byKey(const Key('consent-status'))).data, 'Given on 19 Oct 2026 (consent text $kConsentVersion)');
    final stored = (await tester.runAsync(() => DatabaseHelper.instance.getPatient(patientId)))!;
    expect(stored.consentVersion, 'v2');
    expect(stored.consentAllowsSharing, isTrue);
  });

  testWidgets('a v2 consent shows no note', (tester) async {
    await tester.runAsync(() => service().record(patientId));
    await open(tester);
    expect(note, findsNothing);
    expect(again, findsNothing);
  });

  testWidgets('a patient with no consent gets the normal "Record consent" button, not the v1 note', (tester) async {
    await open(tester);
    expect(note, findsNothing);
    expect(find.byKey(const Key('consent-record-button')), findsOneWidget);
  });
}
