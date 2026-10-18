import 'dart:async';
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
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/services/consent_gate.dart';
import 'package:dr_screening_app/services/online_grading_client.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';
import 'package:dr_screening_app/services/upload_copy_builder.dart';

import 'support/fake_grading_server.dart';

typedef Seeded = ({int visitId, int imageId, String path});

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late FakeServer server;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_online_service_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    server = await FakeServer.start();
  });

  tearDown(() async {
    await server.stop();
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  /// A patient, visit, real image file, image row and an OFFLINE diagnosis row.
  Future<Seeded> seed({String name = 'photo'}) async {
    final db = DatabaseHelper.instance;
    final patientId = await db.insertPatient(
      Patient(name: 'Test Patient', age: 50, gender: 'F', phone: '9000000000', createdAt: '2026-10-18T10:00:00'),
    );
    final visitId = await db.insertVisit(
      Visit(patientId: patientId, visitDate: '2026-10-18', eyeSide: 'L'),
    );
    final image = img.Image(width: 640, height: 480);
    for (var y = 0; y < 480; y += 5) {
      for (var x = 0; x < 640; x++) {
        image.setPixelRgb(x, y, x % 256, y % 256, 120);
      }
    }
    final path = p.join(tmp.path, '$name.png');
    File(path).writeAsBytesSync(img.encodePng(image));
    final imageId = await db.insertImage(
      ImageRecord(visitId: visitId, localFilePath: path, source: 'uploaded', timestamp: '2026-10-18T10:01:00'),
    );
    await db.insertDiagnosis(
      Diagnosis(imageId: imageId, prediction: 'Referable DR', confidence: 0.91, modelVersion: 'mobilenetv2-aptos-v1'),
    );
    return (visitId: visitId, imageId: imageId, path: path);
  }

  OnlineGradingService makeService({
    String key = fakeApiKey,
    Duration? timeout,
    Future<UploadCopyResult> Function(String)? builder,
    ConnectivityHint? hint,
    String? baseUrl,
    DateTime Function()? clock,
    Future<ConsentStatus?> Function(int imageId)? consentLookup,
  }) {
    return OnlineGradingService(
      // these tests are about grading, not consent: the patient has consented
      // unless a test passes its own lookup (consent has its own test file)
      consentLookup: consentLookup ?? (_) async => ConsentStatus.given,
      client: OnlineGradingClient(baseUrl: baseUrl ?? server.baseUrl, apiKey: key, timeout: timeout),
      copyBuilder: builder,
      connectivityHint: hint ?? ConnectivityHint(lookup: (_) async => [InternetAddress.loopbackIPv4]),
      clock: clock,
    );
  }

  Future<Diagnosis> diagnosisOf(int imageId) async => (await DatabaseHelper.instance.getDiagnosisForImage(imageId))!;

  void expectOfflineUntouched(Diagnosis d) {
    expect(d.prediction, 'Referable DR');
    expect(d.confidence, 0.91);
    expect(d.modelVersion, 'mobilenetv2-aptos-v1');
  }

  group('settings', () {
    test('online grading is OFF by default and the switch persists in the database', () async {
      final a = makeService();
      expect(await a.isEnabled(), isFalse);
      await a.setEnabled(true);
      expect(await a.isEnabled(), isTrue);
      // a second service instance (like after an app restart) sees the stored value
      expect(await makeService().isEnabled(), isTrue);
      await a.setEnabled(false);
      expect(await makeService().isEnabled(), isFalse);
    });

    test('the "photo is sent to a server" notice is remembered once acknowledged', () async {
      final a = makeService();
      expect(await a.isNoticeAcknowledged(), isFalse);
      await a.acknowledgeNotice();
      expect(await a.isNoticeAcknowledged(), isTrue);
      expect(await makeService().isNoticeAcknowledged(), isTrue);
      // turning the switch off does not forget it
      await a.setEnabled(false);
      expect(await makeService().isNoticeAcknowledged(), isTrue);
    });

    test('willGrade needs both the switch and a configured key', () async {
      expect(await makeService().willGrade(), isFalse);
      final on = makeService();
      await on.setEnabled(true);
      expect(await on.willGrade(), isTrue);
      expect(await makeService(key: '').willGrade(), isFalse);
    });
  });

  group('after the offline result is saved', () {
    test('enabled: uploads a JPEG copy, saves the result, offline result untouched', () async {
      final s = await seed();
      final svc = makeService();
      await svc.setEnabled(true);

      await svc.enqueue(s.imageId, s.path);

      final d = await diagnosisOf(s.imageId);
      expect(d.hasOnlineGrade, isTrue);
      expect(d.detailedGrade, 'Moderate');
      expect(d.classProbabilities!.keys.toList(), onlineClassNames);
      expect(d.classProbabilities!['Moderate'], 0.6);
      expect(d.onlineModelVersion, 'v1-qwk0.80');
      expectOfflineUntouched(d);

      expect(svc.currentState(s.imageId).phase, OnlineGradingPhase.done);
      expect(svc.currentState(s.imageId).result!.topClass, 'Moderate');

      expect(server.requests, hasLength(1));
      final body = server.requests.single.body;
      // multipart body carries a JPEG (FF D8 FF) and not the original PNG
      final text = latin1.decode(body);
      expect(text, contains('filename="photo.jpg"'));
      expect(text.contains('ÿØÿ'), isTrue);
      expect(text.contains('PNG'), isFalse);
      expect(server.requests.single.headers.value('x-api-key'), fakeApiKey);
    });

    test('the result is saved even though no screen ever watched it', () async {
      final s = await seed();
      final svc = makeService();
      await svc.setEnabled(true);
      // no stateFor(), no listeners: like a screen that was closed right after saving
      unawaited(svc.enqueue(s.imageId, s.path));
      // wait only on the database, not on the service future
      for (var i = 0; i < 100; i++) {
        if ((await diagnosisOf(s.imageId)).hasOnlineGrade) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect((await diagnosisOf(s.imageId)).detailedGrade, 'Moderate');
    });

    test('disabled (the default): nothing is uploaded and nothing changes', () async {
      final s = await seed();
      final svc = makeService();
      await svc.enqueue(s.imageId, s.path);
      expect(server.requests, isEmpty);
      expect(svc.currentState(s.imageId).phase, OnlineGradingPhase.idle);
      final d = await diagnosisOf(s.imageId);
      expect(d.hasOnlineGrade, isFalse);
      expectOfflineUntouched(d);
    });

    test('not configured (no key): reports it, does not crash, uploads nothing', () async {
      final s = await seed();
      final svc = makeService(key: '');
      await svc.setEnabled(true);
      await svc.enqueue(s.imageId, s.path);
      expect(server.requests, isEmpty);
      final st = svc.currentState(s.imageId);
      expect(st.phase, OnlineGradingPhase.failed);
      expect(st.failure, OnlineFailure.notConfigured);
      expectOfflineUntouched(await diagnosisOf(s.imageId));
    });

    test('photo over the size guard: plain "too large" state, nothing uploaded', () async {
      final s = await seed();
      final svc = makeService(
        builder: (_) async => const UploadCopyResult.tooLarge(sourceWidth: 7000, sourceHeight: 5000),
      );
      await svc.setEnabled(true);
      await svc.enqueue(s.imageId, s.path);
      expect(server.requests, isEmpty);
      expect(svc.currentState(s.imageId).failure, OnlineFailure.photoTooLarge);
      expectOfflineUntouched(await diagnosisOf(s.imageId));
    });

    test('missing photo file: unreadable state, nothing uploaded', () async {
      final s = await seed();
      final svc = makeService();
      await svc.setEnabled(true);
      await svc.enqueue(s.imageId, p.join(tmp.path, 'gone.png'));
      expect(server.requests, isEmpty);
      expect(svc.currentState(s.imageId).failure, OnlineFailure.unreadablePhoto);
    });

    test('an unexpected exception inside the pipeline never escapes', () async {
      final s = await seed();
      final svc = makeService(builder: (_) async => throw StateError('boom'));
      await svc.setEnabled(true);
      await svc.enqueue(s.imageId, s.path); // must complete normally
      expect(svc.currentState(s.imageId).phase, OnlineGradingPhase.failed);
      expectOfflineUntouched(await diagnosisOf(s.imageId));
    });
  });

  group('each request outcome becomes a state and leaves the offline result alone', () {
    final cases = <String, ({void Function(FakeServer) arrange, OnlineFailure failure, int? status})>{
      '401': (arrange: (s) => s.replyStatus(401), failure: OnlineFailure.unauthorized, status: null),
      '400': (arrange: (s) => s.replyStatus(400), failure: OnlineFailure.badImage, status: null),
      '413': (arrange: (s) => s.replyStatus(413), failure: OnlineFailure.serverTooLarge, status: null),
      '500': (arrange: (s) => s.replyStatus(500), failure: OnlineFailure.serverError, status: 500),
      '503 (server waking)': (arrange: (s) => s.replyStatus(503), failure: OnlineFailure.serverError, status: 503),
      'garbled 200': (arrange: (s) => s.replyStatus(200, 'not json'), failure: OnlineFailure.serverError, status: 200),
    };
    cases.forEach((name, c) {
      test(name, () async {
        final s = await seed();
        c.arrange(server);
        final svc = makeService();
        await svc.setEnabled(true);
        await svc.enqueue(s.imageId, s.path);
        final st = svc.currentState(s.imageId);
        expect(st.phase, OnlineGradingPhase.failed);
        expect(st.failure, c.failure);
        expect(st.statusCode, c.status);
        expect(server.requests, hasLength(1), reason: 'no automatic retry');
        final d = await diagnosisOf(s.imageId);
        expect(d.hasOnlineGrade, isFalse);
        expectOfflineUntouched(d);
      });
    });

    test('timeout', () async {
      final s = await seed();
      server.handler = (req, res) async {
        await Future<void>.delayed(const Duration(seconds: 3));
      };
      final svc = makeService(timeout: const Duration(milliseconds: 400));
      await svc.setEnabled(true);
      await svc.enqueue(s.imageId, s.path);
      expect(svc.currentState(s.imageId).failure, OnlineFailure.timeout);
      expect(server.requests, hasLength(1));
      expectOfflineUntouched(await diagnosisOf(s.imageId));
    });

    test('no network, and the connectivity hint only colours the message', () async {
      final dead = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadBase = 'http://127.0.0.1:${dead.port}';
      await dead.close(force: true);

      final s = await seed();
      final offlineHint = ConnectivityHint(lookup: (_) async => throw const SocketException('no dns'));
      final svc = makeService(baseUrl: deadBase, hint: offlineHint);
      await svc.setEnabled(true);
      await svc.enqueue(s.imageId, s.path);
      var st = svc.currentState(s.imageId);
      expect(st.failure, OnlineFailure.noNetwork);
      expect(st.deviceLooksOffline, isTrue);

      // the hint says "online" but the request still failed: the request decides
      final onlineHint = ConnectivityHint(lookup: (_) async => [InternetAddress.loopbackIPv4]);
      final svc2 = makeService(baseUrl: deadBase, hint: onlineHint);
      await svc2.gradeNow(s.imageId, s.path);
      st = svc2.currentState(s.imageId);
      expect(st.failure, OnlineFailure.noNetwork);
      expect(st.deviceLooksOffline, isFalse);
    });

    test('a hint saying "offline" does not stop a request that would succeed', () async {
      final s = await seed();
      final svc = makeService(hint: ConnectivityHint(lookup: (_) async => throw const SocketException('no dns')));
      await svc.setEnabled(true);
      await svc.enqueue(s.imageId, s.path);
      expect(svc.currentState(s.imageId).phase, OnlineGradingPhase.done);
      expect((await diagnosisOf(s.imageId)).detailedGrade, 'Moderate');
    });
  });

  group('retry, ordering and deletion', () {
    test('a failed grading is retried only by an explicit call, and then succeeds', () async {
      final s = await seed();
      server.replyStatus(500);
      final svc = makeService();
      await svc.setEnabled(true);
      await svc.enqueue(s.imageId, s.path);
      expect(svc.currentState(s.imageId).failure, OnlineFailure.serverError);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(server.requests, hasLength(1), reason: 'nothing retries on its own');

      server.replyGood();
      await svc.gradeNow(s.imageId, s.path); // the Retry button
      expect(svc.currentState(s.imageId).phase, OnlineGradingPhase.done);
      expect(server.requests, hasLength(2));
      expect((await diagnosisOf(s.imageId)).detailedGrade, 'Moderate');
    });

    test('observable phases: preparing, uploading, done; start time is recorded', () async {
      final s = await seed();
      final fixed = DateTime(2026, 10, 18, 12, 0, 0);
      final svc = makeService(clock: () => fixed);
      await svc.setEnabled(true);
      final seen = <OnlineGradingPhase>[];
      svc.stateFor(s.imageId).addListener(() => seen.add(svc.currentState(s.imageId).phase));
      await svc.enqueue(s.imageId, s.path);
      expect(seen, [OnlineGradingPhase.preparing, OnlineGradingPhase.uploading, OnlineGradingPhase.done]);
      expect(svc.currentState(s.imageId).startedAt, fixed);
    });

    test('gradings run one at a time', () async {
      final a = await seed(name: 'a');
      final b = await seed(name: 'b');
      var active = 0, maxActive = 0;
      server.handler = (req, res) async {
        active++;
        if (active > maxActive) maxActive = active;
        await Future<void>.delayed(const Duration(milliseconds: 300));
        active--;
        res.statusCode = 200;
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(goodGradeBody));
      };
      final svc = makeService();
      await svc.setEnabled(true);
      await Future.wait([svc.enqueue(a.imageId, a.path), svc.enqueue(b.imageId, b.path)]);
      expect(maxActive, 1);
      expect(server.requests, hasLength(2));
      expect((await diagnosisOf(a.imageId)).hasOnlineGrade, isTrue);
      expect((await diagnosisOf(b.imageId)).hasOnlineGrade, isTrue);
    });

    test('visit deleted while the upload is in flight: nothing is re-created, no crash', () async {
      final s = await seed();
      server.handler = (req, res) async {
        await DatabaseHelper.instance.deleteVisit(s.visitId);
        res.statusCode = 200;
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(goodGradeBody));
      };
      final svc = makeService();
      await svc.setEnabled(true);
      await svc.enqueue(s.imageId, s.path);
      expect(await DatabaseHelper.instance.getDiagnosisForImage(s.imageId), isNull);
      expect(svc.currentState(s.imageId).phase, OnlineGradingPhase.idle);
    });
  });
}
