/// Pure rules for patient consent. No database, no Flutter.
///
/// Every feature that sends a patient's data off the phone must ask
/// [consentAllows] first. On-device screening never needs consent.
library;

import '../consent/consent_text.dart' show consentVersionNumber, kSyncMinConsentVersion;

enum ConsentStatus {
  /// No consent has ever been recorded (all patients created before consent
  /// existed, and patients saved "without consent").
  notRecorded,

  /// Consent is currently given.
  given,

  /// Consent was given once and has since been withdrawn.
  withdrawn,
}

enum ConsentPurpose {
  /// Taking a photo and analysing it on the phone.
  offlineScreening,

  /// "Analyse again": the same on-device analysis, later.
  reanalysis,

  /// Uploading the photo for the detailed online grade.
  onlineGrading,

  /// Sharing de-identified results with the study server. Needs consent text v2 or later.
  sync,
}

/// Derives the status from the stored columns. A withdrawal date always wins:
/// if both "given" and a withdrawal date are present (the app never writes
/// that), the safe reading is "withdrawn".
ConsentStatus consentStatusFrom({required bool given, required String? withdrawnAt}) {
  if (withdrawnAt != null && withdrawnAt.isNotEmpty) return ConsentStatus.withdrawn;
  return given ? ConsentStatus.given : ConsentStatus.notRecorded;
}

/// Whether [purpose] may go ahead for a patient whose consent is [status].
///
/// [consentVersion] is the text version stored with the consent (for example 'v2').
/// Online grading is covered by every version (a v1 consent stays valid for it).
/// Sharing de-identified results ([ConsentPurpose.sync]) additionally needs a
/// version whose text says so: v2 or later (kSyncMinConsentVersion); with no
/// version, or an unreadable one, it is refused.
bool consentAllows(ConsentPurpose purpose, ConsentStatus status, {String? consentVersion}) {
  switch (purpose) {
    case ConsentPurpose.offlineScreening:
    case ConsentPurpose.reanalysis:
      return true; // nothing leaves the phone
    case ConsentPurpose.onlineGrading:
      return status == ConsentStatus.given;
    case ConsentPurpose.sync:
      return status == ConsentStatus.given && consentVersionNumber(consentVersion) >= kSyncMinConsentVersion;
  }
}
