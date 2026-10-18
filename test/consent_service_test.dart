import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/consent/consent_text.dart';
import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/services/consent_gate.dart';
import 'package:dr_screening_app/services/consent_service.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late DateTime now;
  String? uid;

  late int patientId;
  late int imageId;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_consent_service_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    now = DateTime(2026, 10, 18, 12, 0, 0);
    uid = 'firebase-uid-123';
    final db = DatabaseHelper.instance;
    patientId = await db.insertPatient(
      Patient(name: 'Test Patient', age: 50, gender: 'Female', phone: '9000000000', createdAt: '2026-10-18T10:00:00'),
    );
    final visitId = await db.insertVisit(Visit(patientId: patientId, visitDate: '2026-10-18', eyeSide: 'L'));
    imageId = await db.insertImage(
      ImageRecord(visitId: visitId, localFilePath: '/x/y.jpg', source: 'uploaded', timestamp: '2026-10-18T10:01:00'),
    );
    await db.insertDiagnosis(
      Diagnosis(imageId: imageId, prediction: 'No DR', confidence: 0.9, modelVersion: 'mobilenetv2-aptos-v1'),
    );
  });

  tearDown(() async {
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  ConsentService service() => ConsentService(currentUid: () => uid, clock: () => now);

  Future<Patient> patient() async => (await DatabaseHelper.instance.getPatient(patientId))!;

  Future<int> count(String table) async {
    final db = await DatabaseHelper.instance.database;
    return (await db.rawQuery('SELECT COUNT(*) AS c FROM $table')).single['c'] as int;
  }

  group('record', () {
    test('stores given, the date, the text version and the signed-in uid', () async {
      await service().record(patientId);

      final p = await patient();
      expect(p.consentGiven, isTrue);
      expect(p.consentStatus, ConsentStatus.given);
      expect(p.consentAt, now.toIso8601String());
      expect(p.consentVersion, kConsentVersion);
      expect(p.consentRecordedBy, 'firebase-uid-123');
      expect(p.consentWithdrawnAt, isNull);
    });

    test('refuses when nobody is signed in (null, empty, blank): nothing is written', () async {
      for (final missing in <String?>[null, '', '   ']) {
        uid = missing;
        await expectLater(service().record(patientId), throwsA(isA<NoSignedInUserException>()), reason: 'uid=$missing');
        final p = await patient();
        expect(p.consentGiven, isFalse, reason: 'uid=$missing');
        expect(p.consentAt, isNull);
        expect(p.consentVersion, isNull);
        expect(p.consentRecordedBy, isNull, reason: 'never an empty or fake value');
      }
    });

    test('newConsentRecord (used for a brand-new patient) refuses the same way', () {
      uid = null;
      expect(() => service().newConsentRecord(), throwsA(isA<NoSignedInUserException>()));
      uid = 'u';
      final r = service().newConsentRecord();
      expect(r.recordedBy, 'u');
      expect(r.version, kConsentVersion);
      expect(r.at, now.toIso8601String());
    });

    test('with the real Firebase lookup in a test (Firebase not started) it is "no user", not a crash', () async {
      final real = ConsentService(clock: () => now); // default uid source
      await expectLater(real.record(patientId), throwsA(isA<NoSignedInUserException>()));
      expect((await patient()).consentGiven, isFalse);
    });

    test('the database layer itself also refuses an empty uid or version', () async {
      await expectLater(
        DatabaseHelper.instance.setPatientConsent(patientId, at: 'x', version: 'v1', recordedBy: ''),
        throwsArgumentError,
      );
      await expectLater(
        DatabaseHelper.instance.setPatientConsent(patientId, at: 'x', version: '  ', recordedBy: 'u'),
        throwsArgumentError,
      );
      expect((await patient()).consentGiven, isFalse);
    });

    test('an unknown patient is an error, not a silent success', () async {
      await expectLater(service().record(9999), throwsStateError);
    });
  });

  group('withdraw', () {
    test('turns consent off, records the date, keeps the earlier consent as history and ALL data', () async {
      await service().record(patientId);
      final before = {for (final t in ['patients', 'visits', 'images', 'diagnoses']) t: await count(t)};

      now = DateTime(2026, 10, 20, 9, 30, 0);
      await service().withdraw(patientId);

      final p = await patient();
      expect(p.consentGiven, isFalse);
      expect(p.consentStatus, ConsentStatus.withdrawn);
      expect(p.consentWithdrawnAt, now.toIso8601String());
      expect(p.consentAt, DateTime(2026, 10, 18, 12).toIso8601String(), reason: 'when it was given is kept');
      expect(p.consentRecordedBy, 'firebase-uid-123');

      // nothing was deleted: withdrawal only stops sending data out
      for (final t in before.keys) {
        expect(await count(t), before[t], reason: t);
      }
      final d = await DatabaseHelper.instance.getDiagnosisForImage(imageId);
      expect(d!.prediction, 'No DR');
    });

    test('works for a patient who never consented too (it is just recorded as withdrawn)', () async {
      await service().withdraw(patientId);
      expect((await patient()).consentStatus, ConsentStatus.withdrawn);
    });

    test('withdrawing does not need a signed-in user', () async {
      await service().record(patientId);
      uid = null;
      await service().withdraw(patientId);
      expect((await patient()).consentStatus, ConsentStatus.withdrawn);
    });
  });

  group('re-consent after withdrawal', () {
    test('is allowed and creates a new date, clears the withdrawal and replaces the uid', () async {
      await service().record(patientId);
      now = DateTime(2026, 10, 20, 9, 30);
      await service().withdraw(patientId);

      now = DateTime(2026, 11, 2, 15, 45);
      uid = 'second-doctor-uid';
      await service().record(patientId);

      final p = await patient();
      expect(p.consentStatus, ConsentStatus.given);
      expect(p.consentAt, now.toIso8601String());
      expect(p.consentRecordedBy, 'second-doctor-uid');
      expect(p.consentWithdrawnAt, isNull);
    });

    test('a new text version is stored when the wording has changed', () async {
      await service().record(patientId);
      await DatabaseHelper.instance.withdrawPatientConsent(patientId, at: 'w');
      await DatabaseHelper.instance.setPatientConsent(patientId, at: 'later', version: 'v2', recordedBy: 'u');
      final p = await patient();
      expect(p.consentVersion, 'v2');
      expect(p.consentAt, 'later');
    });
  });

  group('editing a patient never changes consent', () {
    test('updatePatient writes only the profile columns', () async {
      await service().record(patientId);
      final given = await patient();

      // an edit built from a STALE copy (no consent info) must not wipe the stored consent
      final staleEdit = Patient(
        id: patientId,
        name: 'Renamed Patient',
        age: 51,
        gender: 'Female',
        phone: '9111111111',
        createdAt: given.createdAt,
      );
      await DatabaseHelper.instance.updatePatient(staleEdit);

      final p = await patient();
      expect(p.name, 'Renamed Patient');
      expect(p.age, 51);
      expect(p.phone, '9111111111');
      expect(p.consentGiven, isTrue, reason: 'an edit must not reset consent');
      expect(p.consentRecordedBy, 'firebase-uid-123');
      expect(p.consentAt, given.consentAt);
    });
  });

  group('lookup image -> visit -> patient', () {
    test('finds the patient and their status', () async {
      expect((await DatabaseHelper.instance.getPatientForImage(imageId))!.id, patientId);
      expect(await service().statusForImage(imageId), ConsentStatus.notRecorded);
      await service().record(patientId);
      expect(await service().statusForImage(imageId), ConsentStatus.given);
      await service().withdraw(patientId);
      expect(await service().statusForImage(imageId), ConsentStatus.withdrawn);
    });

    test('an unknown image has no patient', () async {
      expect(await DatabaseHelper.instance.getPatientForImage(424242), isNull);
      expect(await service().statusForImage(424242), isNull);
    });

    test('each patient has their own consent', () async {
      final other = await DatabaseHelper.instance.insertPatient(
        Patient(name: 'Other', age: 30, gender: 'Male', phone: '1', createdAt: 't'),
      );
      await service().record(patientId);
      expect((await DatabaseHelper.instance.getPatient(other))!.consentStatus, ConsentStatus.notRecorded);
    });
  });
}
