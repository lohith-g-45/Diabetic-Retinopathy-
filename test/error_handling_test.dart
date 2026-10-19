import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/screens/database_problem_screen.dart';
import 'package:dr_screening_app/utils/app_log.dart';
import 'package:dr_screening_app/utils/error_handling.dart';

class _Boom extends StatelessWidget {
  const _Boom();

  @override
  Widget build(BuildContext context) =>
      throw StateError('secret failure while reading /data/user/0/com.example/retina_images/visit_1.jpg for Asha Rao');
}

void main() {
  late List<String> logged;
  late void Function(FlutterErrorDetails)? previousHandler;
  late ErrorWidgetBuilder previousBuilder;

  setUp(() {
    logged = [];
    AppLog.sink = logged.add;
    AppLog.debugModeOverride = true;
    previousHandler = FlutterError.onError;
    previousBuilder = ErrorWidget.builder;
  });

  tearDown(() {
    FlutterError.onError = previousHandler;
    ErrorWidget.builder = previousBuilder;
    AppLog.debugModeOverride = null;
    AppLog.sink = (line) {};
  });

  group('a widget that fails to build', () {
    testWidgets('shows a plain screen: no exception text, no path, no name', (tester) async {
      installErrorHandlers();

      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: _Boom())));

      expect(find.byKey(const Key('friendly-error')), findsOneWidget);
      expect(find.text(kFriendlyErrorTitle), findsOneWidget);
      expect(find.text(kFriendlyErrorBody), findsOneWidget);
      final shown = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? '').join(' | ');
      for (final secret in ['secret', 'StateError', '/data', 'retina_images', '.jpg', 'Asha', 'Rao', 'visit_1', '#0']) {
        expect(shown, isNot(contains(secret)), reason: 'the screen must not show "$secret"');
      }
    });

    testWidgets('and the technical detail goes to the log helper only (debug builds), as one line plus the stack', (tester) async {
      installErrorHandlers();
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: _Boom())));
      final out = logged.join('\n');
      expect(out, contains('widget build error'));
      expect(out, contains('secret failure'));
    });

    testWidgets('in a release build the helper prints nothing at all', (tester) async {
      installErrorHandlers();
      AppLog.debugModeOverride = false;
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: _Boom())));
      expect(logged, isEmpty);
      expect(find.byKey(const Key('friendly-error')), findsOneWidget, reason: 'the screen is still friendly');
    });

    testWidgets('the plain screen needs no theme or app around it', (tester) async {
      await tester.pumpWidget(const FriendlyErrorView());
      expect(find.text(kFriendlyErrorTitle), findsOneWidget);
    });
  });

  group('FlutterError.onError', () {
    test('logs a framework error and does not rethrow', () {
      installErrorHandlers();
      FlutterError.onError!(FlutterErrorDetails(exception: StateError('layout exploded'), stack: StackTrace.current));
      expect(logged.join('\n'), contains('flutter framework error'));
      expect(logged.join('\n'), contains('layout exploded'));
    });
  });

  group('uncaught asynchronous errors (runZonedGuarded)', () {
    test('are logged, not thrown', () async {
      final done = Completer<void>();
      runGuarded(() async {
        unawaited(Future<void>.delayed(Duration.zero).then((_) => throw StateError('nobody awaited me')));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        done.complete();
      });
      await done.future;
      expect(logged.join('\n'), contains('uncaught error'));
      expect(logged.join('\n'), contains('nobody awaited me'));
    });

    test('reportZoneError itself never throws', () {
      expect(() => reportZoneError(StateError('x'), StackTrace.current), returnsNormally);
    });
  });

  group('the start-up problem screen can carry a different title', () {
    testWidgets('start-up failure text is fixed and plain', (tester) async {
      await tester.pumpWidget(DatabaseProblemApp(title: kStartupErrorTitle, message: kStartupErrorBody, onRetry: () async {}));
      expect(find.text(kStartupErrorTitle), findsOneWidget);
      expect(find.text(kStartupErrorBody), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });
  });
}
