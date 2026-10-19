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
import 'package:dr_screening_app/services/online_grading_client.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';

const _screenshotProbs = {'No DR': 0.394, 'Mild': 0.098, 'Moderate': 0.306, 'Severe': 0.124, 'Proliferative': 0.078};
const _agreeingProbs = {'No DR': 0.9, 'Mild': 0.05, 'Moderate': 0.03, 'Severe': 0.01, 'Proliferative': 0.01};

OnlineGradeSuccess _success(Map<String, double> probs, String top) =>
    OnlineGradeSuccess(probabilities: probs, topClass: top, modelVersion: 'v1-qwk0.80');

/// The real visit screen over a real temporary database, with the online card
/// driven by a fake status source.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late _FakeSource source;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_uncertainty_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    source = _FakeSource();
  });

  tearDown(() async {
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<({Visit visit, int imageId})> seed(Diagnosis Function(int imageId) diagnosis) async {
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
    await db.insertDiagnosis(diagnosis(imageId));
    return (visit: (await db.getVisitsForPatient(patientId)).single, imageId: imageId);
  }

  /// Real-time waits for the database, then frames; the post-frame callback
  /// that reports the online result needs one more frame to take effect.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
  }

  Future<void> open(WidgetTester tester, Visit visit) async {
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: VisitDetailScreen(visit: visit, onlineGradingSource: source)));
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
    }
    await settle(tester);
  }

  Diagnosis offlineNoDr(int id, {Map<String, double>? stored, String? grade}) => Diagnosis(
        imageId: id,
        prediction: 'No DR',
        confidence: 0.974,
        modelVersion: 'mobilenetv2-aptos-v1',
        detailedGrade: grade,
        classProbabilities: stored,
        onlineModelVersion: stored == null ? null : 'v1-qwk0.80',
      );

  final banner = find.byKey(const Key('uncertainty-banner'));
  final topClass = find.byKey(const Key('online-card-top-class'));
  String topClassText(WidgetTester tester) => tester.widget<Text>(topClass).data!;

  testWidgets('screenshot case, stored: banner shown above the offline card; online headline says "Most likely"',
      (tester) async {
    final s = await tester.runAsync(() => seed((id) => offlineNoDr(id, stored: _screenshotProbs, grade: 'No DR')));
    await open(tester, s!.visit);

    expect(banner, findsOneWidget);
    expect(find.text(UncertaintyBanner.headline), findsOneWidget);
    expect(find.text('The on-device and online results disagree.'), findsOneWidget);
    expect(find.text('The online result is not confident in any single grade.'), findsOneWidget);
    expect(find.text('The on-device result is close to the decision line.'), findsNothing);

    expect(topClassText(tester), 'Most likely: No DR');
    // bars and percentages unchanged
    expect(find.text('39.4%'), findsOneWidget);
    expect(find.text('30.6%'), findsOneWidget);

    // order on screen, top to bottom
    final bannerY = tester.getTopLeft(banner).dy;
    final offlineY = tester.getTopLeft(find.text('No DR').first).dy;
    final onlineTitleY = tester.getTopLeft(find.text('Detailed grading (online)')).dy;
    expect(bannerY, lessThan(offlineY));
    expect(offlineY, lessThan(onlineTitleY));
  });

  testWidgets('agreeing case, stored: no banner and the online headline stays the bare grade', (tester) async {
    final s = await tester.runAsync(
      () => seed((id) => Diagnosis(
            imageId: id,
            prediction: 'No DR',
            confidence: 0.98,
            modelVersion: 'mobilenetv2-aptos-v1',
            detailedGrade: 'No DR',
            classProbabilities: _agreeingProbs,
            onlineModelVersion: 'v1-qwk0.80',
          )),
    );
    await open(tester, s!.visit);

    expect(banner, findsNothing);
    expect(topClassText(tester), 'No DR');
  });

  testWidgets('offline only and confident: no banner',
      (tester) async {
    final s = await tester.runAsync(() => seed((id) => offlineNoDr(id)));
    await open(tester, s!.visit);
    expect(banner, findsNothing);
  });

  testWidgets('offline only and borderline: banner with only the borderline reason', (tester) async {
    final s = await tester.runAsync(
      () => seed((id) => Diagnosis(
            imageId: id,
            prediction: 'Referable DR',
            confidence: 0.55,
            modelVersion: 'mobilenetv2-aptos-v1',
          )),
    );
    await open(tester, s!.visit);
    expect(banner, findsOneWidget);
    // no online result: the headline names the on-device model, with no extra lines
    expect(find.text(UncertaintyBanner.headlineOnDeviceOnly), findsOneWidget);
    expect(
      find.text(
        'Uncertain result. The on-device model is not confident. '
        'Do not rely on this result alone; consider referral for clinical review.',
      ),
      findsOneWidget,
    );
    expect(find.text(UncertaintyBanner.headline), findsNothing);
    expect(find.text('The on-device result is close to the decision line.'), findsNothing);
    expect(find.text('The on-device and online results disagree.'), findsNothing);
  });

  testWidgets('borderline on-device result WITH an online result keeps the standard wording and reason lines',
      (tester) async {
    final s = await tester.runAsync(
      () => seed((id) => Diagnosis(
            imageId: id,
            prediction: 'No DR',
            confidence: 0.6,
            modelVersion: 'mobilenetv2-aptos-v1',
            detailedGrade: 'No DR',
            classProbabilities: _agreeingProbs,
            onlineModelVersion: 'v1-qwk0.80',
          )),
    );
    await open(tester, s!.visit);
    expect(banner, findsOneWidget);
    expect(find.text(UncertaintyBanner.headline), findsOneWidget);
    expect(find.text(UncertaintyBanner.headlineOnDeviceOnly), findsNothing);
    expect(find.text('The on-device result is close to the decision line.'), findsOneWidget);
  });

  testWidgets('LIVE: opens offline-only and confident, online resolves with the screenshot values, banner appears',
      (tester) async {
    final s = await tester.runAsync(() => seed((id) => offlineNoDr(id)));
    await open(tester, s!.visit);

    expect(find.byKey(const Key('online-card-not-graded')), findsOneWidget);
    expect(banner, findsNothing, reason: 'nothing uncertain yet');

    // the server answers while the screen is open
    source.set(s.imageId, OnlineGradingState.done(_success(_screenshotProbs, 'No DR')));
    await settle(tester);

    expect(find.byKey(const Key('online-card-done')), findsOneWidget);
    expect(banner, findsOneWidget, reason: 'banner must appear without reopening the screen');
    expect(find.text('The on-device and online results disagree.'), findsOneWidget);
    expect(topClassText(tester), 'Most likely: No DR');
  });

  testWidgets('LIVE: an agreeing live result never shows a banner', (tester) async {
    final s = await tester.runAsync(() => seed((id) => offlineNoDr(id)));
    await open(tester, s!.visit);

    source.set(s.imageId, OnlineGradingState.done(_success(_agreeingProbs, 'No DR')));
    await settle(tester);

    expect(find.byKey(const Key('online-card-done')), findsOneWidget);
    expect(banner, findsNothing);
  });

  testWidgets('LIVE: the banner goes away when the card goes back to failed / Retry', (tester) async {
    final s = await tester.runAsync(() => seed((id) => offlineNoDr(id)));
    await open(tester, s!.visit);

    source.set(s.imageId, OnlineGradingState.done(_success(_screenshotProbs, 'No DR')));
    await settle(tester);
    expect(banner, findsOneWidget);

    source.set(s.imageId, const OnlineGradingState.failed(OnlineFailure.noNetwork));
    await settle(tester);
    expect(find.byKey(const Key('online-card-failed')), findsOneWidget);
    expect(find.byKey(const Key('online-card-retry')), findsOneWidget);
    expect(banner, findsNothing, reason: 'no online result is shown, so no banner for the offline-only confident case');
  });

  testWidgets('no banner while the card shows failed / Retry, and while it is waiting', (tester) async {
    final s = await tester.runAsync(() => seed((id) => offlineNoDr(id)));
    source.set(s!.imageId, const OnlineGradingState.failed(OnlineFailure.timeout));
    await open(tester, s.visit);

    expect(find.byKey(const Key('online-card-failed')), findsOneWidget);
    expect(find.byKey(const Key('online-card-retry')), findsOneWidget);
    expect(banner, findsNothing);

    source.set(s.imageId, OnlineGradingState.uploading(DateTime(2026, 10, 18)));
    await settle(tester);
    expect(find.byKey(const Key('online-card-waiting')), findsOneWidget);
    expect(banner, findsNothing);
  });

  testWidgets('no setState during build: no framework errors across a live update', (tester) async {
    final errors = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = previous);

    final s = await tester.runAsync(() => seed((id) => offlineNoDr(id)));
    await open(tester, s!.visit);
    source.set(s.imageId, OnlineGradingState.done(_success(_screenshotProbs, 'No DR')));
    await settle(tester);
    source.set(s.imageId, const OnlineGradingState.failed(OnlineFailure.noNetwork));
    await settle(tester);

    expect(errors, isEmpty, reason: errors.map((e) => e.exceptionAsString()).join('\n'));
  });

  // The old "Results differ" box inside the online card was removed; the banner
  // is the only disagreement notice. These tests replace the ones that asserted the box.
  group('the banner is the only disagreement notice', () {
    testWidgets('offline No DR 88% vs online Moderate 60%: banner on top, no "Results differ" box, order banner > offline > online',
        (tester) async {
      final s = await tester.runAsync(
        () => seed((id) => Diagnosis(
              imageId: id,
              prediction: 'No DR',
              confidence: 0.88,
              modelVersion: 'mobilenetv2-aptos-v1',
              detailedGrade: 'Moderate',
              classProbabilities: const {'No DR': 0.05, 'Mild': 0.1, 'Moderate': 0.6, 'Severe': 0.15, 'Proliferative': 0.1},
              onlineModelVersion: 'v1-qwk0.80',
            )),
      );
      await open(tester, s!.visit);

      expect(banner, findsOneWidget);
      expect(find.text('The on-device and online results disagree.'), findsOneWidget);
      expect(find.textContaining('Results differ'), findsNothing);
      expect(topClassText(tester), 'Moderate');

      final bannerY = tester.getTopLeft(banner).dy;
      final offlineY = tester.getTopLeft(find.text('No DR').first).dy;
      final onlineY = tester.getTopLeft(find.text('Detailed grading (online)')).dy;
      expect(bannerY, lessThan(offlineY));
      expect(offlineY, lessThan(onlineY));
    });

    testWidgets('offline No DR vs online Mild: banner names the disagreement; both results stay on screen, no combined verdict',
        (tester) async {
      final s = await tester.runAsync(
        () => seed((id) => Diagnosis(
              imageId: id,
              prediction: 'No DR',
              confidence: 0.9,
              modelVersion: 'mobilenetv2-aptos-v1',
              detailedGrade: 'Mild',
              classProbabilities: const {'No DR': 0.1, 'Mild': 0.6, 'Moderate': 0.1, 'Severe': 0.1, 'Proliferative': 0.1},
              onlineModelVersion: 'v1-qwk0.80',
            )),
      );
      await open(tester, s!.visit);

      expect(banner, findsOneWidget);
      expect(find.text('The on-device and online results disagree.'), findsOneWidget);
      expect(find.text('No DR'), findsWidgets, reason: 'the offline result is still shown');
      expect(find.text('Confidence: 90.0%'), findsOneWidget);
      expect(topClassText(tester), 'Mild', reason: 'the online grade is still shown, unreplaced');
      expect(find.textContaining('Results differ'), findsNothing);
    });

    testWidgets('offline Referable 90% vs online Moderate 60% (they agree): no banner', (tester) async {
      final s = await tester.runAsync(
        () => seed((id) => Diagnosis(
              imageId: id,
              prediction: 'Referable DR',
              confidence: 0.9,
              modelVersion: 'mobilenetv2-aptos-v1',
              detailedGrade: 'Moderate',
              classProbabilities: const {'No DR': 0.05, 'Mild': 0.1, 'Moderate': 0.6, 'Severe': 0.15, 'Proliferative': 0.1},
              onlineModelVersion: 'v1-qwk0.80',
            )),
      );
      await open(tester, s!.visit);

      expect(find.byKey(const Key('online-card-done')), findsOneWidget);
      expect(banner, findsNothing);
      expect(find.textContaining('Results differ'), findsNothing);
    });

    testWidgets('a stored online result is shown, and the banner applies, even with the online switch off', (tester) async {
      source.enabled = false;
      final s = await tester.runAsync(
        () => seed((id) => Diagnosis(
              imageId: id,
              prediction: 'No DR',
              confidence: 0.9,
              modelVersion: 'mobilenetv2-aptos-v1',
              detailedGrade: 'Mild',
              classProbabilities: const {'No DR': 0.1, 'Mild': 0.6, 'Moderate': 0.1, 'Severe': 0.1, 'Proliferative': 0.1},
              onlineModelVersion: 'v1-qwk0.80',
            )),
      );
      await open(tester, s!.visit);

      expect(find.byKey(const Key('online-card-done')), findsOneWidget);
      expect(banner, findsOneWidget);
      expect(find.text('The on-device and online results disagree.'), findsOneWidget);
    });

    testWidgets('SCREENSHOT case: banner says "disagree" (online P(any DR) = 60.6%), no old box', (tester) async {
      final s = await tester.runAsync(() => seed((id) => offlineNoDr(id, stored: _screenshotProbs, grade: 'No DR')));
      await open(tester, s!.visit);

      expect(find.text('The on-device and online results disagree.'), findsOneWidget);
      expect(find.textContaining('Results differ'), findsNothing);
    });

    testWidgets('offline Referable 90% vs online top No DR 45%: banner explains it as low online confidence, no old box',
        (tester) async {
      final s = await tester.runAsync(
        () => seed((id) => Diagnosis(
              imageId: id,
              prediction: 'Referable DR',
              confidence: 0.9,
              modelVersion: 'mobilenetv2-aptos-v1',
              detailedGrade: 'No DR',
              classProbabilities: const {'No DR': 0.45, 'Mild': 0.3, 'Moderate': 0.15, 'Severe': 0.06, 'Proliferative': 0.04},
              onlineModelVersion: 'v1-qwk0.80',
            )),
      );
      await open(tester, s!.visit);

      expect(banner, findsOneWidget, reason: 'online top class is below 50%');
      expect(find.text('The on-device and online results disagree.'), findsNothing);
      expect(find.text('The online result is not confident in any single grade.'), findsOneWidget);
      expect(find.textContaining('Results differ'), findsNothing);
    });
  });
}

class _FakeSource implements OnlineGradingStatusSource {
  bool enabled = true;
  final _notifiers = <int, ValueNotifier<OnlineGradingState>>{};

  ValueNotifier<OnlineGradingState> _n(int id) =>
      _notifiers.putIfAbsent(id, () => ValueNotifier(const OnlineGradingState.idle()));

  void set(int id, OnlineGradingState state) => _n(id).value = state;

  @override
  bool get isConfigured => true;

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  ValueListenable<OnlineGradingState> stateFor(int imageId) => _n(imageId);

  @override
  OnlineGradingState currentState(int imageId) => _n(imageId).value;

  @override
  Future<void> gradeNow(int imageId, String imagePath) async {}
}
