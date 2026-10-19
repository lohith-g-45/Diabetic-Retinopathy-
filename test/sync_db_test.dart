import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/sync_outbox_row.dart';
import 'package:dr_screening_app/models/visit.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_sync_db_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
  });

  tearDown(() async {
    DatabaseHelper.idRandom = Random.secure();
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  final db = DatabaseHelper.instance;

  Future<({int patientId, int imageId})> seed(String name, {String phone = '9000000000'}) async {
    final patientId = await db.insertPatient(Patient(name: name, age: 50, gender: 'Female', phone: phone, createdAt: 't'));
    final visitId = await db.insertVisit(Visit(patientId: patientId, visitDate: '2026-10-18', eyeSide: 'L'));
    final imageId = await db.insertImage(ImageRecord(visitId: visitId, localFilePath: '/x/$name.jpg', source: 'captured', timestamp: 't'));
    await db.insertDiagnosis(Diagnosis(imageId: imageId, prediction: 'No DR', confidence: 0.9, modelVersion: 'm'));
    return (patientId: patientId, imageId: imageId);
  }

  Future<OutboxRow> queue(({int patientId, int imageId}) s, {String payload = '{"a":1}', String now = '2026-10-19T10:00:00'}) =>
      db.upsertOutbox(recordType: 'diagnosis', patientId: s.patientId, imageId: s.imageId, payloadJson: payload, now: now);

  group('record ids', () {
    test('random, positive, below 2^52, and (practically) never repeating', () {
      final ids = <int>{};
      for (var i = 0; i < 5000; i++) {
        final id = DatabaseHelper.newRandomRecordId();
        expect(id, greaterThan(0));
        expect(id, lessThan(1 << 52));
        ids.add(id);
      }
      expect(ids.length, 5000, reason: '52 random bits: 5000 draws must not collide');
      expect(ids.any((id) => id > (1 << 40)), isTrue, reason: 'uses the whole range, not a small counter');
    });

    test('an id that is already taken is never handed out again', () async {
      final a = await seed('a');
      final b = await seed('b');
      // a random source that first returns the same numbers twice, then different ones
      final script = [7, 99, 7, 99, 8, 100];
      var i = 0;
      DatabaseHelper.idRandom = _Scripted(() => script[i++ % script.length]);

      final first = await queue(a);
      final second = await queue(b);

      expect(first.recordId, isNot(second.recordId));
    });
  });

  group('pseudonymous patient id', () {
    test('32 random hex characters, created once, never changes', () async {
      final s = await seed('Asha Rao', phone: '9000000001');
      final pid = await db.ensureSyncPid(s.patientId);
      expect(pid, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(await db.ensureSyncPid(s.patientId), pid);
      expect(await db.ensureSyncPid(s.patientId), pid);
    });

    test('is not derived from the name or the phone: two identical patients get different ids', () async {
      final a = await seed('Same Name', phone: '9111111111');
      final b = await seed('Same Name', phone: '9111111111');
      final pa = await db.ensureSyncPid(a.patientId);
      final pb = await db.ensureSyncPid(b.patientId);
      expect(pa, isNot(pb));
      for (final pid in [pa!, pb!]) {
        expect(pid.toLowerCase(), isNot(contains('same')));
        expect(pid, isNot(contains('9111111111')));
      }
    });

    test('an unknown patient has none', () async {
      expect(await db.ensureSyncPid(4242), isNull);
    });
  });

  group('outbox', () {
    test('a new row is pending with a record id, and the local ids stay local', () async {
      final s = await seed('a');
      final row = await queue(s);
      expect(row.status, OutboxStatus.pending);
      expect(row.attempts, 0);
      expect(row.recordType, 'diagnosis');
      expect(row.recordId, greaterThan(0));
      expect(row.patientId, s.patientId);
      expect(row.imageId, s.imageId);
      expect(row.nextAttemptAt, isNull);
      expect(row.syncedAt, isNull);
    });

    test('queueing the same image again keeps the record id, refreshes the payload and re-opens a synced row', () async {
      final s = await seed('a');
      final first = await queue(s, payload: '{"v":1}');
      await db.markOutboxSynced([first.id], now: '2026-10-19T10:05:00');
      expect((await db.allOutbox()).single.status, OutboxStatus.synced);

      final again = await queue(s, payload: '{"v":2}');

      expect(again.id, first.id, reason: 'still one row');
      expect(again.recordId, first.recordId, reason: 'the SAME server record id, so the server updates instead of duplicating');
      expect(again.payload, '{"v":2}');
      expect(again.status, OutboxStatus.pending);
      expect(await db.allOutbox(), hasLength(1));
    });

    test('different images get different record ids', () async {
      final a = await queue(await seed('a'));
      final b = await queue(await seed('b'));
      expect(a.recordId, isNot(b.recordId));
    });

    test('due rows: pending and not waiting for a retry time, oldest first, limited', () async {
      final rows = <OutboxRow>[];
      for (final n in ['a', 'b', 'c', 'd']) {
        rows.add(await queue(await seed(n)));
      }
      await db.markOutboxAttemptFailed([rows[1].id], errorCode: 'network', nextAttemptAt: '2026-10-19T12:00:00', maxAttempts: 10);
      await db.markOutboxSynced([rows[2].id], now: '2026-10-19T10:00:00');

      final early = await db.dueOutbox(now: '2026-10-19T11:00:00');
      expect(early.map((r) => r.id), [rows[0].id, rows[3].id], reason: 'b is waiting, c is done');
      final later = await db.dueOutbox(now: '2026-10-19T12:00:00');
      expect(later.map((r) => r.id), [rows[0].id, rows[1].id, rows[3].id]);
      expect((await db.dueOutbox(now: '2026-10-19T12:00:00', limit: 2)).length, 2);
    });

    test('failed attempts count up, keep the row pending, and give up at the limit', () async {
      final row = await queue(await seed('a'));
      for (var i = 1; i <= 2; i++) {
        await db.markOutboxAttemptFailed([row.id], errorCode: 'timeout', nextAttemptAt: 'later', maxAttempts: 3);
      }
      var now = (await db.allOutbox()).single;
      expect([now.attempts, now.status, now.lastError, now.nextAttemptAt], [2, OutboxStatus.pending, 'timeout', 'later']);

      await db.markOutboxAttemptFailed([row.id], errorCode: 'timeout', nextAttemptAt: 'later', maxAttempts: 3);
      now = (await db.allOutbox()).single;
      expect([now.attempts, now.status, now.nextAttemptAt], [3, OutboxStatus.failed, null]);
    });

    test('retry-now gives failed and waiting rows another chance but leaves synced rows alone', () async {
      final a = await queue(await seed('a'));
      final b = await queue(await seed('b'));
      final c = await queue(await seed('c'));
      await db.markOutboxFailed(a.id, errorCode: 'rejected');
      await db.markOutboxAttemptFailed([b.id], errorCode: 'network', nextAttemptAt: '2099-01-01T00:00:00', maxAttempts: 10);
      await db.markOutboxSynced([c.id], now: 'x');

      await db.retryOutboxNow();

      final rows = {for (final r in await db.allOutbox()) r.id: r};
      expect(rows[a.id]!.status, OutboxStatus.pending);
      expect(rows[a.id]!.attempts, 0);
      expect(rows[b.id]!.nextAttemptAt, isNull);
      expect(rows[c.id]!.status, OutboxStatus.synced);
    });

    test('counts by status', () async {
      final a = await queue(await seed('a'));
      final b = await queue(await seed('b'));
      await queue(await seed('c'));
      await db.markOutboxSynced([a.id], now: 'x');
      await db.markOutboxFailed(b.id, errorCode: 'rejected');
      expect(await db.outboxCounts(), {'pending': 1, 'synced': 1, 'failed': 1});
    });
  });

  group('the outbox follows the patient\'s data', () {
    test('withdrawing consent deletes the patient\'s UNSENT rows (pending and failed) and keeps the sent ones', () async {
      final a = await seed('a');
      final b = await seed('b');
      final sent = await queue(a);
      await db.markOutboxSynced([sent.id], now: 'x');
      final visit2 = await db.insertVisit(Visit(patientId: a.patientId, visitDate: '2026-10-19', eyeSide: 'R'));
      final image2 = await db.insertImage(ImageRecord(visitId: visit2, localFilePath: '/x/a2.jpg', source: 'captured', timestamp: 't'));
      await db.insertDiagnosis(Diagnosis(imageId: image2, prediction: 'No DR', confidence: 0.9, modelVersion: 'm'));
      final pending = await queue((patientId: a.patientId, imageId: image2));
      final failed = await queue(b);
      await db.markOutboxFailed(failed.id, errorCode: 'rejected');
      final others = await queue(await seed('c'));

      await db.withdrawPatientConsent(a.patientId, at: '2026-10-19T12:00:00');

      final left = {for (final r in await db.allOutbox()) r.id: r};
      expect(left.containsKey(pending.id), isFalse, reason: 'a\'s unsent row is gone');
      expect(left[sent.id]!.status, OutboxStatus.synced, reason: 'what was already sent stays as history');
      expect(left.containsKey(failed.id), isTrue, reason: 'b did not withdraw');
      expect(left.containsKey(others.id), isTrue);
    });

    test('deleting a visit deletes its outbox row', () async {
      final s = await seed('a');
      await queue(s);
      final visitId = (await db.getVisitsForPatient(s.patientId)).single.id!;
      await db.deleteVisit(visitId);
      expect(await db.allOutbox(), isEmpty);
    });

    test('deleting a patient deletes all their outbox rows, and only theirs', () async {
      final a = await seed('a');
      final b = await seed('b');
      await queue(a);
      final keep = await queue(b);
      await db.deletePatient(a.patientId);
      expect((await db.allOutbox()).map((r) => r.id), [keep.id]);
    });

    test('Delete all data empties the outbox too', () async {
      await queue(await seed('a'));
      await queue(await seed('b'));
      await db.wipeAllData();
      expect(await db.allOutbox(), isEmpty);
      expect(await db.outboxCounts(), {'pending': 0, 'synced': 0, 'failed': 0});
    });
  });

  test('syncSourceForImage joins patient, visit and result (and is null for a stranger)', () async {
    final s = await seed('a');
    final src = (await db.syncSourceForImage(s.imageId))!;
    expect(src['patient_id'], s.patientId);
    expect(src['age'], 50);
    expect(src['visit_date'], '2026-10-18');
    expect(src['eye_side'], 'L');
    expect(src['prediction'], 'No DR');
    expect(await db.syncSourceForImage(99999), isNull);
  });
}

/// A Random whose nextInt returns scripted values (clamped into range), for predictable ids.
class _Scripted implements Random {
  _Scripted(this._next);
  final int Function() _next;

  @override
  int nextInt(int max) => _next() % max;
  @override
  bool nextBool() => false;
  @override
  double nextDouble() => 0.5;
}
