import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/services/online_grading_client.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';
import 'package:dr_screening_app/widgets/online_grading_card.dart';

const _probs = {
  'No DR': 0.05,
  'Mild': 0.10,
  'Moderate': 0.60,
  'Severe': 0.15,
  'Proliferative': 0.10,
};

Diagnosis offline({String label = 'Referable DR'}) =>
    Diagnosis(imageId: 1, prediction: label, confidence: 0.9, modelVersion: 'mobilenetv2-aptos-v1');

Diagnosis withOnline(String offlineLabel, String grade) => Diagnosis(
      imageId: 1,
      prediction: offlineLabel,
      confidence: 0.9,
      modelVersion: 'mobilenetv2-aptos-v1',
      detailedGrade: grade,
      classProbabilities: {..._probs},
      onlineModelVersion: 'v1-qwk0.80',
    );

final t0 = DateTime(2026, 10, 18, 12, 0, 0);

OnlineCardData resolve({
  bool enabled = true,
  bool configured = true,
  OnlineGradingState state = const OnlineGradingState.idle(),
  Diagnosis? diagnosis,
  DateTime? now,
}) =>
    resolveOnlineCard(
      enabled: enabled,
      configured: configured,
      state: state,
      diagnosis: diagnosis ?? offline(),
      now: now ?? t0,
    );

const _success = OnlineGradeSuccess(probabilities: _probs, topClass: 'Moderate', modelVersion: 'v1-qwk0.80');

void main() {
  group('resolveOnlineCard - which state is shown', () {
    test('off, with nothing stored', () {
      expect(resolve(enabled: false), isA<OnlineCardOff>());
    });

    test('off even if an earlier attempt failed (the user switched it off)', () {
      final failed = OnlineGradingState.failed(OnlineFailure.timeout, startedAt: t0);
      expect(resolve(enabled: false, state: failed), isA<OnlineCardOff>());
    });

    test('a stored online grade is still shown after the switch is turned off', () {
      final d = resolve(enabled: false, diagnosis: withOnline('Referable DR', 'Moderate'));
      expect(d, isA<OnlineCardDone>());
      expect((d as OnlineCardDone).topClass, 'Moderate');
    });

    test('on but no key in this build', () {
      expect(resolve(configured: false), isA<OnlineCardNotConfigured>());
    });

    test('on, nothing stored, nothing running, nothing failed -> "not graded yet"', () {
      expect(resolve(), isA<OnlineCardNotGraded>());
    });

    test('waiting while running; the wake-up note appears only from 10 s', () {
      final started = OnlineGradingState.uploading(t0);
      for (final seconds in [0, 5, 9]) {
        final d = resolve(state: started, now: t0.add(Duration(seconds: seconds))) as OnlineCardWaiting;
        expect(d.showWakeNotice, isFalse, reason: '$seconds s');
      }
      for (final seconds in [10, 11, 60]) {
        final d = resolve(state: started, now: t0.add(Duration(seconds: seconds))) as OnlineCardWaiting;
        expect(d.showWakeNotice, isTrue, reason: '$seconds s');
      }
      // preparing counts as waiting too
      expect(resolve(state: OnlineGradingState.preparing(t0)), isA<OnlineCardWaiting>());
    });

    test('running beats a stored result (a re-grade in progress shows as waiting)', () {
      final d = resolve(state: OnlineGradingState.uploading(t0), diagnosis: withOnline('Referable DR', 'Mild'));
      expect(d, isA<OnlineCardWaiting>());
    });

    test('a result that just arrived is shown even before the diagnosis is re-read', () {
      final d = resolve(state: OnlineGradingState.done(_success, startedAt: t0));
      expect(d, isA<OnlineCardDone>());
      expect((d as OnlineCardDone).probabilities['Moderate'], 0.6);
      expect(d.modelVersion, 'v1-qwk0.80');
    });

    test('failed carries a plain message; Retry is offered only where it can help', () {
      for (final f in OnlineFailure.values) {
        final d = resolve(state: OnlineGradingState.failed(f, startedAt: t0));
        expect(d, isA<OnlineCardFailed>(), reason: '$f');
        final failed = d as OnlineCardFailed;
        expect(failed.message, isNotEmpty);
        final noRetry = {OnlineFailure.notConfigured, OnlineFailure.photoTooLarge, OnlineFailure.unreadablePhoto};
        expect(failed.canRetry, !noRetry.contains(f), reason: '$f');
      }
    });
  });

  group('failure messages', () {
    String msg(OnlineFailure f, {int? code, bool offline = false}) => onlineFailureMessage(
          OnlineGradingState.failed(f, startedAt: t0, statusCode: code, deviceLooksOffline: offline),
        );

    test('plain words, no jargon or raw errors', () {
      expect(msg(OnlineFailure.photoTooLarge), 'This photo is too large for online grading.');
      expect(msg(OnlineFailure.unauthorized), contains('did not accept'));
      expect(msg(OnlineFailure.badImage), contains('could not read this photo'));
      expect(msg(OnlineFailure.serverError, code: 503), 'The server had a problem (code 503). Try again in a moment.');
      expect(msg(OnlineFailure.serverError), 'The server had a problem. Try again in a moment.');
      expect(msg(OnlineFailure.timeout), 'The server did not answer in time.');
      expect(msg(OnlineFailure.noNetwork), 'Could not reach the server.');
    });

    test('the offline hint only adds a sentence', () {
      expect(msg(OnlineFailure.noNetwork, offline: true), 'Could not reach the server. The phone also looks offline.');
      expect(msg(OnlineFailure.timeout, offline: true), contains('also looks offline'));
    });
  });

  group('results differ', () {
    bool differs(String offlineLabel, String grade) =>
        (resolve(diagnosis: withOnline(offlineLabel, grade)) as OnlineCardDone).differsFromOffline;

    test('one says no DR and the other says any grade -> differ', () {
      for (final grade in ['Mild', 'Moderate', 'Severe', 'Proliferative']) {
        expect(differs('No DR', grade), isTrue, reason: 'offline No DR vs $grade');
      }
      expect(differs('Referable DR', 'No DR'), isTrue);
    });

    test('both say no DR, or both say there is DR -> they do not differ', () {
      expect(differs('No DR', 'No DR'), isFalse);
      for (final grade in ['Mild', 'Moderate', 'Severe', 'Proliferative']) {
        expect(differs('Referable DR', grade), isFalse, reason: 'offline Referable vs $grade');
      }
    });
  });

  group('OnlineGradingCardView', () {
    Future<void> show(WidgetTester tester, OnlineCardData data, {VoidCallback? onRetry}) {
      return tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: OnlineGradingCardView(data: data, onRetry: onRetry))),
      ));
    }

    testWidgets('always carries the title', (tester) async {
      await show(tester, const OnlineCardOff());
      expect(find.text('Detailed grading (online)'), findsOneWidget);
      expect(find.byKey(const Key('online-card-off')), findsOneWidget);
    });

    testWidgets('done: top class, all five bars, reliability note, no "differ" box when they agree', (tester) async {
      await show(
        tester,
        const OnlineCardDone(
          topClass: 'Moderate',
          probabilities: _probs,
          modelVersion: 'v1-qwk0.80',
          offlineLabel: 'Referable DR',
          differsFromOffline: false,
        ),
      );
      expect(find.byKey(const Key('online-card-top-class')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('online-card-top-class'))).data, 'Moderate');
      for (final name in onlineClassNames) {
        expect(find.byKey(Key('online-bar-$name')), findsOneWidget, reason: name);
      }
      expect(tester.widget<LinearProgressIndicator>(find.byKey(const Key('online-bar-Moderate'))).value, 0.6);
      expect(find.text('60.0%'), findsOneWidget);
      expect(find.text('Severe and Proliferative are the least reliable classes.'), findsOneWidget);
      expect(find.text('Online model: v1-qwk0.80'), findsOneWidget);
      expect(find.byKey(const Key('online-card-differ')), findsNothing);
    });

    testWidgets('done and differing: both results are named, no combined verdict', (tester) async {
      await show(
        tester,
        const OnlineCardDone(
          topClass: 'Mild',
          probabilities: _probs,
          modelVersion: 'v1-qwk0.80',
          offlineLabel: 'No DR',
          differsFromOffline: true,
        ),
      );
      expect(find.byKey(const Key('online-card-differ')), findsOneWidget);
      expect(
        find.textContaining('Results differ: on-device says "No DR", online says "Mild".'),
        findsOneWidget,
      );
      expect(find.textContaining('Both are shown'), findsOneWidget);
    });

    testWidgets('waiting: spinner; wake-up note only after 10 s', (tester) async {
      await show(tester, const OnlineCardWaiting(Duration(seconds: 3)));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const Key('online-card-wake-notice')), findsNothing);

      await show(tester, const OnlineCardWaiting(Duration(seconds: 12)));
      expect(find.text('Waking up the server, this can take about a minute'), findsOneWidget);
    });

    testWidgets('failed: message, and Retry calls back', (tester) async {
      var taps = 0;
      await show(tester, const OnlineCardFailed(message: 'Could not reach the server.', canRetry: true), onRetry: () => taps++);
      expect(find.text('Could not reach the server.'), findsOneWidget);
      await tester.tap(find.byKey(const Key('online-card-retry')));
      expect(taps, 1);
    });

    testWidgets('failed without a useful retry shows no button', (tester) async {
      await show(tester, const OnlineCardFailed(message: 'This photo is too large for online grading.', canRetry: false));
      expect(find.byKey(const Key('online-card-retry')), findsNothing);
    });

    testWidgets('not graded yet offers "Grade online"', (tester) async {
      var taps = 0;
      await show(tester, const OnlineCardNotGraded(), onRetry: () => taps++);
      await tester.tap(find.byKey(const Key('online-card-grade')));
      expect(taps, 1);
    });
  });

  group('OnlineGradingCard (live, with a controllable fake service)', () {
    late _FakeSource source;
    late DateTime clock;

    setUp(() {
      source = _FakeSource();
      clock = t0;
    });

    Future<void> pumpCard(WidgetTester tester, {Diagnosis? diagnosis, Future<Diagnosis?> Function(int)? reload}) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: OnlineGradingCard(
              imageId: 1,
              imagePath: '/photos/p.jpg',
              diagnosis: diagnosis ?? offline(),
              service: source,
              now: () => clock,
              loadDiagnosis: reload ?? (id) async => withOnline('Referable DR', 'Moderate'),
            ),
          ),
        ),
      ));
      await tester.pump(); // let isEnabled() resolve
    }

    testWidgets('switch off -> "off" card', (tester) async {
      source.enabled = false;
      await pumpCard(tester);
      expect(find.byKey(const Key('online-card-off')), findsOneWidget);
    });

    testWidgets('no key -> "not available in this build"', (tester) async {
      source.configured = false;
      await pumpCard(tester);
      expect(find.byKey(const Key('online-card-not-configured')), findsOneWidget);
    });

    testWidgets('on, idle -> Grade online -> waiting -> note after 10 s -> done with bars', (tester) async {
      await pumpCard(tester);
      expect(find.byKey(const Key('online-card-not-graded')), findsOneWidget);

      source.onGrade = () => source.set(1, OnlineGradingState.uploading(clock));
      await tester.tap(find.byKey(const Key('online-card-grade')));
      await tester.pump();
      expect(source.calls, [(1, '/photos/p.jpg')]);
      expect(find.byKey(const Key('online-card-waiting')), findsOneWidget);
      expect(find.byKey(const Key('online-card-wake-notice')), findsNothing);

      // 9 s: still no note
      clock = t0.add(const Duration(seconds: 9));
      await tester.pump(const Duration(seconds: 9));
      expect(find.byKey(const Key('online-card-wake-notice')), findsNothing);

      // 11 s: the note appears, driven by the card's own 1 s tick
      clock = t0.add(const Duration(seconds: 11));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Waking up the server, this can take about a minute'), findsOneWidget);

      // the result arrives
      source.set(1, OnlineGradingState.done(_success, startedAt: t0));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('online-card-done')), findsOneWidget);
      expect(find.byKey(const Key('online-card-wake-notice')), findsNothing);
      for (final name in onlineClassNames) {
        expect(find.byKey(Key('online-bar-$name')), findsOneWidget);
      }
      expect(tester.widget<Text>(find.byKey(const Key('online-card-top-class'))).data, 'Moderate');
    });

    testWidgets('failed -> reason in words -> Retry makes exactly one more attempt', (tester) async {
      await pumpCard(tester);
      source.set(1, OnlineGradingState.failed(OnlineFailure.noNetwork, startedAt: t0, deviceLooksOffline: true));
      await tester.pump();
      expect(find.text('Could not reach the server. The phone also looks offline.'), findsOneWidget);

      await tester.tap(find.byKey(const Key('online-card-retry')));
      await tester.pump();
      expect(source.calls, hasLength(1));
    });

    testWidgets('a result already stored shows straight away, and stays when the switch is off', (tester) async {
      source.enabled = false;
      await pumpCard(tester, diagnosis: withOnline('No DR', 'Mild'));
      expect(find.byKey(const Key('online-card-done')), findsOneWidget);
      expect(find.byKey(const Key('online-card-differ')), findsOneWidget);
    });

    testWidgets('the card keeps working after the screen state changes while closed', (tester) async {
      await pumpCard(tester);
      // remove the card, change state, put it back: no listeners left behind, no errors
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      source.set(1, OnlineGradingState.uploading(clock));
      await pumpCard(tester);
      expect(find.byKey(const Key('online-card-waiting')), findsOneWidget);
    });
  });
}

class _FakeSource implements OnlineGradingStatusSource {
  bool enabled = true;
  bool configured = true;
  VoidCallback? onGrade;
  final calls = <(int, String)>[];
  final _notifiers = <int, ValueNotifier<OnlineGradingState>>{};

  ValueNotifier<OnlineGradingState> _n(int id) =>
      _notifiers.putIfAbsent(id, () => ValueNotifier(const OnlineGradingState.idle()));

  void set(int id, OnlineGradingState state) => _n(id).value = state;

  @override
  bool get isConfigured => configured;

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  ValueListenable<OnlineGradingState> stateFor(int imageId) => _n(imageId);

  @override
  OnlineGradingState currentState(int imageId) => _n(imageId).value;

  @override
  Future<void> gradeNow(int imageId, String imagePath) async {
    calls.add((imageId, imagePath));
    onGrade?.call();
  }
}
