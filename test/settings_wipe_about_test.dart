import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/config/online_config.dart';
import 'package:dr_screening_app/screens/about_screen.dart';
import 'package:dr_screening_app/screens/settings_screen.dart';
import 'package:dr_screening_app/services/data_wipe_service.dart';
import 'package:dr_screening_app/services/dr_inference_service.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';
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

class _FakeWipe extends DataWipeService {
  _FakeWipe({this.result = const WipeResult(photoFilesFailed: 0), this.error});

  final WipeResult result;
  final Object? error;
  int calls = 0;

  @override
  Future<WipeResult> wipeAll() async {
    calls++;
    if (error != null) throw error!;
    return result;
  }
}

void main() {
  late _FakeWipe wipe;
  Object? popped;

  setUp(() {
    wipe = _FakeWipe();
    popped = null;
  });

  Future<void> openSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async => popped = await Navigator.of(context).push<String>(
                  MaterialPageRoute<String>(builder: (_) => SettingsScreen(settings: _MemorySettings(), dataWipe: wipe)),
                ),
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

  group('About and disclaimer', () {
    testWidgets('reachable from Settings; says it is a screening aid, not a diagnosis, not validated', (tester) async {
      await openSettings(tester);
      await tester.tap(find.byKey(const Key('about-tile')));
      await tester.pumpAndSettle();

      expect(find.text('About and disclaimer'), findsWidgets);
      expect(find.text(AboutScreen.disclaimerTitle), findsOneWidget);
      final text = tester.widget<Text>(find.byKey(const Key('about-disclaimer'))).data!;
      expect(text, contains('screening aid'));
      expect(text, contains('not a diagnosis'));
      expect(text, contains('not a medical device'));
      expect(text, contains('not been clinically validated'));
      expect(text, contains('confirmed by a qualified doctor'));
    });

    testWidgets('model names come from the code that uses them', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: AboutScreen()));

      expect(tester.widget<Text>(find.byKey(const Key('about-offline-model'))).data, contains(DrInferenceService.modelVersion));
      expect(tester.widget<Text>(find.byKey(const Key('about-online-model'))).data, contains(OnlineConfig.expectedModelVersion));
      expect(DrInferenceService.modelVersion, 'mobilenetv2-aptos-v1');
      expect(OnlineConfig.expectedModelVersion, 'v1-qwk0.80');
    });

    testWidgets('accuracy is labelled as measured on APTOS images and NOT on this device\'s camera', (tester) async {
      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: AboutScreen()));

      final intro = tester.widget<Text>(find.byKey(const Key('about-accuracy-intro'))).data!;
      expect(intro, contains('APTOS'));
      expect(intro, contains("NOT on photographs taken with this device's camera"));
      expect(intro, contains('NOT on your patients'));
      for (final line in AboutScreen.accuracyLines) {
        expect(find.text(line), findsOneWidget);
      }
      expect(find.textContaining('No accuracy figure has been measured by this project for the online model'), findsOneWidget);
      expect(find.textContaining('unvalidated'), findsOneWidget);
    });

    testWidgets('says the app is designed for light mode, and that photos only go online with consent', (tester) async {
      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: AboutScreen()));
      expect(find.text('The app is designed for light mode.'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('about-data'))).data, contains('has given consent'));
    });
  });

  group('Delete all data on this phone', () {
    testWidgets('Cancel on the first warning does nothing', (tester) async {
      await openSettings(tester);
      await tester.tap(find.byKey(const Key('wipe-tile')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wipe-warning')), findsOneWidget);
      expect(find.textContaining('cannot be undone'), findsOneWidget);

      await tester.tap(find.byKey(const Key('wipe-warning-cancel')));
      await tester.pumpAndSettle();

      expect(wipe.calls, 0);
      expect(find.byKey(const Key('wipe-confirm')), findsNothing);
    });

    testWidgets('the second step needs the exact word; wrong or lower-case words keep the button disabled', (tester) async {
      await openSettings(tester);
      await tester.tap(find.byKey(const Key('wipe-tile')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wipe-warning-continue')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wipe-confirm')), findsOneWidget);

      FilledButton button() => tester.widget<FilledButton>(find.byKey(const Key('wipe-confirm-delete')));
      expect(button().onPressed, isNull, reason: 'nothing typed yet');

      for (final wrong in ['delete', 'DELET', 'DELETE ME', 'yes', '']) {
        await tester.enterText(find.byKey(const Key('wipe-confirm-field')), wrong);
        await tester.pump();
        expect(button().onPressed, isNull, reason: '"$wrong"');
      }

      await tester.enterText(find.byKey(const Key('wipe-confirm-field')), 'DELETE');
      await tester.pump();
      expect(button().onPressed, isNotNull);
      expect(wipe.calls, 0, reason: 'nothing happens until the button is pressed');
    });

    testWidgets('Cancel on the second step does nothing', (tester) async {
      await openSettings(tester);
      await tester.tap(find.byKey(const Key('wipe-tile')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wipe-warning-continue')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('wipe-confirm-field')), 'DELETE');
      await tester.pump();

      await tester.tap(find.byKey(const Key('wipe-confirm-cancel')));
      await tester.pumpAndSettle();

      expect(wipe.calls, 0);
      expect(find.byType(SettingsScreen), findsOneWidget);
    });

    testWidgets('typing DELETE and confirming wipes once, shows the result and returns "wiped" to the list', (tester) async {
      await openSettings(tester);
      await tester.tap(find.byKey(const Key('wipe-tile')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wipe-warning-continue')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('wipe-confirm-field')), 'DELETE');
      await tester.pump();

      await tester.tap(find.byKey(const Key('wipe-confirm-delete')));
      await tester.pumpAndSettle();

      expect(wipe.calls, 1);
      expect(popped, 'wiped');
      expect(find.text('All data on this phone was deleted.'), findsOneWidget);
    });

    testWidgets('a failed wipe says so in plain words, stays on Settings and changes nothing on screen', (tester) async {
      wipe = _FakeWipe(error: StateError('database is locked: /data/user/0/secret.db'));
      await openSettings(tester);
      await tester.tap(find.byKey(const Key('wipe-tile')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wipe-warning-continue')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('wipe-confirm-field')), 'DELETE');
      await tester.pump();
      await tester.tap(find.byKey(const Key('wipe-confirm-delete')));
      await tester.pumpAndSettle();

      expect(find.text('Could not delete the data. Nothing was changed. Please try again.'), findsOneWidget);
      expect(find.textContaining('secret.db'), findsNothing);
      expect(find.textContaining('StateError'), findsNothing);
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(popped, isNull);
    });

    testWidgets('records deleted but some photos stuck: the message says how many', (tester) async {
      wipe = _FakeWipe(result: const WipeResult(photoFilesFailed: 2));
      await openSettings(tester);
      await tester.tap(find.byKey(const Key('wipe-tile')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('wipe-warning-continue')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('wipe-confirm-field')), 'DELETE');
      await tester.pump();
      await tester.tap(find.byKey(const Key('wipe-confirm-delete')));
      await tester.pumpAndSettle();

      expect(find.text('The records were deleted, but 2 photo file(s) could not be removed.'), findsOneWidget);
      expect(popped, 'wiped');
    });
  });
}
