import 'dart:io';

import 'package:flutter/foundation.dart';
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
import 'package:dr_screening_app/services/consent_gate.dart';
import 'package:dr_screening_app/services/consent_service.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';
import 'package:dr_screening_app/widgets/online_grading_card.dart';

const _probs = {'No DR': 0.05, 'Mild': 0.10, 'Moderate': 0.60, 'Severe': 0.15, 'Proliferative': 0.10};

Diagnosis _offlineOnly() =>
    Diagnosis(imageId: 1, prediction: 'No DR', confidence: 0.97, modelVersion: 'mobilenetv2-aptos-v1');

Diagnosis _withStoredGrade() => Diagnosis(
      imageId: 1,
      prediction: 'No DR',
      confidence: 0.97,
      modelVersion: 'mobilenetv2-aptos-v1',
      detailedGrade: 'Moderate',
      classProbabilities: {..._probs},
      onlineModelVersion: 'v1-qwk0.80',
    );

OnlineCardData _resolve({
  bool enabled = true,
  bool configured = true,
  required ConsentStatus consent,
  OnlineGradingState state = const OnlineGradingState.idle(),
  Diagnosis? diagnosis,
}) =>
    resolveOnlineCard(
      enabled: enabled,
      configured: configured,
      consent: consent,
      state: state,
      diagnosis: diagnosis ?? _offlineOnly(),
      now: DateTime(2026, 10, 18),
    );

void main() {
  group('resolveOnlineCard with consent', () {
    test('switch ON, key present, consent not recorded -> "consent needed" (not "not graded", no Grade button)', () {
      final d = _resolve(consent: ConsentStatus.notRecorded);
      expect(d, isA<OnlineCardConsentNeeded>());
      expect((d as OnlineCardConsentNeeded).withdrawn, isFalse);
    });

    test('withdrawn -> "consent needed", flagged as withdrawn', () {
      final d = _resolve(consent: ConsentStatus.withdrawn);
      expect(d, isA<OnlineCardConsentNeeded>());
      expect((d as OnlineCardConsentNeeded).withdrawn, isTrue);
    });

    test('given -> the normal card', () {
      expect(_resolve(consent: ConsentStatus.given), isA<OnlineCardNotGraded>());
    });

    test('switch OFF stays "off" and no key stays "not available", whatever the consent', () {
      expect(_resolve(consent: ConsentStatus.notRecorded, enabled: false), isA<OnlineCardOff>());
      expect(_resolve(consent: ConsentStatus.withdrawn, configured: false), isA<OnlineCardNotConfigured>());
    });

    test('an online result that is ALREADY stored stays visible after consent is withdrawn (existing data is kept)', () {
      final d = _resolve(consent: ConsentStatus.withdrawn, diagnosis: _withStoredGrade());
      expect(d, isA<OnlineCardDone>());
      expect((d as OnlineCardDone).topClass, 'Moderate');
    });

    test('a failure caused by consent is shown as a failure with Retry when the screen believes consent is given', () {
      final d = _resolve(
        consent: ConsentStatus.given,
        state: const OnlineGradingState.failed(OnlineFailure.consentRequired),
      );
      expect(d, isA<OnlineCardFailed>());
      expect((d as OnlineCardFailed).message, 'Patient consent is needed for online grading.');
      expect(d.canRetry, isTrue, reason: 'consent may have been recorded since');
    });

    test('consent-check failure has its own plain message', () {
      expect(
        onlineFailureMessage(const OnlineGradingState.failed(OnlineFailure.consentCheckFailed)),
        'Could not check patient consent, so nothing was sent. Please try again.',
      );
    });
  });

  group('the card view', () {
    Future<void> show(WidgetTester tester, OnlineCardData data, {VoidCallback? onRecordConsent}) {
      return tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: OnlineGradingCardView(data: data, onRecordConsent: onRecordConsent)),
        ),
      ));
    }

    testWidgets('shows the plain message and a "Record consent" button that calls back', (tester) async {
      var taps = 0;
      await show(tester, const OnlineCardConsentNeeded(withdrawn: false), onRecordConsent: () => taps++);

      expect(find.byKey(const Key('online-card-consent-needed')), findsOneWidget);
      expect(find.text('Patient consent is needed for online grading'), findsOneWidget);
      expect(find.text('Nothing has been sent. The on-device result above is not affected.'), findsOneWidget);
      expect(find.text('Grade online'), findsNothing);
      await tester.tap(find.byKey(const Key('online-card-record-consent')));
      expect(taps, 1);
    });

    testWidgets('the withdrawn variant uses the same message and button', (tester) async {
      await show(tester, const OnlineCardConsentNeeded(withdrawn: true), onRecordConsent: () {});
      expect(find.text('Patient consent is needed for online grading'), findsOneWidget);
      expect(find.byKey(const Key('online-card-record-consent')), findsOneWidget);
    });
  });

  group('on the real visit screen', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    late Directory tmp;
    late _FakeSource source;
    String? uid;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('dr_card_consent_test');
      DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
      source = _FakeSource();
      uid = 'firebase-uid-123';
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

    ConsentService service() => ConsentService(currentUid: () => uid, clock: () => DateTime(2026, 10, 18, 12));

    /// patient (consent as given), visit, image, offline result (optionally with a stored online grade).
    Future<({Visit visit, int patientId, int imageId})> seed({
      bool consented = false,
      bool withdrawn = false,
      bool storedGrade = false,
    }) async {
      final db = DatabaseHelper.instance;
      final patientId = await db.insertPatient(
        Patient(name: 'Asha Rao', age: 54, gender: 'Female', phone: '9000000001', createdAt: '2026-09-01T10:00:00'),
      );
      if (consented || withdrawn) await service().record(patientId);
      if (withdrawn) await service().withdraw(patientId);
      final visitId = await db.insertVisit(Visit(patientId: patientId, visitDate: '2026-10-18', eyeSide: 'L'));
      final imageId = await db.insertImage(
        ImageRecord(visitId: visitId, localFilePath: p.join(tmp.path, 'missing.jpg'), source: 'uploaded', timestamp: '2026-10-18T10:01:00'),
      );
      await db.insertDiagnosis(
        Diagnosis(
          imageId: imageId,
          prediction: 'No DR',
          confidence: 0.97,
          modelVersion: 'mobilenetv2-aptos-v1',
          detailedGrade: storedGrade ? 'Moderate' : null,
          classProbabilities: storedGrade ? {..._probs} : null,
          onlineModelVersion: storedGrade ? 'v1-qwk0.80' : null,
        ),
      );
      return (visit: (await db.getVisitsForPatient(patientId)).single, patientId: patientId, imageId: imageId);
    }

    Future<void> settle(WidgetTester tester, {bool Function()? until, int rounds = 30}) async {
      for (var i = 0; i < rounds; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
        if (until != null && until()) return;
      }
    }

    Future<void> open(WidgetTester tester, Visit visit) async {
      tester.view.physicalSize = const Size(800, 3200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(home: VisitDetailScreen(visit: visit, onlineGradingSource: source, consentService: service())),
      );
      await settle(tester, until: () => find.byType(CircularProgressIndicator).evaluate().isEmpty, rounds: 20);
      await settle(tester, rounds: 4); // the card reads its own switch
    }

    final consentNeeded = find.byKey(const Key('online-card-consent-needed'));

    testWidgets('switch ON + no consent: nothing is uploaded and the card says why, with a button', (tester) async {
      final s = (await tester.runAsync(() => seed()))!;
      await open(tester, s.visit);

      expect(consentNeeded, findsOneWidget);
      expect(find.text('Patient consent is needed for online grading'), findsOneWidget);
      expect(find.byKey(const Key('online-card-record-consent')), findsOneWidget);
      expect(find.byKey(const Key('online-card-grade')), findsNothing, reason: 'no "Grade online" button without consent');
      expect(source.calls, isEmpty, reason: 'nothing was started');
      // the on-device result is untouched and visible
      expect(find.text('No DR'), findsWidgets);
      expect(find.text('Confidence: 97.0%'), findsOneWidget);
    });

    testWidgets('the button opens the consent step; after recording, the card offers "Grade online" (still nothing sent)',
        (tester) async {
      final s = (await tester.runAsync(() => seed()))!;
      await open(tester, s.visit);

      await tester.tap(find.byKey(const Key('online-card-record-consent')));
      await tester.pumpAndSettle();
      expect(find.text('Patient consent'), findsOneWidget);
      await tester.tap(find.byKey(const Key('consent-checkbox')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('consent-record')));
      await settle(tester, until: () => find.text('Patient consent').evaluate().isEmpty);
      await settle(tester, until: () => find.byKey(const Key('online-card-not-graded')).evaluate().isNotEmpty);

      expect(consentNeeded, findsNothing);
      expect(find.byKey(const Key('online-card-not-graded')), findsOneWidget);
      expect(find.byKey(const Key('online-card-grade')), findsOneWidget);
      expect(source.calls, isEmpty, reason: 'recording consent does not itself upload anything');
      final p = (await tester.runAsync(() => DatabaseHelper.instance.getPatient(s.patientId)))!;
      expect(p.consentStatus, ConsentStatus.given);
    });

    testWidgets('withdrawn consent: same plain message and button', (tester) async {
      final s = (await tester.runAsync(() => seed(withdrawn: true)))!;
      await open(tester, s.visit);

      expect(consentNeeded, findsOneWidget);
      expect(find.text('Patient consent is needed for online grading'), findsOneWidget);
      expect(find.byKey(const Key('online-card-record-consent')), findsOneWidget);
    });

    testWidgets('consent given: the normal card (Grade online), no consent message', (tester) async {
      final s = (await tester.runAsync(() => seed(consented: true)))!;
      await open(tester, s.visit);

      expect(consentNeeded, findsNothing);
      expect(find.byKey(const Key('online-card-not-graded')), findsOneWidget);
    });

    testWidgets('online switch OFF and no consent: the card just says "Off" (unchanged)', (tester) async {
      source.enabled = false;
      final s = (await tester.runAsync(() => seed()))!;
      await open(tester, s.visit);

      expect(find.byKey(const Key('online-card-off')), findsOneWidget);
      expect(consentNeeded, findsNothing);
    });

    testWidgets('an online result stored earlier stays visible after consent is withdrawn', (tester) async {
      final s = (await tester.runAsync(() => seed(withdrawn: true, storedGrade: true)))!;
      await open(tester, s.visit);

      expect(find.byKey(const Key('online-card-done')), findsOneWidget);
      expect(consentNeeded, findsNothing);
      expect(tester.widget<Text>(find.byKey(const Key('online-card-top-class'))).data, 'Moderate');
    });

    testWidgets('"Analyse again" is offered (and works) for a patient without consent', (tester) async {
      final db = DatabaseHelper.instance;
      final s = (await tester.runAsync(() async {
        final seeded = await seed();
        await (await db.database).delete('diagnoses'); // a visit whose analysis failed earlier
        return seeded;
      }))!;
      await open(tester, s.visit);

      expect(find.byKey(const Key('analyse-again')), findsOneWidget);
      expect(consentNeeded, findsNothing, reason: 'no result yet, so no online card at all');
    });
  });
}

class _FakeSource implements OnlineGradingStatusSource {
  bool enabled = true;
  final calls = <(int, String)>[];
  final _notifiers = <int, ValueNotifier<OnlineGradingState>>{};

  ValueNotifier<OnlineGradingState> _n(int id) =>
      _notifiers.putIfAbsent(id, () => ValueNotifier(const OnlineGradingState.idle()));

  @override
  bool get isConfigured => true;

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  ValueListenable<OnlineGradingState> stateFor(int imageId) => _n(imageId);

  @override
  OnlineGradingState currentState(int imageId) => _n(imageId).value;

  @override
  Future<void> gradeNow(int imageId, String imagePath) async {
    calls.add((imageId, imagePath));
  }
}
