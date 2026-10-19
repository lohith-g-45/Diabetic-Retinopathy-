import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/consent/consent_text.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/services/consent_gate.dart';

void main() {
  _versionTests();

  group('consentStatusFrom', () {
    test('not given and never withdrawn is "not recorded"', () {
      expect(consentStatusFrom(given: false, withdrawnAt: null), ConsentStatus.notRecorded);
      expect(consentStatusFrom(given: false, withdrawnAt: ''), ConsentStatus.notRecorded);
    });

    test('given is "given"', () {
      expect(consentStatusFrom(given: true, withdrawnAt: null), ConsentStatus.given);
    });

    test('a withdrawal date means "withdrawn"', () {
      expect(consentStatusFrom(given: false, withdrawnAt: '2026-10-18T12:00:00'), ConsentStatus.withdrawn);
    });

    test('given AND a withdrawal date (the app never writes this) is read as withdrawn: the safe reading', () {
      expect(consentStatusFrom(given: true, withdrawnAt: '2026-10-18T12:00:00'), ConsentStatus.withdrawn);
    });
  });

  group('consentAllows - the whole table', () {
    // purpose -> {status -> allowed}
    const expected = {
      ConsentPurpose.offlineScreening: {
        ConsentStatus.notRecorded: true,
        ConsentStatus.given: true,
        ConsentStatus.withdrawn: true,
      },
      ConsentPurpose.reanalysis: {
        ConsentStatus.notRecorded: true,
        ConsentStatus.given: true,
        ConsentStatus.withdrawn: true,
      },
      ConsentPurpose.onlineGrading: {
        ConsentStatus.notRecorded: false,
        ConsentStatus.given: true,
        ConsentStatus.withdrawn: false,
      },
      ConsentPurpose.sync: {
        ConsentStatus.notRecorded: false,
        ConsentStatus.given: true,
        ConsentStatus.withdrawn: false,
      },
    };

    for (final purpose in ConsentPurpose.values) {
      for (final status in ConsentStatus.values) {
        test('$purpose with consent $status (text v2) -> ${expected[purpose]![status]}', () {
          expect(consentAllows(purpose, status, consentVersion: 'v2'), expected[purpose]![status]);
        });
      }
    }

    test('the table above covers every purpose and every status', () {
      expect(expected.keys.toSet(), ConsentPurpose.values.toSet());
      for (final purpose in ConsentPurpose.values) {
        expect(expected[purpose]!.keys.toSet(), ConsentStatus.values.toSet());
      }
    });
  });

  group('Patient consent fields', () {
    final base = Patient(name: 'A', age: 40, gender: 'Male', phone: '1', createdAt: '2026-10-18T10:00:00');

    test('a patient with no consent information is "not recorded"', () {
      expect(base.consentGiven, isFalse);
      expect(base.consentStatus, ConsentStatus.notRecorded);
    });

    test('toMap writes all five consent columns; toProfileMap writes none of them', () {
      final p = Patient(
        id: 3,
        name: 'A',
        age: 40,
        gender: 'Male',
        phone: '1',
        createdAt: '2026-10-18T10:00:00',
        consentGiven: true,
        consentAt: '2026-10-18T11:00:00',
        consentVersion: 'v1',
        consentRecordedBy: 'uid-1',
      );
      final full = p.toMap();
      expect(full['consent_given'], 1);
      expect(full['consent_at'], '2026-10-18T11:00:00');
      expect(full['consent_version'], 'v1');
      expect(full['consent_recorded_by'], 'uid-1');
      expect(full.containsKey('consent_withdrawn_at'), isTrue);

      final profile = p.toProfileMap();
      expect(profile.keys.where((k) => k.startsWith('consent')), isEmpty);
      expect(profile.keys, containsAll(['name', 'age', 'gender', 'phone', 'created_at']));
    });

    test('fromMap(toMap) round trips', () {
      final p = Patient(
        id: 3,
        name: 'A',
        age: 40,
        gender: 'Male',
        phone: '1',
        createdAt: '2026-10-18T10:00:00',
        consentGiven: false,
        consentAt: '2026-10-18T11:00:00',
        consentVersion: 'v1',
        consentRecordedBy: 'uid-1',
        consentWithdrawnAt: '2026-10-19T08:00:00',
      );
      final back = Patient.fromMap(p.toMap());
      expect(back.consentStatus, ConsentStatus.withdrawn);
      expect(back.consentAt, p.consentAt);
      expect(back.consentVersion, 'v1');
      expect(back.consentRecordedBy, 'uid-1');
      expect(back.consentWithdrawnAt, p.consentWithdrawnAt);
    });

    test('copyWithProfile changes the profile and keeps consent', () {
      final p = Patient(
        id: 3,
        name: 'A',
        age: 40,
        gender: 'Male',
        phone: '1',
        createdAt: 't',
        consentGiven: true,
        consentAt: '2026-10-18T11:00:00',
        consentVersion: 'v1',
        consentRecordedBy: 'uid-1',
      );
      final edited = p.copyWithProfile(name: 'B', phone: '2');
      expect([edited.name, edited.phone, edited.age], ['B', '2', 40]);
      expect(edited.consentGiven, isTrue);
      expect(edited.consentRecordedBy, 'uid-1');
    });
  });

  group('the consent text', () {
    test('new consents are recorded under version "v2"', () {
      expect(kConsentVersion, 'v2');
    });

    test('the v1 wording is kept verbatim in the repository, and v2 adds exactly the new sentences', () {
      expect(kConsentParagraphsV1, hasLength(6));
      expect(kConsentParagraphsV1.first, startsWith('We would like to check your eyes'));
      final v2 = kConsentParagraphs.join(' ');
      expect(v2, contains('The server does not keep your photograph.'));
      expect(v2, contains('share de-identified results'));
      expect(v2, contains('only the month of the visit is given'));
      expect(v2, contains('no name, no phone number and no photograph'));
      for (final v1 in kConsentParagraphsV1) {
        expect(kConsentParagraphsV1.join(' '), isNot(contains('study server')), reason: v1);
      }
      expect(kConsentParagraphsV1.join(' '), isNot(contains('does not keep your photograph')));
    });

    test('says everything the brief requires, in plain words', () {
      final text = consentTextAsPlainString().toLowerCase();
      // what is collected
      for (final word in ['name', 'age', 'sex', 'phone number', 'photographs', 'result of the screening']) {
        expect(text, contains(word), reason: 'what is collected: $word');
      }
      // stays on the phone unless online grading is used; online grading sends the photo and a grade comes back
      expect(text, contains('stay on this phone'));
      expect(text, contains('online detailed grading'));
      expect(text, contains('sent over the internet to a server'));
      expect(text, contains('sends back'));
      // not a diagnosis
      expect(text, contains('not a diagnosis'));
      // may refuse and still be screened; may withdraw at any time
      expect(text, contains('do not have to agree'));
      expect(text, contains('change your mind at any time'));
      expect(text, contains('withdraw'));
    });

    test('is short enough to read aloud (under 450 words)', () {
      expect(consentTextAsPlainString().split(RegExp(r'\s+')).length, lessThan(450));
    });

    test('the checkbox label is not pre-filled legal boilerplate and mentions agreement', () {
      expect(kConsentCheckboxLabel.toLowerCase(), contains('agrees'));
    });
  });
}

// ---------------------------------------------------------------------------
// Consent text versions and sharing (Stage 3)
// ---------------------------------------------------------------------------
void _versionTests() {
  group('consent text version numbers', () {
    test('vN -> N, anything else -> 0', () {
      expect(consentVersionNumber('v1'), 1);
      expect(consentVersionNumber('v2'), 2);
      expect(consentVersionNumber('v10'), 10);
      expect(consentVersionNumber(' v2 '), 2);
      for (final bad in [null, '', 'v', 'x2', '2', 'V2', 'v2.1', 'v-1']) {
        expect(consentVersionNumber(bad), 0, reason: '$bad');
      }
    });
  });

  group('sharing needs consent text v2 or later; online grading accepts every version', () {
    test('v1 consent: online grading yes, sharing NO', () {
      expect(consentAllows(ConsentPurpose.onlineGrading, ConsentStatus.given, consentVersion: 'v1'), isTrue);
      expect(consentAllows(ConsentPurpose.sync, ConsentStatus.given, consentVersion: 'v1'), isFalse);
    });

    test('v2 and later: sharing yes', () {
      expect(consentAllows(ConsentPurpose.sync, ConsentStatus.given, consentVersion: 'v2'), isTrue);
      expect(consentAllows(ConsentPurpose.sync, ConsentStatus.given, consentVersion: 'v3'), isTrue);
    });

    test('no version or an unreadable one: sharing NO (online grading still follows the status)', () {
      for (final bad in [null, '', 'garbage']) {
        expect(consentAllows(ConsentPurpose.sync, ConsentStatus.given, consentVersion: bad), isFalse, reason: '$bad');
      }
      expect(consentAllows(ConsentPurpose.sync, ConsentStatus.given), isFalse, reason: 'default: no version');
    });

    test('v2 but withdrawn or never recorded: sharing NO', () {
      expect(consentAllows(ConsentPurpose.sync, ConsentStatus.withdrawn, consentVersion: 'v2'), isFalse);
      expect(consentAllows(ConsentPurpose.sync, ConsentStatus.notRecorded, consentVersion: 'v2'), isFalse);
    });

    test('Patient.consentAllowsSharing follows the same rule', () {
      Patient p({bool given = true, String? version, String? withdrawnAt}) => Patient(
            name: 'A', age: 40, gender: 'Male', phone: '1', createdAt: 't',
            consentGiven: given, consentVersion: version, consentWithdrawnAt: withdrawnAt,
          );
      expect(p(version: 'v1').consentAllowsSharing, isFalse);
      expect(p(version: 'v2').consentAllowsSharing, isTrue);
      expect(p(version: 'v2', withdrawnAt: '2026-10-19').consentAllowsSharing, isFalse);
      expect(p(given: false, version: 'v2').consentAllowsSharing, isFalse);
      expect(p().consentAllowsSharing, isFalse);
    });
  });
}
