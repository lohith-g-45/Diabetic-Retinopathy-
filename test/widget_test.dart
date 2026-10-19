import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/screens/settings_screen.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';
import 'package:dr_screening_app/theme/app_theme.dart';

/// Minimal in-memory settings, so the screen can be built without Firebase,
/// a database or the network (the app's real start-up needs Firebase).
class _MemorySettings implements OnlineGradingSettings {
  bool _enabled = false;
  bool _noticeSeen = false;

  @override
  bool get isConfigured => true;
  @override
  Future<bool> isEnabled() async => _enabled;
  @override
  Future<void> setEnabled(bool enabled) async => _enabled = enabled;
  @override
  Future<bool> isNoticeAcknowledged() async => _noticeSeen;
  @override
  Future<void> acknowledgeNotice() async => _noticeSeen = true;
}

void main() {
  testWidgets('Settings screen builds with the app theme and shows online grading switched off', (tester) async {
    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.light, home: SettingsScreen(settings: _MemorySettings())),
    );
    await tester.pump(); // the stored setting loads
    await tester.pump();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Online detailed grading'), findsOneWidget);
    final tile = tester.widget<SwitchListTile>(find.byKey(const Key('online-grading-switch')));
    expect(tile.value, isFalse, reason: 'online grading must be off by default');
    final share = tester.widget<SwitchListTile>(find.byKey(const Key('sync-switch')));
    expect(share.value, isFalse, reason: 'sharing de-identified results must be off by default');
  });
}
