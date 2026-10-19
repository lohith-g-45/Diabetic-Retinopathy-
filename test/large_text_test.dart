import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_codec.dart';
import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/db/encryption_migrator.dart';
import 'package:dr_screening_app/db/encryption_service.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/screens/about_screen.dart';
import 'package:dr_screening_app/screens/add_patient_screen.dart';
import 'package:dr_screening_app/screens/consent_screen.dart';
import 'package:dr_screening_app/screens/dashboard_screen.dart';
import 'package:dr_screening_app/screens/database_problem_screen.dart';
import 'package:dr_screening_app/screens/image_capture_screen.dart';
import 'package:dr_screening_app/screens/login_screen.dart';
import 'package:dr_screening_app/screens/patient_detail_screen.dart';
import 'package:dr_screening_app/screens/settings_screen.dart';
import 'package:dr_screening_app/screens/visit_detail_screen.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';
import 'package:dr_screening_app/services/sync_service.dart';
import 'package:dr_screening_app/theme/app_theme.dart';
import 'package:dr_screening_app/utils/error_handling.dart';
import 'package:dr_screening_app/widgets/error_retry_view.dart';

/// Every main screen at the largest text size people commonly use (150%) on a small phone (360 x 740):
/// nothing may overflow (an overflow throws a layout error in tests), and the main actions must still exist.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late int richPatientId; // v1 consent: shows the longest consent card
  late Visit richVisit; // offline "No DR" vs online top class below 50%: banner + "Most likely"

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_large_text_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    final db = DatabaseHelper.instance;
    richPatientId = await db.insertPatient(
      Patient(name: 'Venkataramanan Subramaniam Iyer-Krishnamurthy', age: 54, gender: 'Female', phone: '9000000001', createdAt: '2026-09-01T10:00:00'),
    );
    await db.setPatientConsent(richPatientId, at: '2026-10-01T09:00:00', version: 'v1', recordedBy: 'uid');
    await db.insertPatient(Patient(name: 'Ravi Kumar', age: 61, gender: 'Male', phone: '9000000002', createdAt: '2026-09-02T11:30:00'));
    final visitId = await db.insertVisit(Visit(patientId: richPatientId, visitDate: '2026-10-18', eyeSide: 'L', notes: 'A long note that goes on and on to see how the list tile copes with big text.'));
    final imageId = await db.insertImage(ImageRecord(visitId: visitId, localFilePath: p.join(tmp.path, 'missing.jpg'), source: 'captured', timestamp: 't'));
    await db.insertDiagnosis(
      Diagnosis(
        imageId: imageId,
        prediction: 'No DR',
        confidence: 0.974,
        modelVersion: 'mobilenetv2-aptos-v1',
        detailedGrade: 'No DR',
        classProbabilities: const {'No DR': 0.394, 'Mild': 0.098, 'Moderate': 0.306, 'Severe': 0.124, 'Proliferative': 0.078},
        onlineModelVersion: 'v1-qwk0.80',
      ),
    );
    richVisit = (await db.getVisitsForPatient(richPatientId)).single;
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

  Future<void> settle(WidgetTester tester, {int rounds = 24}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// [scale] 1.5 = 150% text. The screen is a small phone: 360 x 740.
  Future<void> show(WidgetTester tester, Widget home, {double scale = 1.5}) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
        home: home,
      ),
    );
    await settle(tester);
  }

  void expectNoOverflow(WidgetTester tester, String what) {
    final exception = tester.takeException();
    expect(exception, isNull, reason: '$what overflowed at 150% text: $exception');
  }

  /// Scrolls through the whole screen once (lists build lazily; this also lays out the lower parts).
  Future<void> scrollThrough(WidgetTester tester) async {
    final scrollable = find.byType(Scrollable);
    if (scrollable.evaluate().isEmpty) return;
    for (var i = 0; i < 6; i++) {
      await tester.drag(scrollable.first, const Offset(0, -300));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  group('150% text, small phone: no overflow', () {
    testWidgets('login (with an error message showing)', (tester) async {
      await show(tester, LoginScreen(signIn: (e, p) async => throw StateError('x')));
      await tester.enterText(find.widgetWithText(TextFormField, 'Email'), 'doctor-with-a-long-address@example-hospital.org');
      await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'password');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign In'));
      await settle(tester, rounds: 4);
      expect(find.text('Something went wrong. Please try again.'), findsOneWidget);
      await scrollThrough(tester);
      expectNoOverflow(tester, 'login');
    });

    testWidgets('patient list', (tester) async {
      await show(tester, DashboardScreen(currentEmail: () => 'doctor@example.com', signOut: () async {}));
      expect(find.byType(Card), findsWidgets);
      await scrollThrough(tester);
      expectNoOverflow(tester, 'patient list');
    });

    testWidgets('patient list when empty and when the load failed', (tester) async {
      await tester.runAsync(() async => (await DatabaseHelper.instance.database).execute('ALTER TABLE patients RENAME TO patients_hidden'));
      await show(tester, DashboardScreen(currentEmail: () => 'doctor@example.com', signOut: () async {}));
      expect(find.byType(ErrorRetryView), findsOneWidget);
      expectNoOverflow(tester, 'patient list error');
    });

    testWidgets('add patient (consent step)', (tester) async {
      await show(tester, const AddPatientScreen());
      await scrollThrough(tester);
      expect(find.byKey(const Key('save-without-consent')), findsOneWidget);
      expectNoOverflow(tester, 'add patient');
    });

    testWidgets('edit patient', (tester) async {
      final patient = (await tester.runAsync(() => DatabaseHelper.instance.getPatient(richPatientId)))!;
      await show(tester, AddPatientScreen(existingPatient: patient));
      expect(find.byKey(const Key('update-patient')), findsOneWidget);
      expectNoOverflow(tester, 'edit patient');
    });

    testWidgets('patient screen with a v1 consent (the longest consent card)', (tester) async {
      final patient = (await tester.runAsync(() => DatabaseHelper.instance.getPatient(richPatientId)))!;
      await show(tester, PatientDetailScreen(patient: patient));
      expect(find.byKey(const Key('consent-old-version-note')), findsOneWidget);
      expectNoOverflow(tester, 'patient screen');
    });

    testWidgets('consent screen', (tester) async {
      final patient = (await tester.runAsync(() => DatabaseHelper.instance.getPatient(richPatientId)))!;
      await show(tester, ConsentScreen(patient: patient));
      await scrollThrough(tester);
      expectNoOverflow(tester, 'consent screen');
    });

    testWidgets('new visit screen', (tester) async {
      final patient = (await tester.runAsync(() => DatabaseHelper.instance.getPatient(richPatientId)))!;
      await show(tester, ImageCaptureScreen(patient: patient));
      await scrollThrough(tester);
      expect(find.text('Capture Photo'), findsOneWidget);
      expectNoOverflow(tester, 'new visit');
    });

    testWidgets('visit screen: uncertain-result banner, "Most likely", online card', (tester) async {
      await show(tester, VisitDetailScreen(visit: richVisit, onlineGradingSource: _QuietSource()));
      await settle(tester);
      expect(find.byKey(const Key('uncertainty-banner')), findsOneWidget);
      await scrollThrough(tester);
      expectNoOverflow(tester, 'visit screen');
    });

    testWidgets('visit screen when its load failed', (tester) async {
      await tester.runAsync(() async => (await DatabaseHelper.instance.database).execute('ALTER TABLE images RENAME TO images_hidden'));
      await show(tester, VisitDetailScreen(visit: richVisit, onlineGradingSource: _QuietSource()));
      expect(find.byType(ErrorRetryView), findsOneWidget);
      expectNoOverflow(tester, 'visit error');
    });

    testWidgets('settings (sharing, encryption status, old-copy entry, delete all)', (tester) async {
      await show(
        tester,
        SettingsScreen(settings: _Settings(), sync: _Sync(), encryption: _Encryption()),
      );
      await tester.scrollUntilVisible(find.byKey(const Key('wipe-tile')), 300, scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const Key('wipe-tile')), findsOneWidget);
      expectNoOverflow(tester, 'settings');
    });

    testWidgets('about and disclaimer', (tester) async {
      await show(tester, const AboutScreen());
      await scrollThrough(tester);
      expectNoOverflow(tester, 'about');
    });

    testWidgets('the "database locked" and start-up problem screens', (tester) async {
      await show(tester, DatabaseProblemApp(message: EncryptionService.blockedMessage(EncryptionReason.keyMissing), onRetry: () async {}));
      expectNoOverflow(tester, 'database locked');
      await show(tester, DatabaseProblemApp(title: kStartupErrorTitle, message: kStartupErrorBody, onRetry: () async {}));
      expectNoOverflow(tester, 'start-up problem');
    });

    testWidgets('the friendly error widget', (tester) async {
      await show(tester, const Scaffold(body: FriendlyErrorView()));
      expectNoOverflow(tester, 'friendly error');
    });
  });

  group('the screens still work at 200% (the Android maximum), with no overflow either', () {
    testWidgets('patient list, add patient, patient screen, settings', (tester) async {
      await show(tester, DashboardScreen(currentEmail: () => 'doctor@example.com', signOut: () async {}), scale: 2.0);
      expectNoOverflow(tester, 'patient list @200%');
      final patient = (await tester.runAsync(() => DatabaseHelper.instance.getPatient(richPatientId)))!;
      await show(tester, PatientDetailScreen(patient: patient), scale: 2.0);
      expectNoOverflow(tester, 'patient screen @200%');
      await show(tester, const AddPatientScreen(), scale: 2.0);
      await scrollThrough(tester);
      expectNoOverflow(tester, 'add patient @200%');
      await show(tester, SettingsScreen(settings: _Settings(), sync: _Sync(), encryption: _Encryption()), scale: 2.0);
      await scrollThrough(tester);
      expectNoOverflow(tester, 'settings @200%');
    });
  });
}

class _Settings implements OnlineGradingSettings {
  @override
  bool get isConfigured => true;
  @override
  Future<bool> isEnabled() async => true;
  @override
  Future<void> setEnabled(bool enabled) async {}
  @override
  Future<bool> isNoticeAcknowledged() async => true;
  @override
  Future<void> acknowledgeNotice() async {}
}

class _Sync extends SyncService {
  @override
  Future<bool> isEnabled() async => true;
  @override
  Future<SyncStatus> status() async =>
      const SyncStatus(enabled: true, configured: true, pending: 12, synced: 340, failed: 3, lastSuccessAt: '2026-10-19T14:05:00');
}

class _Encryption extends EncryptionService {
  @override
  DatabasePlan? get plan => DatabasePlan(path: 'x', codec: const PlainSqfliteCodec(), status: EncryptionStatus.notEncrypted, reason: EncryptionReason.keystoreUnavailable);
  @override
  Future<bool> oldCopyAvailable() async => true;
}

class _QuietSource implements OnlineGradingStatusSource {
  final _n = <int, ValueNotifier<OnlineGradingState>>{};
  @override
  bool get isConfigured => true;
  @override
  Future<bool> isEnabled() async => true;
  @override
  ValueListenable<OnlineGradingState> stateFor(int imageId) => _n.putIfAbsent(imageId, () => ValueNotifier(const OnlineGradingState.idle()));
  @override
  OnlineGradingState currentState(int imageId) => stateFor(imageId).value;
  @override
  Future<void> gradeNow(int imageId, String imagePath) async {}
}
