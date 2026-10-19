import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/sync_outbox_row.dart';
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/services/cache_sweeper.dart';
import 'package:dr_screening_app/services/consent_gate.dart';
import 'package:dr_screening_app/services/consent_service.dart';
import 'package:dr_screening_app/services/dr_inference_service.dart';
import 'package:dr_screening_app/services/online_grading_client.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';
import 'package:dr_screening_app/services/sync_client.dart';
import 'package:dr_screening_app/services/sync_payload.dart';
import 'package:dr_screening_app/services/sync_service.dart';
import 'package:dr_screening_app/services/visit_save_service.dart';

import 'support/fake_grading_server.dart';
import 'support/fake_sync_server.dart';

typedef Seeded = ({int patientId, int imageId});

/// The sync service against a real temporary database and a local server that behaves like
/// POST /sync of main.py. "Nothing sent" means the server saw zero requests.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late FakeSyncServer server;
  late DateTime now;
  late ConsentService consent;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_sync_service_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    server = await FakeSyncServer.start();
    now = DateTime(2026, 10, 19, 10, 0, 0);
    consent = ConsentService(currentUid: () => 'doctor-uid', clock: () => now);
  });

  tearDown(() async {
    await server.stop();
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  final db = DatabaseHelper.instance;

  SyncService makeService({String? baseUrl, String key = fakeApiKey, Duration? timeout, int maxAttempts = 10, int batchSize = 20, bool auto = false}) {
    return SyncService(
      client: SyncClient(baseUrl: baseUrl ?? server.baseUrl, apiKey: key, timeout: timeout ?? const Duration(seconds: 5)),
      clock: () => now,
      maxAttempts: maxAttempts,
      batchSize: batchSize,
      autoRunAfterQueue: auto,
    );
  }

  /// A patient with a visit, a photo row and an offline result. [consentVersion]: null = never asked.
  Future<Seeded> seed(String name, {String? consentVersion = 'v2', bool withdrawn = false, int age = 54, String phone = '9000000001', String visitDate = '2026-10-18'}) async {
    final patientId = await db.insertPatient(Patient(name: name, age: age, gender: 'Female', phone: phone, createdAt: '2026-09-01T10:00:00'));
    if (consentVersion != null) {
      await db.setPatientConsent(patientId, at: '2026-10-01T09:00:00', version: consentVersion, recordedBy: 'doctor-uid');
    }
    if (withdrawn) await consent.withdraw(patientId);
    final visitId = await db.insertVisit(Visit(patientId: patientId, visitDate: visitDate, eyeSide: 'L', notes: 'private note'));
    final imageId = await db.insertImage(ImageRecord(visitId: visitId, localFilePath: '/data/retina_images/$name.jpg', source: 'captured', timestamp: '2026-10-18T10:01:00'));
    await db.insertDiagnosis(Diagnosis(imageId: imageId, prediction: 'No DR', confidence: 0.974, modelVersion: 'mobilenetv2-aptos-v1'));
    return (patientId: patientId, imageId: imageId);
  }

  Future<List<OutboxRow>> outbox() => db.allOutbox();

  group('sharing is OFF by default', () {
    test('nothing is queued and nothing is sent', () async {
      final svc = makeService();
      final s = await seed('Asha Rao');

      expect(await svc.isEnabled(), isFalse);
      await svc.queueForImage(s.imageId);
      final result = await svc.run();

      expect(result.outcome, SyncOutcome.disabled);
      expect(await outbox(), isEmpty);
      expect(server.requestCount, 0);
    });

    test('switching it on and off is remembered', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      expect(await makeService().isEnabled(), isTrue);
      await svc.setEnabled(false);
      expect(await makeService().isEnabled(), isFalse);
    });

    test('a run while it is off sends nothing even if rows are waiting', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a');
      await svc.queueForImage(s.imageId);
      await svc.setEnabled(false);
      final result = await svc.run();
      expect(result.outcome, SyncOutcome.disabled);
      expect(server.requestCount, 0);
      expect((await outbox()).single.status, OutboxStatus.pending);
    });
  });

  group('consent gating', () {
    test('consent text v1: queued NOTHING, zero requests (online grading is allowed, sharing is not)', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a', consentVersion: 'v1');

      await svc.queueForImage(s.imageId);
      final result = await svc.run(manual: true);

      expect(await outbox(), isEmpty);
      expect(result.outcome, SyncOutcome.nothingToSend);
      expect(server.requestCount, 0);
    });

    test('never asked, and withdrawn: queued nothing, zero requests', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final never = await seed('never', consentVersion: null);
      final withdrawn = await seed('withdrawn', withdrawn: true);

      await svc.queueForImage(never.imageId);
      await svc.queueForImage(withdrawn.imageId);
      await svc.run(manual: true);

      expect(await outbox(), isEmpty);
      expect(server.requestCount, 0);
    });

    test('consent text v2: queued, sent, and the server stores it', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a');

      await svc.queueForImage(s.imageId);
      final result = await svc.run();

      expect(result.outcome, SyncOutcome.sent);
      expect(result.sent, 1);
      expect(server.stored, hasLength(1));
      expect((await outbox()).single.status, OutboxStatus.synced);
    });

    test('later versions (v3) also allow sharing', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a', consentVersion: 'v3');
      await svc.queueForImage(s.imageId);
      expect((await svc.run()).sent, 1);
    });

    test('withdrawn AFTER queueing: the unsent rows are removed and nothing is sent', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final a = await seed('a');
      final b = await seed('b');
      await svc.queueForImage(a.imageId);
      await svc.queueForImage(b.imageId);
      expect(await outbox(), hasLength(2));

      await consent.withdraw(a.patientId);
      expect((await outbox()).map((r) => r.patientId), [b.patientId], reason: 'a\'s unsent row is gone at once');
      final result = await svc.run();

      expect(result.sent, 1, reason: 'only b was sent');
      final stored = server.stored.values.map((v) => v['patient_pid']).toSet();
      expect(stored, {await db.ensureSyncPid(b.patientId)});
    });

    test('consent is checked AGAIN at send time (a row that slipped through is deleted, never sent)', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a');
      await svc.queueForImage(s.imageId);
      // consent disappears without going through withdraw (for example edited data)
      final raw = await db.database;
      await raw.update('patients', {'consent_version': 'v1'}, where: 'id = ?', whereArgs: [s.patientId]);

      final result = await svc.run();

      expect(server.requestCount, 0);
      expect(result.outcome, SyncOutcome.nothingToSend);
      expect(await outbox(), isEmpty);
    });

    test('a patient who was deleted while queued: the row is gone and nothing is sent', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a');
      await svc.queueForImage(s.imageId);
      await db.deletePatient(s.patientId);
      await svc.run();
      expect(server.requestCount, 0);
      expect(await outbox(), isEmpty);
    });
  });

  group('what is sent', () {
    test('exactly the whitelisted fields, and the server receives no identifying value', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('Asha Rao', phone: '9000000001', age: 54, visitDate: '2026-10-18');
      await svc.queueForImage(s.imageId);
      await svc.run();

      expect(server.batches, hasLength(1));
      final record = server.batches.single.single as Map;
      expect(record.keys.toSet(), {'record_type', 'record_id', 'payload'});
      expect(record['record_type'], 'diagnosis');
      expect(record['record_id'], isA<int>());
      expect(record['record_id'] as int, lessThan(1 << 52));

      final payload = record['payload'] as Map;
      expect(payload.keys.toSet(), kSyncPayloadKeys);
      expect(payload['age_band'], '50-54');
      expect(payload['sex'], 'F');
      expect(payload['visit_month'], '2026-10');
      expect(payload['eye'], 'L');
      expect(payload['patient_pid'], await db.ensureSyncPid(s.patientId));
      expect((payload['offline_result'] as Map)['label'], 'No DR');
      expect(payload['online_result'], isNull);

      // the WHOLE request body, as the server saw it
      final body = server.rawBodies.single.toLowerCase();
      for (final secret in ['asha', 'rao', '9000000001', '2026-10-18', 'private note', 'retina_images', '.jpg', 'doctor-uid', '"phone"', '"name"', '"notes"', '"image_id"', '"patient_id"']) {
        expect(body, isNot(contains(secret)), reason: 'request body must not contain "$secret"');
      }
      // the local numeric ids are not sent either
      expect(payload.values.where((v) => v is int && v != 1), isEmpty);
    });

    test('a payload tampered with in the database (an extra "name") is refused before sending', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a');
      await svc.queueForImage(s.imageId);
      final row = (await outbox()).single;
      final tampered = jsonDecode(row.payload) as Map<String, dynamic>..['name'] = 'Asha Rao';
      await (await db.database).update('sync_outbox', {'payload': jsonEncode(tampered)}, where: 'id = ?', whereArgs: [row.id]);

      final result = await svc.run();

      expect(server.requestCount, 0, reason: 'the whitelist guard runs right before sending');
      expect(result.failed, 1);
      final after = (await outbox()).single;
      expect(after.status, OutboxStatus.failed);
      expect(after.lastError, 'bad_payload');
    });

    test('an unusable visit date or eye is not shared (nothing queued)', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a', visitDate: 'garbage');
      await svc.queueForImage(s.imageId);
      expect(await outbox(), isEmpty);
    });

    test('the key goes in the X-API-Key header only, never in the body', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      await svc.queueForImage((await seed('a')).imageId);
      await svc.run();
      expect(server.rawBodies.single, isNot(contains(fakeApiKey)));
    });
  });

  group('idempotency', () {
    test('sending the same record twice leaves ONE record on the server (the second is an update)', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a');
      await svc.queueForImage(s.imageId);
      await svc.run();
      final id = (await outbox()).single.recordId;

      // the response was lost on a real network: the phone still thinks it is pending and sends again
      await (await db.database).update('sync_outbox', {'status': 'pending', 'synced_at': null});
      await svc.run();

      expect(server.requestCount, 2);
      expect(server.stored.keys, ['diagnosis:$id'], reason: 'one record, same id');
      expect((server.batches[1].single as Map)['record_id'], id);
    });

    test('the online result arriving later refreshes the SAME record (same id, new payload)', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a');
      await svc.queueForImage(s.imageId);
      await svc.run();
      final id = (await outbox()).single.recordId;
      expect((server.stored['diagnosis:$id']!['online_result']), isNull);

      await db.updateOnlineGrade(s.imageId, grade: 'Moderate', probabilities: {'No DR': 0.05, 'Mild': 0.1, 'Moderate': 0.6, 'Severe': 0.15, 'Proliferative': 0.1}, modelVersion: 'v1-qwk0.80');
      await svc.queueForImage(s.imageId);
      expect((await outbox()).single.recordId, id);
      expect((await outbox()).single.status, OutboxStatus.pending);
      await svc.run();

      expect(server.stored, hasLength(1));
      final online = server.stored['diagnosis:$id']!['online_result'] as Map;
      expect(online['grade'], 'Moderate');
      expect((online['probabilities'] as Map)['Moderate'], 0.6);
      expect(online['model'], 'v1-qwk0.80');
    });

    test('a record id is generated once and never changes across retries', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a');
      await svc.queueForImage(s.imageId);
      final id = (await outbox()).single.recordId;
      server.forceStatus = 503;
      await svc.run();
      now = now.add(const Duration(hours: 1));
      await svc.run();
      expect((await outbox()).single.recordId, id);
    });
  });

  group('retry with backoff (fake clock)', () {
    test('the wait doubles from 30 s and is capped at 6 hours', () {
      final svc = makeService();
      expect(svc.backoffAfter(0), Duration.zero);
      expect(svc.backoffAfter(1), const Duration(seconds: 30));
      expect(svc.backoffAfter(2), const Duration(seconds: 60));
      expect(svc.backoffAfter(3), const Duration(seconds: 120));
      expect(svc.backoffAfter(4), const Duration(seconds: 240));
      expect(svc.backoffAfter(9), const Duration(seconds: 30 * 256));
      expect(svc.backoffAfter(10), const Duration(seconds: 30 * 512 > 21600 ? 21600 : 30 * 512));
      expect(svc.backoffAfter(40), const Duration(hours: 6));
    });

    test('a server error: stays pending, waits, retries only when the time has come, then succeeds', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      await svc.queueForImage((await seed('a')).imageId);
      server.forceStatus = 503;

      var result = await svc.run();
      expect(result.outcome, SyncOutcome.willRetry);
      var row = (await outbox()).single;
      expect([row.status, row.attempts, row.lastError], [OutboxStatus.pending, 1, 'http_503']);
      expect(row.nextAttemptAt, now.add(const Duration(seconds: 30)).toIso8601String());
      expect(server.requestCount, 1);

      // 29 seconds later: not yet
      now = now.add(const Duration(seconds: 29));
      result = await svc.run();
      expect(result.outcome, SyncOutcome.nothingToSend);
      expect(server.requestCount, 1, reason: 'no request before the retry time');

      // 31 seconds after the first failure: second attempt fails, wait doubles
      now = now.add(const Duration(seconds: 2));
      await svc.run();
      row = (await outbox()).single;
      expect([row.attempts, row.nextAttemptAt], [2, now.add(const Duration(seconds: 60)).toIso8601String()]);
      expect(server.requestCount, 2);

      // the server recovers
      server.forceStatus = null;
      now = now.add(const Duration(seconds: 61));
      result = await svc.run();
      expect(result.outcome, SyncOutcome.sent);
      row = (await outbox()).single;
      expect([row.status, row.lastError], [OutboxStatus.synced, isNull]);
      expect(server.stored, hasLength(1));
    });

    test('after the maximum number of attempts the record becomes "failed"; Sync now gives it another chance', () async {
      final svc = makeService(maxAttempts: 3);
      await svc.setEnabled(true);
      await svc.queueForImage((await seed('a')).imageId);
      server.forceStatus = 500;

      for (var i = 0; i < 3; i++) {
        await svc.run();
        now = now.add(const Duration(hours: 7)); // past any backoff
      }
      var row = (await outbox()).single;
      expect([row.status, row.attempts], [OutboxStatus.failed, 3]);
      final requestsWhileFailing = server.requestCount;

      // failed rows are not retried by themselves
      await svc.run();
      expect(server.requestCount, requestsWhileFailing);
      expect((await svc.status()).failed, 1);

      // the user taps "Sync now" after the server is back
      server.forceStatus = null;
      final result = await svc.run(manual: true);
      expect(result.outcome, SyncOutcome.sent);
      row = (await outbox()).single;
      expect(row.status, OutboxStatus.synced);
    });

    test('Sync now also skips the waiting time', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      await svc.queueForImage((await seed('a')).imageId);
      server.forceStatus = 500;
      await svc.run();
      server.forceStatus = null;
      expect((await svc.run()).outcome, SyncOutcome.nothingToSend, reason: 'still waiting');
      expect((await svc.run(manual: true)).outcome, SyncOutcome.sent);
    });
  });

  group('offline and other failures never lose data or block anything', () {
    test('no network: willRetry, row stays queued, nothing thrown', () async {
      final deadUrl = server.baseUrl;
      await server.stop();
      server = await FakeSyncServer.start(); // so tearDown has something to stop
      final svc = makeService(baseUrl: deadUrl);
      await svc.setEnabled(true);
      await svc.queueForImage((await seed('a')).imageId);

      final result = await svc.run();

      expect(result.outcome, SyncOutcome.willRetry);
      final row = (await outbox()).single;
      expect([row.status, row.attempts, row.lastError], [OutboxStatus.pending, 1, 'network']);
    });

    test('timeout: willRetry with the code "timeout"', () async {
      server.delay = const Duration(seconds: 3);
      final svc = makeService(timeout: const Duration(milliseconds: 300));
      await svc.setEnabled(true);
      await svc.queueForImage((await seed('a')).imageId);
      final result = await svc.run();
      expect(result.outcome, SyncOutcome.willRetry);
      expect((await outbox()).single.lastError, 'timeout');
    });

    test('key not accepted (401): the run stops, nothing is used up, nothing is lost', () async {
      server.useADifferentKey();
      final svc = makeService();
      await svc.setEnabled(true);
      await svc.queueForImage((await seed('a')).imageId);

      final result = await svc.run();

      expect(result.outcome, SyncOutcome.unauthorized);
      final row = (await outbox()).single;
      expect([row.status, row.attempts], [OutboxStatus.pending, 0]);
    });

    test('no key in this build: nothing is sent', () async {
      final svc = makeService(key: '');
      await svc.setEnabled(true);
      await svc.queueForImage((await seed('a')).imageId);
      final result = await svc.run();
      expect(result.outcome, SyncOutcome.notConfigured);
      expect(server.requestCount, 0);
      expect((await svc.status()).configured, isFalse);
    });

    test('the server refuses one record (422): the others still go through, the bad one is "failed: rejected"', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final good1 = await seed('g1');
      final bad = await seed('bad');
      final good2 = await seed('g2');
      for (final s in [good1, bad, good2]) {
        await svc.queueForImage(s.imageId);
      }
      final badRow = (await outbox()).firstWhere((r) => r.imageId == bad.imageId);
      server.rejectIds.add(badRow.recordId);

      final result = await svc.run();

      expect(result.sent, 2);
      expect(result.failed, 1);
      final rows = {for (final r in await outbox()) r.imageId: r};
      expect(rows[good1.imageId]!.status, OutboxStatus.synced);
      expect(rows[good2.imageId]!.status, OutboxStatus.synced);
      expect(rows[bad.imageId]!.status, OutboxStatus.failed);
      expect(rows[bad.imageId]!.lastError, 'rejected');
      expect(server.stored, hasLength(2));
    });

    test('queueing never throws, even when the database is unusable', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final s = await seed('a');
      await (await db.database).execute('DROP TABLE sync_outbox');
      await svc.queueForImage(s.imageId); // must not throw
      await expectLater(svc.run(), completes);
    });

    test('two runs at the same time send each record once', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      await svc.queueForImage((await seed('a')).imageId);
      server.delay = const Duration(milliseconds: 300);

      final results = await Future.wait([svc.run(), svc.run()]);

      expect(server.requestCount, 1);
      expect(results.map((r) => r.outcome), containsAll([SyncOutcome.sent, SyncOutcome.nothingToSend]));
    });
  });

  group('batches', () {
    test('records go in batches of the configured size', () async {
      final svc = makeService(batchSize: 2);
      await svc.setEnabled(true);
      for (final n in ['a', 'b', 'c', 'd', 'e']) {
        await svc.queueForImage((await seed(n)).imageId);
      }
      final result = await svc.run();
      expect(result.sent, 5);
      expect(server.batches.map((b) => b.length), [2, 2, 1]);
      expect(server.stored, hasLength(5));
    });
  });

  group('status', () {
    test('counts and the time of the last success', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      expect((await svc.status()).lastSuccessAt, isNull);
      await svc.queueForImage((await seed('a')).imageId);
      await svc.queueForImage((await seed('b')).imageId);
      var st = await svc.status();
      expect([st.enabled, st.pending, st.synced, st.failed], [true, 2, 0, 0]);

      await svc.run();
      st = await svc.status();
      expect([st.pending, st.synced, st.failed], [0, 2, 0]);
      expect(st.lastSuccessAt, now.toIso8601String());
    });
  });

  group('wired to the app: results are queued when they are saved', () {
    late FakeServer gradingServer;
    setUp(() async => gradingServer = await FakeServer.start());
    tearDown(() async => gradingServer.stop());

    test('a saved visit is queued for a consenting patient; the online result later refreshes the same record', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final patientId = await db.insertPatient(Patient(name: 'Wired Patient', age: 61, gender: 'Male', phone: '9333333333', createdAt: 't'));
      await consent.record(patientId);

      final saver = VisitSaveService(
        copyPhoto: (source) => copyPhotoInto(Directory(p.join(tmp.path, 'retina_images')), source),
        pickerCleaner: PickerCacheCleaner(cacheRoots: () async => []),
        sweeper: CacheSweeper(cacheDir: () async => null),
        predict: (_) async => DrPrediction(label: 'Referable DR', confidence: 0.9),
        startOnlineGrading: (_, _) async => false,
        afterResultSaved: svc.queueForImage,
      );
      final picked = File(p.join(tmp.path, 'picked.png'))..writeAsBytesSync(img.encodePng(img.Image(width: 64, height: 64)));
      final saved = await saver.save(patientId: patientId, eyeSide: 'R', pickedPath: picked.path, source: 'captured');
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final queued = (await outbox()).single;
      expect(queued.imageId, saved.imageId);
      expect((jsonDecode(queued.payload) as Map)['online_result'], isNull);

      // the online result arrives
      final online = OnlineGradingService(
        client: OnlineGradingClient(baseUrl: gradingServer.baseUrl, apiKey: fakeApiKey),
        connectivityHint: ConnectivityHint(lookup: (_) async => [InternetAddress.loopbackIPv4]),
        consentLookup: (_) async => ConsentStatus.given,
        afterResultSaved: svc.queueForImage,
      );
      await online.gradeNow(saved.imageId!, saved.photoPath!);
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final refreshed = (await outbox()).single;
      expect(refreshed.recordId, queued.recordId, reason: 'same server record');
      expect(((jsonDecode(refreshed.payload) as Map)['online_result'] as Map)['grade'], 'Moderate');

      await svc.run();
      expect(server.stored, hasLength(1));
    });

    test('a visit of a patient WITHOUT sharing consent is never queued', () async {
      final svc = makeService();
      await svc.setEnabled(true);
      final patientId = await db.insertPatient(Patient(name: 'No Share', age: 61, gender: 'Male', phone: '9444444444', createdAt: 't'));
      await db.setPatientConsent(patientId, at: 't', version: 'v1', recordedBy: 'u'); // online grading yes, sharing no

      final saver = VisitSaveService(
        copyPhoto: (source) => copyPhotoInto(Directory(p.join(tmp.path, 'retina_images')), source),
        pickerCleaner: PickerCacheCleaner(cacheRoots: () async => []),
        sweeper: CacheSweeper(cacheDir: () async => null),
        predict: (_) async => DrPrediction(label: 'No DR', confidence: 0.9),
        startOnlineGrading: (_, _) async => false,
        afterResultSaved: svc.queueForImage,
      );
      final picked = File(p.join(tmp.path, 'picked2.png'))..writeAsBytesSync(img.encodePng(img.Image(width: 64, height: 64)));
      await saver.save(patientId: patientId, eyeSide: 'L', pickedPath: picked.path, source: 'captured');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await svc.run(manual: true);

      expect(await outbox(), isEmpty);
      expect(server.requestCount, 0);
    });
  });
}
