import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/services/sync_payload.dart';

const _pid = '0123456789abcdef0123456789abcdef';
const _probs = {'No DR': 0.05, 'Mild': 0.1, 'Moderate': 0.6, 'Severe': 0.15, 'Proliferative': 0.1};

Map<String, Object?> _build({
  String pid = _pid,
  int age = 54,
  String gender = 'Female',
  String visitDate = '2026-10-18',
  String eye = 'L',
  bool online = true,
}) {
  final p = buildSyncPayload(
    patientPid: pid,
    age: age,
    gender: gender,
    visitDate: visitDate,
    eyeSide: eye,
    prediction: 'No DR',
    confidence: 0.974,
    modelVersion: 'mobilenetv2-aptos-v1',
    detailedGrade: online ? 'Moderate' : null,
    classProbabilities: online ? _probs : null,
    onlineModelVersion: online ? 'v1-qwk0.80' : null,
  );
  expect(p, isNotNull);
  return p!;
}

void main() {
  group('age band (5-year)', () {
    test('table', () {
      const expected = {
        0: '0-4', 4: '0-4', 5: '5-9', 9: '5-9', 10: '10-14', 17: '15-19', 18: '15-19', 40: '40-44', 44: '40-44',
        45: '45-49', 54: '50-54', 55: '55-59', 64: '60-64', 85: '85-89', 89: '85-89', 90: '90+', 101: '90+', 130: '90+',
      };
      expected.forEach((age, band) => expect(ageBand(age), band, reason: 'age $age'));
    });

    test('impossible ages are refused', () {
      expect(() => ageBand(-1), throwsArgumentError);
      expect(() => ageBand(131), throwsArgumentError);
    });
  });

  test('sex codes', () {
    expect(sexCode('Male'), 'M');
    expect(sexCode('female'), 'F');
    expect(sexCode(' Other '), 'O');
    expect(sexCode(''), 'U');
    expect(sexCode('something else'), 'U');
  });

  group('visit month', () {
    test('keeps year and month only', () {
      expect(visitMonth('2026-10-18'), '2026-10');
      expect(visitMonth('2026-01-02T10:11:12.000'), '2026-01');
      expect(visitMonth('  2026-12-31 '), '2026-12');
    });

    test('anything that is not a date gives null', () {
      for (final bad in ['', 'yesterday', '2026-13-01', '2026-00-10', '18/10/2026', '26-10-18', '2026-1-5']) {
        expect(visitMonth(bad), isNull, reason: bad);
      }
    });
  });

  group('the whitelist (fails if an identifying field is ever added)', () {
    test('the payload has EXACTLY these top-level keys', () {
      final p = _build();
      expect(p.keys.toSet(), {'schema', 'patient_pid', 'age_band', 'sex', 'visit_month', 'eye', 'offline_result', 'online_result'});
      expect(kSyncPayloadKeys, p.keys.toSet(), reason: 'the exported whitelist must match what is built');
    });

    test('nested objects have EXACTLY these keys', () {
      final p = _build();
      expect((p['offline_result']! as Map).keys.toSet(), {'label', 'confidence', 'model'});
      expect((p['online_result']! as Map).keys.toSet(), {'grade', 'probabilities', 'model'});
      expect(((p['online_result']! as Map)['probabilities'] as Map).keys.toSet(), {'No DR', 'Mild', 'Moderate', 'Severe', 'Proliferative'});
      expect(kSyncOfflineKeys, {'label', 'confidence', 'model'});
      expect(kSyncOnlineKeys, {'grade', 'probabilities', 'model'});
    });

    test('no identifying VALUE can appear: the builder only takes coarse forms of age, date and sex', () {
      // These are the real sensitive values a caller could have at hand.
      const name = 'Asha Rao';
      const phone = '9000000001';
      const exactDate = '2026-10-18';
      const path = '/data/user/0/io.github.lohithg45.drscreening/app_flutter/retina_images/visit_123.jpg';
      final text = jsonEncode(_build(visitDate: exactDate));
      for (final secret in [name, 'Asha', 'Rao', phone, exactDate, '2026-10-18', 'retina_images', path, '.jpg', 'notes', 'phone', 'name']) {
        expect(text.toLowerCase(), isNot(contains(secret.toLowerCase())), reason: 'payload must not contain "$secret"');
      }
      expect(text, contains('"2026-10"'));
      expect(text, contains('"50-54"'));
    });

    test('online result is null until it exists', () {
      final p = _build(online: false);
      expect(p['online_result'], isNull);
      expect(isPayloadAllowed(p), isTrue);
    });

    test('a complete payload is allowed', () {
      expect(isPayloadAllowed(_build()), isTrue);
    });

    group('isPayloadAllowed refuses anything extra', () {
      Map<String, Object?> copy() => jsonDecode(jsonEncode(_build())) as Map<String, Object?>;

      for (final extra in ['name', 'phone', 'visit_date', 'image_path', 'photo', 'patient_id', 'image_id', 'notes', 'uid', 'email', 'age']) {
        test('extra top-level key "$extra"', () {
          expect(isPayloadAllowed(copy()..[extra] = 'x'), isFalse);
        });
      }

      test('extra key inside offline_result', () {
        final p = copy();
        (p['offline_result'] as Map)['patient_name'] = 'Asha';
        expect(isPayloadAllowed(p), isFalse);
      });

      test('extra key inside online_result or its probabilities', () {
        final a = copy();
        (a['online_result'] as Map)['file'] = '/x.jpg';
        expect(isPayloadAllowed(a), isFalse);
        final b = copy();
        ((b['online_result'] as Map)['probabilities'] as Map)['Name'] = 0.1;
        expect(isPayloadAllowed(b), isFalse);
      });

      test('a missing key', () {
        for (final key in kSyncPayloadKeys) {
          expect(isPayloadAllowed(copy()..remove(key)), isFalse, reason: 'without $key');
        }
      });

      test('wrong shapes: an exact date, a real name as the pseudonym, a numeric patient id, a long age band', () {
        expect(isPayloadAllowed(copy()..['visit_month'] = '2026-10-18'), isFalse);
        expect(isPayloadAllowed(copy()..['patient_pid'] = 'Asha Rao'), isFalse);
        expect(isPayloadAllowed(copy()..['patient_pid'] = '17'), isFalse);
        expect(isPayloadAllowed(copy()..['patient_pid'] = _pid.toUpperCase()), isFalse);
        expect(isPayloadAllowed(copy()..['age_band'] = '54'), isFalse);
        expect(isPayloadAllowed(copy()..['sex'] = 'Female'), isFalse);
        expect(isPayloadAllowed(copy()..['eye'] = 'left'), isFalse);
        expect(isPayloadAllowed(copy()..['schema'] = 2), isFalse);
      });

      test('not a map at all', () {
        expect(isPayloadAllowed(null), isFalse);
        expect(isPayloadAllowed('x'), isFalse);
        expect(isPayloadAllowed([]), isFalse);
      });
    });
  });

  group('the builder refuses unusable input rather than guessing', () {
    test('bad pseudonym, date, eye, age or confidence give null', () {
      expect(buildSyncPayload(patientPid: 'not-hex', age: 50, gender: 'Male', visitDate: '2026-10-18', eyeSide: 'L', prediction: 'a', confidence: 0.5, modelVersion: 'm'), isNull);
      expect(buildSyncPayload(patientPid: _pid, age: 50, gender: 'Male', visitDate: 'garbage', eyeSide: 'L', prediction: 'a', confidence: 0.5, modelVersion: 'm'), isNull);
      expect(buildSyncPayload(patientPid: _pid, age: 50, gender: 'Male', visitDate: '2026-10-18', eyeSide: 'Left', prediction: 'a', confidence: 0.5, modelVersion: 'm'), isNull);
      expect(buildSyncPayload(patientPid: _pid, age: 500, gender: 'Male', visitDate: '2026-10-18', eyeSide: 'L', prediction: 'a', confidence: 0.5, modelVersion: 'm'), isNull);
      expect(buildSyncPayload(patientPid: _pid, age: 50, gender: 'Male', visitDate: '2026-10-18', eyeSide: 'L', prediction: 'a', confidence: double.nan, modelVersion: 'm'), isNull);
    });

    test('an online result with a missing class is not shared half-way', () {
      final p = buildSyncPayload(
        patientPid: _pid, age: 50, gender: 'Male', visitDate: '2026-10-18', eyeSide: 'L', prediction: 'a', confidence: 0.5, modelVersion: 'm',
        detailedGrade: 'Mild', classProbabilities: {'No DR': 1.0}, onlineModelVersion: 'v',
      );
      expect(p, isNull);
    });
  });
}
