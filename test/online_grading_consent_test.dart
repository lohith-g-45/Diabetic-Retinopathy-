import 'dart:async';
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
import 'package:dr_screening_app/services/consent_service.dart';
import 'package:dr_screening_app/services/dr_inference_service.dart';
import 'package:dr_screening_app/services/online_grading_client.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';
import 'package:dr_screening_app/services/upload_copy_builder.dart';
import 'package:dr_screening_app/services/visit_save_service.dart';

import 'support/fake_grading_server.dart';

typedef Seeded = ({int patientId, int imageId, String path});

/// The consent gate at the SERVICE layer (image -> visit -> patient), against a
/// real database and a local fake server: "nothing was sent" means the fake
/// server saw zero requests.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late FakeServer server;
  late ConsentService consent;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_online_consent_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    server = await FakeServer.start();
    consent = ConsentService(currentUid: () => 'doctor-uid');
  });

  tearDown(() async {
    await server.stop();
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  /// A patient (optionally with consent), a visit, a real photo, an image row and an OFFLINE result.
  Future<Seeded> seed({bool consented = false, String name = 'photo'}) async {
    final db = DatabaseHelper.instance;
    final patientId = await db.insertPatient(
      Patient(name: 'Patient $name', age: 50, gender: 'Female', phone: '9000000000', createdAt: '2026-10-18T10:00:00'),
    );
    if (consented) await consent.record(patientId);
    final visitId = await db.insertVisit(Visit(patientId: patientId, visitDate: '2026-10-18', eyeSide: 'L'));
    final image = img.Image(width: 320, height: 240);
    for (var y = 0; y < 240; y += 4) {
      for (var x = 0; x < 320; x++) {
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
    return (patientId: patientId, imageId: imageId, path: path);
  }

  /// A service using the REAL consent lookup (no injected consent).
  OnlineGradingService makeService({Future<UploadCopyResult> Function(String)? builder, Future<ConsentStatus?> Function(int)? lookup}) {
    return OnlineGradingService(
      client: OnlineGradingClient(baseUrl: server.baseUrl, apiKey: fakeApiKey),
      copyBuilder: builder,
      connectivityHint: ConnectivityHint(lookup: (_) async => [InternetAddress.loopbackIPv4]),
      consentLookup: lookup,
    );
  }

  Future<Diagnosis> diagnosisOf(int imageId) async => (await DatabaseHelper.instance.getDiagnosisForImage(imageId))!;

  void expectOfflineUntouched(Diagnosis d) {
    expect(d.prediction, 'Referable DR');
    expect(d.confidence, 0.91);
    expect(d.hasOnlineGrade, isFalse);
  }

  group('nothing is uploaded without consent', () {
    test('a patient who never consented: switch ON, nothing sent, plain "consent required" state', () async {
      final s = await seed();
      final svc = makeService();
      await svc.setEnabled(true);

      await svc.enqueue(s.imageId, s.path);

      expect(server.requests, isEmpty, reason: 'nothing may leave the phone');
      final st = svc.currentState(s.imageId);
      expect(st.phase, OnlineGradingPhase.failed, reason: 'not silent: the card has a state to show');
      expect(st.failure, OnlineFailure.consentRequired);
      expectOfflineUntouched(await diagnosisOf(s.imageId));
    });

    test('an explicit "Grade online" / gradeNow is blocked the same way', () async {
      final s = await seed();
      final svc = makeService();
      await svc.gradeNow(s.imageId, s.path);
      expect(server.requests, isEmpty);
      expect(svc.currentState(s.imageId).failure, OnlineFailure.consentRequired);
    });

    test('a patient whose consent was withdrawn is blocked', () async {
      final s = await seed(consented: true);
      await consent.withdraw(s.patientId);
      final svc = makeService();
      await svc.setEnabled(true);

      await svc.enqueue(s.imageId, s.path);

      expect(server.requests, isEmpty);
      expect(svc.currentState(s.imageId).failure, OnlineFailure.consentRequired);
    });

    test('an image whose visit/patient is gone is blocked, not graded', () async {
      final svc = makeService();
      await svc.gradeNow(424242, '/nowhere.jpg');
      expect(server.requests, isEmpty);
      expect(svc.currentState(424242).failure, OnlineFailure.consentRequired);
    });

    test('if consent cannot be read (database error) nothing is sent and the state says so', () async {
      final s = await seed(consented: true);
      final svc = makeService(lookup: (_) async => throw StateError('database is locked'));
      await svc.gradeNow(s.imageId, s.path);
      expect(server.requests, isEmpty);
      expect(svc.currentState(s.imageId).failure, OnlineFailure.consentCheckFailed);
    });
  });

  group('with consent it works as before', () {
    test('a consenting patient is graded and the result is saved', () async {
      final s = await seed(consented: true);
      final svc = makeService();
      await svc.setEnabled(true);

      await svc.enqueue(s.imageId, s.path);

      expect(server.requests, hasLength(1));
      final d = await diagnosisOf(s.imageId);
      expect(d.hasOnlineGrade, isTrue);
      expect(d.detailedGrade, 'Moderate');
      expect(d.prediction, 'Referable DR');
      expect(svc.currentState(s.imageId).phase, OnlineGradingPhase.done);
    });

    test('re-consent after a withdrawal makes grading possible again', () async {
      final s = await seed(consented: true);
      await consent.withdraw(s.patientId);
      final svc = makeService();

      await svc.gradeNow(s.imageId, s.path);
      expect(server.requests, isEmpty);
      expect(svc.currentState(s.imageId).failure, OnlineFailure.consentRequired);

      await consent.record(s.patientId); // re-consent
      await svc.gradeNow(s.imageId, s.path); // the explicit retry
      expect(server.requests, hasLength(1));
      expect((await diagnosisOf(s.imageId)).hasOnlineGrade, isTrue);
    });
  });

  group('withdrawal takes effect immediately', () {
    test('withdrawn while the grading was waiting in the queue: it is not sent', () async {
      final first = await seed(consented: true, name: 'first');
      final second = await seed(consented: true, name: 'second');
      final hold = Completer<void>();
      final svc = makeService(
        builder: (path) async {
          if (path == first.path) await hold.future; // keeps the queue busy
          return UploadCopyBuilder.build(path);
        },
      );

      final a = svc.gradeNow(first.imageId, first.path);
      final b = svc.gradeNow(second.imageId, second.path); // queued behind the first
      await consent.withdraw(second.patientId); // withdrawn while waiting
      hold.complete();
      await Future.wait([a, b]);

      expect(server.requests, hasLength(1), reason: 'only the first patient\'s photo was sent');
      expect((await diagnosisOf(first.imageId)).hasOnlineGrade, isTrue);
      expect(svc.currentState(second.imageId).failure, OnlineFailure.consentRequired);
      expect((await diagnosisOf(second.imageId)).hasOnlineGrade, isFalse);
    });

    test('withdrawn while the upload copy is being built: it is not sent', () async {
      final s = await seed(consented: true);
      final svc = makeService(
        builder: (path) async {
          final copy = await UploadCopyBuilder.build(path);
          await consent.withdraw(s.patientId); // the doctor withdrew during the build
          return copy;
        },
      );

      await svc.gradeNow(s.imageId, s.path);

      expect(server.requests, isEmpty);
      expect(svc.currentState(s.imageId).failure, OnlineFailure.consentRequired);
    });

    test('withdrawn while the upload is in flight: the answer is not stored or shown', () async {
      final s = await seed(consented: true);
      server.handler = (req, res) async {
        await consent.withdraw(s.patientId); // withdrawn while the server is working
        server.replyGood();
        await server.handler(req, res);
      };
      final svc = makeService();

      await svc.gradeNow(s.imageId, s.path);

      expect(server.requests, hasLength(1), reason: 'the photo had already left; it cannot be recalled');
      expect((await diagnosisOf(s.imageId)).hasOnlineGrade, isFalse, reason: 'but the result is discarded');
      expect(svc.currentState(s.imageId).failure, OnlineFailure.consentRequired);
    });
  });

  group('willGradeImage (decides whether a freshly saved photo is queued)', () {
    test('needs the switch, a key AND consent', () async {
      final s = await seed(consented: true);
      final svc = makeService();
      expect(await svc.willGradeImage(s.imageId), isFalse, reason: 'switch is off');
      await svc.setEnabled(true);
      expect(await svc.willGradeImage(s.imageId), isTrue);

      await consent.withdraw(s.patientId);
      expect(await svc.willGradeImage(s.imageId), isFalse);
    });

    test('is false (not an exception) when consent cannot be read', () async {
      final s = await seed(consented: true);
      final svc = makeService(lookup: (_) async => throw StateError('x'));
      await svc.setEnabled(true);
      expect(await svc.willGradeImage(s.imageId), isFalse);
    });
  });

  group('offline screening and "Analyse again" are never blocked', () {
    late Directory photos;

    setUp(() => photos = Directory(p.join(tmp.path, 'retina_images')));

    VisitSaveService saver(OnlineGradingService online) => VisitSaveService(
          copyPhoto: (source) => copyPhotoInto(photos, source),
          pickerCleaner: PickerCacheCleaner(cacheRoots: () async => []),
          predict: (_) async => DrPrediction(label: 'Referable DR', confidence: 0.91),
          // the same wiring the app uses: only start online grading when the gate allows it
          startOnlineGrading: (imageId, path) async {
            if (!await online.willGradeImage(imageId)) return false;
            unawaited(online.enqueue(imageId, path));
            return true;
          },
        );

    Future<File> pickedPhoto() async {
      final f = File(p.join(tmp.path, 'picked.png'));
      await f.writeAsBytes(img.encodePng(img.Image(width: 64, height: 64)));
      return f;
    }

    test('a patient without consent: the visit is saved and analysed on the phone, nothing goes online', () async {
      final patientId = await DatabaseHelper.instance.insertPatient(
        Patient(name: 'No Consent', age: 50, gender: 'Male', phone: '1', createdAt: 't'),
      );
      final online = makeService();
      await online.setEnabled(true); // the switch is ON

      final picked = await pickedPhoto();
      final r = await saver(online).save(
        patientId: patientId,
        eyeSide: 'L',
        pickedPath: picked.path,
        source: 'captured',
      );

      expect(r.saved, isTrue);
      expect(r.prediction!.label, 'Referable DR', reason: 'the offline result is there');
      expect(r.onlineGradingStarted, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.requests, isEmpty);

      // and "Analyse again" works for such a patient too
      final again = await saver(online).analyseExisting(r.imageId!, r.photoPath!);
      expect(again.failed, isFalse);
    });

    test('the same save for a consenting patient does start online grading', () async {
      final patientId = await DatabaseHelper.instance.insertPatient(
        Patient(name: 'Consented', age: 50, gender: 'Male', phone: '1', createdAt: 't'),
      );
      await consent.record(patientId);
      final online = makeService();
      await online.setEnabled(true);

      final picked = await pickedPhoto();
      final r = await saver(online).save(patientId: patientId, eyeSide: 'R', pickedPath: picked.path, source: 'captured');

      expect(r.saved, isTrue);
      expect(r.onlineGradingStarted, isTrue);
      for (var i = 0; i < 100 && online.currentState(r.imageId!).phase != OnlineGradingPhase.done; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(server.requests, hasLength(1));
      expect((await diagnosisOf(r.imageId!)).hasOnlineGrade, isTrue);
    });
  });
}
