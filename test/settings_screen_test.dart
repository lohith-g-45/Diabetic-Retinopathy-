import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/screens/settings_screen.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';

class _FakeSettings implements OnlineGradingSettings {
  _FakeSettings({this.enabled = false, this.noticeSeen = false, this.configured = true});
  bool enabled;
  bool noticeSeen;
  bool configured;
  final enabledWrites = <bool>[];

  @override
  bool get isConfigured => configured;
  @override
  Future<bool> isEnabled() async => enabled;
  @override
  Future<void> setEnabled(bool value) async {
    enabledWrites.add(value);
    enabled = value;
  }

  @override
  Future<bool> isNoticeAcknowledged() async => noticeSeen;
  @override
  Future<void> acknowledgeNotice() async => noticeSeen = true;
}

Future<void> _openSettings(WidgetTester tester, _FakeSettings s) async {
  await tester.pumpWidget(MaterialApp(home: SettingsScreen(settings: s)));
  await tester.pump(); // load the stored value
  await tester.pump();
}

bool switchValue(WidgetTester tester) =>
    tester.widget<SwitchListTile>(find.byKey(const Key('online-grading-switch'))).value;

void main() {
  testWidgets('default is OFF', (tester) async {
    final s = _FakeSettings();
    await _openSettings(tester, s);
    expect(find.text('Online detailed grading'), findsOneWidget);
    expect(switchValue(tester), isFalse);
    expect(s.enabledWrites, isEmpty);
  });

  testWidgets('a stored ON value is shown as ON (survives an app restart)', (tester) async {
    await _openSettings(tester, _FakeSettings(enabled: true, noticeSeen: true));
    expect(switchValue(tester), isTrue);
  });

  testWidgets('first time ON: the notice appears and Cancel leaves it OFF', (tester) async {
    final s = _FakeSettings();
    await _openSettings(tester, s);

    await tester.tap(find.byKey(const Key('online-grading-switch')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('online-notice')), findsOneWidget);
    expect(find.text('Photos will be sent to a server'), findsOneWidget);
    expect(find.textContaining('Photos are only sent for patients whose consent has been recorded.'), findsOneWidget);
    // nothing has been switched on yet
    expect(s.enabled, isFalse);

    await tester.tap(find.byKey(const Key('online-notice-cancel')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('online-notice')), findsNothing);
    expect(switchValue(tester), isFalse);
    expect(s.enabled, isFalse);
    expect(s.noticeSeen, isFalse, reason: 'cancelling must not count as having accepted the notice');
    expect(s.enabledWrites, isEmpty);
  });

  testWidgets('accepting the notice turns it ON and remembers the notice', (tester) async {
    final s = _FakeSettings();
    await _openSettings(tester, s);

    await tester.tap(find.byKey(const Key('online-grading-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('online-notice-accept')));
    await tester.pumpAndSettle();

    expect(switchValue(tester), isTrue);
    expect(s.enabled, isTrue);
    expect(s.noticeSeen, isTrue);
  });

  testWidgets('after that, switching off and on again shows no second notice', (tester) async {
    final s = _FakeSettings(noticeSeen: true);
    await _openSettings(tester, s);

    await tester.tap(find.byKey(const Key('online-grading-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('online-notice')), findsNothing);
    expect(switchValue(tester), isTrue);

    await tester.tap(find.byKey(const Key('online-grading-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('online-notice')), findsNothing, reason: 'turning OFF never shows the notice');
    expect(switchValue(tester), isFalse);
    expect(s.enabledWrites, [true, false]);

    await tester.tap(find.byKey(const Key('online-grading-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('online-notice')), findsNothing);
    expect(switchValue(tester), isTrue);
  });

  testWidgets('the screen says when this build HAS a server key', (tester) async {
    await _openSettings(tester, _FakeSettings());
    expect(find.text('Server key: set in this build'), findsOneWidget);
  });

  testWidgets('the screen says when this build has NO server key', (tester) async {
    await _openSettings(tester, _FakeSettings(configured: false));
    expect(
      find.text('Server key: not set in this build, so online grading will not run.'),
      findsOneWidget,
    );
  });
}
