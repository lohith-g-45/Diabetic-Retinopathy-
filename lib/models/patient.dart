import '../services/consent_gate.dart';

class Patient {
  final int? id;
  final String name;
  final int age;
  final String gender;
  final String phone;
  final String createdAt;

  // Consent (database schema v3). Patients that existed before consent was
  // introduced have consentGiven == false and no dates.
  final bool consentGiven;

  /// When consent was last recorded (ISO-8601), or null.
  final String? consentAt;

  /// Which consent text the patient was shown (see consent_text.dart), or null.
  final String? consentVersion;

  /// Firebase uid of the signed-in doctor who recorded it, or null.
  final String? consentRecordedBy;

  /// When consent was withdrawn (ISO-8601), or null if it never was or was re-recorded.
  final String? consentWithdrawnAt;

  Patient({
    this.id,
    required this.name,
    required this.age,
    required this.gender,
    required this.phone,
    required this.createdAt,
    this.consentGiven = false,
    this.consentAt,
    this.consentVersion,
    this.consentRecordedBy,
    this.consentWithdrawnAt,
  });

  ConsentStatus get consentStatus => consentStatusFrom(given: consentGiven, withdrawnAt: consentWithdrawnAt);

  /// Whether this patient's consent covers sharing de-identified results: given, not
  /// withdrawn, and recorded under consent text v2 or later. (v1 consents are valid for
  /// online grading only.)
  bool get consentAllowsSharing =>
      consentAllows(ConsentPurpose.sync, consentStatus, consentVersion: consentVersion);

  /// Every column, for inserting a new patient.
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      ...toProfileMap(),
      'consent_given': consentGiven ? 1 : 0,
      'consent_at': consentAt,
      'consent_version': consentVersion,
      'consent_recorded_by': consentRecordedBy,
      'consent_withdrawn_at': consentWithdrawnAt,
    };
  }

  /// Only the profile columns. Used when EDITING a patient, so that an edit can
  /// never change, reset or wipe the consent columns.
  Map<String, dynamic> toProfileMap() {
    return {
      'name': name,
      'age': age,
      'gender': gender,
      'phone': phone,
      'created_at': createdAt,
    };
  }

  factory Patient.fromMap(Map<String, dynamic> map) {
    return Patient(
      id: map['id'] as int?,
      name: map['name'] as String,
      age: map['age'] as int,
      gender: map['gender'] as String,
      phone: map['phone'] as String,
      createdAt: map['created_at'] as String,
      consentGiven: (map['consent_given'] as int? ?? 0) == 1,
      consentAt: map['consent_at'] as String?,
      consentVersion: map['consent_version'] as String?,
      consentRecordedBy: map['consent_recorded_by'] as String?,
      consentWithdrawnAt: map['consent_withdrawn_at'] as String?,
    );
  }

  /// A copy with new profile fields; the consent fields are carried over unchanged.
  Patient copyWithProfile({String? name, int? age, String? gender, String? phone}) {
    return Patient(
      id: id,
      name: name ?? this.name,
      age: age ?? this.age,
      gender: gender ?? this.gender,
      phone: phone ?? this.phone,
      createdAt: createdAt,
      consentGiven: consentGiven,
      consentAt: consentAt,
      consentVersion: consentVersion,
      consentRecordedBy: consentRecordedBy,
      consentWithdrawnAt: consentWithdrawnAt,
    );
  }
}
