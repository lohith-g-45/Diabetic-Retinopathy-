import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/screens/settings_screen.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';
import 'package:dr_screening_app/services/sync_service.dart';
import 'package:dr_screening_app/theme/app_theme.dart';

class _MemorySettings implements OnlineGradingSettings {
  @override
  bool get isConfigured => true;
  @override
  Future<bool> isEnabled() async => false;
  @override
  Future<void> setEnabled(bool enabled) async {}
  @override
  Future<bool> isNoticeAcknowledged() async => true;
  @override
  Future<void> acknowledgeNotice() async {}
}

class _FakeSync extends SyncService {
  _FakeSync({this.enabled = false, this.configured = true, this.pending = 0, this.failed = 0, this.last, this.outcome = const SyncRunResult(SyncOutcome.nothingToSend)});

  bool enabled;
  final bool configured;
  int pending;
  int failed;
  String? last;
  SyncRunResult outcome;
  final List<bool> setEnabledCalls = [];
  final List<bool> runCalls = [];

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  Future<void> setEnabled(bool value) async {
    setEnabledCalls.add(value);
    enabled = value;
  }

  @override
  bool get isConfigured => configured;

  @override
  Future<SyncStatus> status() async =>
      SyncStatus(enabled: enabled, configured: configured, pending: pending, synced: 0, failed: failed, lastSuccessAt: last);

  @override
  Future<SyncRunResult> run({bool manual = false}) async {
    runCalls.add(manual);
    return outcome;
  }
}

void main() {
  Future<void> open(WidgetTester tester, _FakeSync sync) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.light, home: SettingsScreen(settings: _MemorySettings(), sync: sync)));
    await tester.pumpAndSettle();
  }

  final sw = find.byKey(const Key('sync-switch'));
  final now = find.byKey(const Key('sync-now'));

  SwitchListTile switchTile(WidgetTester tester) => tester.widget<SwitchListTile>(sw);
  bool nowEnabled(WidgetTester tester) => tester.widget<OutlinedButton>(now).onPressed != null;
  String status(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('sync-status'))).data!;

  testWidgets('OFF by default, with a plain explanation of what is and is not shared', (tester) async {
    await open(tester, _FakeSync());

    expect(switchTile(tester).value, isFalse);
    expect(find.text('Share de-identified results with the study server'), findsOneWidget);
    expect(find.descendant(of: sw, matching: find.textContaining('Off by default')), findsOneWidget);
    expect(find.textContaining('without name, phone number or photograph'), findsOneWidget);
    expect(find.textContaining('age as a 5-year range, month of the visit only'), findsOneWidget);
    expect(find.textContaining('screening never waits for it'), findsOneWidget);
    expect(nowEnabled(tester), isFalse, reason: '"Sync now" does nothing while sharing is off');
  });

  testWidgets('status line: never synced', (tester) async {
    await open(tester, _FakeSync(pending: 0, failed: 0));
    expect(status(tester), 'Last sync: never. Waiting to be sent: 0. Failed: 0.');
  });

  testWidgets('status line: last sync time, pending and failed counts', (tester) async {
    await open(tester, _FakeSync(enabled: true, pending: 3, failed: 1, last: '2026-10-19T14:05:00'));
    expect(status(tester), 'Last sync: 19 Oct 2026, 14:05. Waiting to be sent: 3. Failed: 1.');
  });

  testWidgets('turning it ON shows what is and is not sent; Cancel leaves it off', (tester) async {
    final sync = _FakeSync();
    await open(tester, sync);

    await tester.tap(sw);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('sync-notice')), findsOneWidget);
    expect(find.textContaining('consent text v2 or later'), findsOneWidget);
    expect(find.textContaining('Never sent: name, phone number, photograph, exact dates, notes.'), findsOneWidget);
    expect(find.textContaining('Results already sent cannot be recalled'), findsOneWidget);

    await tester.tap(find.byKey(const Key('sync-notice-cancel')));
    await tester.pumpAndSettle();

    expect(sync.setEnabledCalls, isEmpty);
    expect(switchTile(tester).value, isFalse);
  });

  testWidgets('accepting the notice turns it on and enables "Sync now"', (tester) async {
    final sync = _FakeSync();
    await open(tester, sync);

    await tester.tap(sw);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sync-notice-accept')));
    await tester.pumpAndSettle();

    expect(sync.setEnabledCalls, [true]);
    expect(switchTile(tester).value, isTrue);
    expect(nowEnabled(tester), isTrue);
  });

  testWidgets('turning it OFF needs no dialog', (tester) async {
    final sync = _FakeSync(enabled: true);
    await open(tester, sync);
    expect(switchTile(tester).value, isTrue);

    await tester.tap(sw);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sync-notice')), findsNothing);
    expect(sync.setEnabledCalls, [false]);
    expect(switchTile(tester).value, isFalse);
  });

  group('Sync now', () {
    Future<void> tapAndRead(WidgetTester tester, _FakeSync sync, String expectedMessage) async {
      await open(tester, sync);
      await tester.tap(now);
      await tester.pumpAndSettle();
      expect(sync.runCalls, [true], reason: 'a manual run');
      expect(find.text(expectedMessage), findsOneWidget);
    }

    testWidgets('sent', (tester) async {
      await tapAndRead(tester, _FakeSync(enabled: true, outcome: const SyncRunResult(SyncOutcome.sent, sent: 3)), 'Sent 3 record(s).');
    });

    testWidgets('nothing to send', (tester) async {
      await tapAndRead(tester, _FakeSync(enabled: true), 'Nothing to send.');
    });

    testWidgets('no connection: says it will try again', (tester) async {
      await tapAndRead(tester, _FakeSync(enabled: true, outcome: const SyncRunResult(SyncOutcome.willRetry)), 'Could not reach the server. It will try again later.');
    });

    testWidgets('key refused', (tester) async {
      await tapAndRead(tester, _FakeSync(enabled: true, outcome: const SyncRunResult(SyncOutcome.unauthorized)), "The server did not accept this app's key.");
    });

    testWidgets('an unexpected error is a plain message, not an exception', (tester) async {
      final sync = _ThrowingSync();
      await open(tester, sync);
      await tester.tap(now);
      await tester.pumpAndSettle();
      expect(find.text('Could not sync. Please try again.'), findsOneWidget);
      expect(find.textContaining('boom'), findsNothing);
      expect(find.textContaining('StateError'), findsNothing);
    });
  });

  testWidgets('a build without a server key explains it and disables sharing', (tester) async {
    await open(tester, _FakeSync(configured: false));
    expect(status(tester), 'Sharing needs the server key, which is not set in this build.');
    expect(switchTile(tester).onChanged, isNull);
    expect(nowEnabled(tester), isFalse);
  });
}

class _ThrowingSync extends _FakeSync {
  _ThrowingSync() : super(enabled: true);

  @override
  Future<SyncRunResult> run({bool manual = false}) async => throw StateError('boom /data/secret');
}
