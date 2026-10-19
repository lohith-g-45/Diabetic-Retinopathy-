import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_codec.dart';
import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/db/encryption_migrator.dart';
import 'package:dr_screening_app/db/encryption_service.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/screens/database_problem_screen.dart';
import 'package:dr_screening_app/screens/settings_screen.dart';
import 'package:dr_screening_app/services/cache_sweeper.dart';
import 'package:dr_screening_app/services/data_wipe_service.dart';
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

class _QuietSync extends SyncService {
  @override
  Future<bool> isEnabled() async => false;
  @override
  Future<SyncStatus> status() async => const SyncStatus(enabled: false, configured: true, pending: 0, synced: 0, failed: 0, lastSuccessAt: null);
}

class _FakeEncryption extends EncryptionService {
  _FakeEncryption({required this.fakePlan, this.available = false, this.deleteResult = 0});

  final DatabasePlan? fakePlan;
  bool available;
  int? deleteResult;
  int deleteCalls = 0;

  @override
  DatabasePlan? get plan => fakePlan;

  @override
  Future<bool> oldCopyAvailable() async => available;

  @override
  Future<int?> deleteOldCopy() async {
    deleteCalls++;
    if (deleteResult == 0) available = false;
    return deleteResult;
  }
}

DatabasePlan _plan(EncryptionStatus status, [String? reason]) =>
    DatabasePlan(path: 'x', codec: const PlainSqfliteCodec(), status: status, reason: reason);

void main() {
  Future<void> openSettings(WidgetTester tester, _FakeEncryption enc) async {
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.light, home: SettingsScreen(settings: _MemorySettings(), sync: _QuietSync(), encryption: enc)),
    );
    await tester.pumpAndSettle();
  }

  String statusText(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('encryption-status'))).data!;
  final tile = find.byKey(const Key('old-copy-tile'));

  group('Settings shows the encryption state', () {
    testWidgets('ON', (tester) async {
      await openSettings(tester, _FakeEncryption(fakePlan: _plan(EncryptionStatus.encrypted)));
      expect(statusText(tester), startsWith('Database encryption: ON'));
      expect(statusText(tester), contains('Photographs are not encrypted'));
    });

    testWidgets('OFF, with the reason', (tester) async {
      await openSettings(tester, _FakeEncryption(fakePlan: _plan(EncryptionStatus.notEncrypted, EncryptionReason.keystoreUnavailable)));
      expect(statusText(tester), startsWith('Database encryption: OFF'));
      expect(statusText(tester), contains('secure key storage could not be used'));
    });

    testWidgets('not checked yet', (tester) async {
      await openSettings(tester, _FakeEncryption(fakePlan: null));
      expect(statusText(tester), 'Database encryption: not checked yet.');
    });
  });

  group('"Delete old unencrypted copy"', () {
    testWidgets('is NOT shown when there is no kept copy', (tester) async {
      await openSettings(tester, _FakeEncryption(fakePlan: _plan(EncryptionStatus.encrypted), available: false));
      expect(tile, findsNothing);
    });

    testWidgets('is shown when a kept copy exists, with a warning that it is not encrypted', (tester) async {
      await openSettings(tester, _FakeEncryption(fakePlan: _plan(EncryptionStatus.encrypted), available: true));
      expect(tile, findsOneWidget);
      expect(find.textContaining('It is NOT encrypted'), findsOneWidget);
    });

    testWidgets('Cancel deletes nothing', (tester) async {
      final enc = _FakeEncryption(fakePlan: _plan(EncryptionStatus.encrypted), available: true);
      await openSettings(tester, enc);

      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('old-copy-dialog')), findsOneWidget);
      expect(find.textContaining('cannot be undone'), findsOneWidget);
      expect(find.textContaining('checked that your patients and visits are all still there'), findsOneWidget);
      await tester.tap(find.byKey(const Key('old-copy-cancel')));
      await tester.pumpAndSettle();

      expect(enc.deleteCalls, 0);
      expect(tile, findsOneWidget);
    });

    testWidgets('confirming deletes it, says so, and the entry disappears', (tester) async {
      final enc = _FakeEncryption(fakePlan: _plan(EncryptionStatus.encrypted), available: true);
      await openSettings(tester, enc);

      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('old-copy-delete')));
      await tester.pumpAndSettle();

      expect(enc.deleteCalls, 1);
      expect(find.text('The old unencrypted copy was deleted.'), findsOneWidget);
      expect(tile, findsNothing);
    });

    testWidgets('if some files stay, it says how many', (tester) async {
      await openSettings(tester, _FakeEncryption(fakePlan: _plan(EncryptionStatus.encrypted), available: true, deleteResult: 2));
      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('old-copy-delete')));
      await tester.pumpAndSettle();
      expect(find.text('Could not delete 2 file(s) of the old copy.'), findsOneWidget);
      expect(tile, findsOneWidget, reason: 'still offered, so the user can try again');
    });

    testWidgets('if the service refuses (the encrypted database is not in use), it says nothing was deleted', (tester) async {
      await openSettings(tester, _FakeEncryption(fakePlan: _plan(EncryptionStatus.encrypted), available: true, deleteResult: null));
      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('old-copy-delete')));
      await tester.pumpAndSettle();
      expect(find.text('Nothing was deleted: the encrypted database is not in use.'), findsOneWidget);
    });
  });

  group('the "database locked" screen', () {
    testWidgets('shows the message and one action, "Try again"; nothing that deletes or starts fresh', (tester) async {
      var retries = 0;
      await tester.pumpWidget(
        DatabaseProblemApp(message: EncryptionService.blockedMessage(EncryptionReason.keyMissing), onRetry: () async => retries++),
      );

      expect(find.byKey(const Key('db-problem-title')), findsOneWidget);
      expect(find.textContaining('Nothing has been deleted or replaced'), findsOneWidget);
      expect(find.textContaining('do not reinstall the app'), findsOneWidget);
      expect(find.byType(FilledButton), findsOneWidget);
      expect(find.byType(TextButton), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(find.descendant(of: find.byType(FilledButton), matching: find.text('Try again')), findsOneWidget);
      expect(find.byType(InkWell), findsOneWidget, reason: 'the single button is the only tappable thing');

      await tester.tap(find.byKey(const Key('db-problem-retry')));
      expect(retries, 1);
    });
  });

  group('Delete all data also removes the old unencrypted copy', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('dr_wipe_old_copy_test');
      DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    });
    tearDown(() async {
      await DatabaseHelper.instance.close();
      DatabaseHelper.testDbPath = null;
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    DataWipeService wipe(Future<int> Function() oldCopy) => DataWipeService(
          photosDirectory: () async => Directory(p.join(tmp.path, 'photos')),
          sweeper: CacheSweeper(cacheDir: () async => null),
          resetInMemoryState: () {},
          deleteOldDatabaseCopy: oldCopy,
        );

    test('the old-copy deletion is part of the wipe, and files that stay are counted', () async {
      await DatabaseHelper.instance.insertPatient(Patient(name: 'A', age: 40, gender: 'Male', phone: '1', createdAt: 't'));
      var calls = 0;

      final clean = await wipe(() async {
        calls++;
        return 0;
      }).wipeAll();
      expect(calls, 1);
      expect(clean.complete, isTrue);

      final stuck = await wipe(() async => 2).wipeAll();
      expect(stuck.complete, isFalse);
      expect(stuck.photoFilesFailed, 2);
    });
  });
}
