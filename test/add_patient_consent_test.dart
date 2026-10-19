import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/consent/consent_text.dart';
import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/screens/add_patient_screen.dart';
import 'package:dr_screening_app/services/consent_gate.dart';
import 'package:dr_screening_app/services/consent_service.dart';

/// The real Add Patient screen over a real temporary database.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  String? uid;
  Patient? popped;
  var poppedSomething = false;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_add_patient_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    uid = 'firebase-uid-123';
    popped = null;
    poppedSomething = false;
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

  ConsentService consentService() => ConsentService(currentUid: () => uid, clock: () => DateTime(2026, 10, 18, 12));

  Future<void> settle(WidgetTester tester, {bool Function()? until, int rounds = 30}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
      if (until != null && until()) return;
    }
  }

  Future<void> open(WidgetTester tester, {Patient? existing}) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  popped = await Navigator.of(context).push<Patient>(
                    MaterialPageRoute(
                      builder: (_) => AddPatientScreen(existingPatient: existing, consentService: consentService()),
                    ),
                  );
                  poppedSomething = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> fillForm(WidgetTester tester, {String name = 'Asha Rao'}) async {
    await tester.enterText(find.widgetWithText(TextFormField, 'Name'), name);
    await tester.enterText(find.widgetWithText(TextFormField, 'Age'), '54');
    await tester.enterText(find.widgetWithText(TextFormField, 'Phone'), '9000000001');
    await tester.pump();
  }

  Future<List<Map<String, Object?>>> patientRows(WidgetTester tester) async =>
      (await tester.runAsync(() async => (await DatabaseHelper.instance.database).query('patients', orderBy: 'id')))!;

  final withConsent = find.byKey(const Key('save-with-consent'));
  final withoutConsent = find.byKey(const Key('save-without-consent'));
  final checkbox = find.byKey(const Key('consent-checkbox'));

  bool enabled(WidgetTester tester, Finder button) {
    final w = tester.widget(button);
    if (w is FilledButton) return w.onPressed != null;
    if (w is OutlinedButton) return w.onPressed != null;
    throw StateError('unexpected button type ${w.runtimeType}');
  }

  group('new patient: the consent step', () {
    testWidgets('shows the full consent text and an UNTICKED confirmation; "with consent" is disabled', (tester) async {
      await open(tester);

      expect(find.byKey(const Key('consent-text')), findsOneWidget);
      expect(find.text(kConsentTitle), findsOneWidget);
      for (final paragraph in kConsentParagraphs) {
        expect(find.text(paragraph), findsOneWidget);
      }
      expect(find.text('Consent text version $kConsentVersion'), findsOneWidget);

      expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse, reason: 'never pre-ticked');
      expect(find.text(kConsentCheckboxLabel), findsOneWidget);
      expect(enabled(tester, withConsent), isFalse, reason: 'blocked until the doctor ticks');
      expect(enabled(tester, withoutConsent), isTrue);
      expect(find.text('Save without consent (on-device screening only)'), findsOneWidget);
    });

    testWidgets('ticking enables "with consent"; un-ticking disables it again', (tester) async {
      await open(tester);

      await tester.tap(checkbox);
      await tester.pump();
      expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
      expect(enabled(tester, withConsent), isTrue);

      await tester.tap(checkbox);
      await tester.pump();
      expect(enabled(tester, withConsent), isFalse);
    });

    testWidgets('tapping the disabled "with consent" button saves nothing', (tester) async {
      await open(tester);
      await fillForm(tester);

      await tester.tap(withConsent, warnIfMissed: false);
      await settle(tester, rounds: 4);

      expect(await patientRows(tester), isEmpty);
      expect(poppedSomething, isFalse);
    });

    testWidgets('ticked + "with consent": the patient is saved WITH consent, uid, date and text version', (tester) async {
      await open(tester);
      await fillForm(tester);
      await tester.tap(checkbox);
      await tester.pump();

      await tester.tap(withConsent);
      await settle(tester, until: () => poppedSomething);

      final rows = await patientRows(tester);
      expect(rows, hasLength(1));
      expect(rows.single['name'], 'Asha Rao');
      expect(rows.single['consent_given'], 1);
      expect(rows.single['consent_recorded_by'], 'firebase-uid-123');
      expect(rows.single['consent_version'], kConsentVersion);
      expect(rows.single['consent_at'], DateTime(2026, 10, 18, 12).toIso8601String());
      expect(rows.single['consent_withdrawn_at'], isNull);

      expect(popped!.id, rows.single['id']);
      expect(popped!.consentStatus, ConsentStatus.given);
    });

    testWidgets('"Save without consent" saves the patient with NO consent (offline-only)', (tester) async {
      await open(tester);
      await fillForm(tester);

      await tester.tap(withoutConsent);
      await settle(tester, until: () => poppedSomething);

      final row = (await patientRows(tester)).single;
      expect(row['consent_given'], 0);
      expect(row['consent_at'], isNull);
      expect(row['consent_version'], isNull);
      expect(row['consent_recorded_by'], isNull);
      expect(popped!.consentStatus, ConsentStatus.notRecorded);
    });

    testWidgets('a ticked box does NOT leak consent into "Save without consent"', (tester) async {
      await open(tester);
      await fillForm(tester);
      await tester.tap(checkbox);
      await tester.pump();

      await tester.tap(withoutConsent);
      await settle(tester, until: () => poppedSomething);

      final row = (await patientRows(tester)).single;
      expect(row['consent_given'], 0, reason: 'the doctor chose to save without consent');
      expect(row['consent_recorded_by'], isNull);
    });

    testWidgets('nobody signed in: "with consent" is refused with a plain message and NOTHING is saved', (tester) async {
      uid = null;
      await open(tester);
      await fillForm(tester);
      await tester.tap(checkbox);
      await tester.pump();

      await tester.tap(withConsent);
      await settle(tester, rounds: 6);

      expect(find.text(kNoSignedInUserMessage), findsOneWidget);
      expect(find.textContaining('NoSignedIn'), findsNothing);
      expect(await patientRows(tester), isEmpty, reason: 'no patient, no empty or fake consent');
      expect(poppedSomething, isFalse, reason: 'the doctor stays on the form');
      expect(enabled(tester, withConsent), isTrue, reason: 'and can try again');

      // ... or choose to save without consent
      await tester.tap(withoutConsent);
      await settle(tester, until: () => poppedSomething);
      expect((await patientRows(tester)).single['consent_given'], 0);
    });

    testWidgets('an empty form saves nothing on either path (validation first)', (tester) async {
      await open(tester);
      await tester.tap(checkbox);
      await tester.pump();

      await tester.tap(withConsent);
      await tester.pump();
      await tester.tap(withoutConsent);
      await tester.pump();

      expect(find.text('Enter patient name'), findsOneWidget);
      expect(await patientRows(tester), isEmpty);
    });

    testWidgets('a database failure while saving shows a plain message, stores nothing, re-enables the buttons',
        (tester) async {
      await tester.runAsync(() async {
        final db = await DatabaseHelper.instance.database;
        await db.execute("CREATE TRIGGER fail_patient BEFORE INSERT ON patients BEGIN SELECT RAISE(ABORT, 'simulated failure'); END");
      });
      await open(tester);
      await fillForm(tester);
      await tester.tap(checkbox);
      await tester.pump();

      await tester.tap(withConsent);
      await settle(tester, until: () => find.textContaining('Could not save the patient').evaluate().isNotEmpty);

      expect(find.text('Could not save the patient. Nothing was stored. Please try again.'), findsOneWidget);
      expect(find.textContaining('simulated'), findsNothing);
      expect(await patientRows(tester), isEmpty);
      expect(enabled(tester, withConsent), isTrue);
      expect(enabled(tester, withoutConsent), isTrue);
    });
  });

  group('editing a patient', () {
    testWidgets('shows no consent step, and an edit keeps the stored consent exactly', (tester) async {
      final id = (await tester.runAsync(() async {
        final svc = consentService();
        final pid = await DatabaseHelper.instance.insertPatient(
          Patient(name: 'Old Name', age: 50, gender: 'Female', phone: '9000000000', createdAt: '2026-10-18T10:00:00'),
        );
        await svc.record(pid);
        return pid;
      }))!;
      final existing = (await tester.runAsync(() => DatabaseHelper.instance.getPatient(id)))!;
      expect(existing.consentGiven, isTrue);

      await open(tester, existing: existing);
      expect(find.byKey(const Key('consent-text')), findsNothing);
      expect(checkbox, findsNothing);
      expect(withConsent, findsNothing);
      expect(find.byKey(const Key('update-patient')), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextFormField, 'Name'), 'New Name');
      await tester.pump();
      await tester.tap(find.byKey(const Key('update-patient')));
      await settle(tester, until: () => poppedSomething);

      final row = (await patientRows(tester)).single;
      expect(row['name'], 'New Name');
      expect(row['consent_given'], 1, reason: 'an edit must not touch consent');
      expect(row['consent_recorded_by'], 'firebase-uid-123');
      expect(popped!.consentStatus, ConsentStatus.given);
      expect(popped!.name, 'New Name');
    });
  });
}
