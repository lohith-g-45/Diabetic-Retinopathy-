/// The consent text shown to the patient, and its version.
///
/// NOT LEGAL ADVICE. This wording has not been reviewed by an ethics committee,
/// a lawyer or the institution. It must be reviewed and approved by the
/// institution's ethics committee before the app is used with real patients.
/// See docs/consent_notes.md.
///
/// VERSIONING RULE: whenever any word of the text below changes, change
/// [kConsentVersion] too. The version is stored with every consent that is
/// recorded, so the record shows exactly which wording the patient was shown.
///
/// Version history:
///  * v1 - on-device screening, online detailed grading, withdrawal.
///  * v2 - v1 plus: (a) "The server does not keep your photograph" (confirmed in the
///    server's code, see docs/sync_notes.md) and (b) the sentence about sharing
///    de-identified results with a study server. v1 consents stay valid for online
///    grading; only v2 (or later) consent allows sharing de-identified results.
library;

/// Stored in `patients.consent_version` when consent is recorded. New consents are v2.
const String kConsentVersion = 'v2';

const String kConsentTitle = 'Consent for diabetic eye screening';

/// One entry per paragraph, in the order they are shown (version v2).
const List<String> kConsentParagraphs = [
  'We would like to check your eyes for signs of diabetic retinopathy, an eye '
      'problem that can affect people who have diabetes.',
  'What we record: your name, age, sex and phone number, photographs of the back '
      'of your eye (the retina), and the result of the screening.',
  'Where it is kept: on this phone. Your photographs stay on this phone unless '
      'the doctor uses "online detailed grading". If they do, the photograph is '
      'sent over the internet to a server, which sends back a more detailed '
      'grade. The server does not keep your photograph. Your name and phone '
      'number are not sent with it, and the picture is sent without its camera, '
      'date and location details.',
  'If the doctor turns on "share de-identified results", a copy of the result is '
      'sent to a study server. The copy has no name, no phone number and no '
      'photograph; your age is given only as a range, and only the month of the '
      'visit is given.',
  'This screening is an aid for the doctor. It is not a diagnosis. Only a '
      'doctor can diagnose an eye condition, and a normal result does not rule '
      'out disease.',
  'You do not have to agree. If you do not agree, you can still be screened on '
      'this phone, but your photograph will not be sent to the server.',
  'You can change your mind at any time. Ask the doctor to withdraw your '
      'consent, and online grading and sharing will stop for you. Your existing '
      'records stay on this phone unless you ask the doctor to delete them.',
];

/// The label of the confirmation box the doctor must tick.
const String kConsentCheckboxLabel = 'The patient has been given this information and agrees.';

/// The whole text as one string (title, paragraphs, blank line between).
String consentTextAsPlainString() => '$kConsentTitle\n\n${kConsentParagraphs.join('\n\n')}';

/// The first version whose text covers sharing de-identified results.
const int kSyncMinConsentVersion = 2;

/// 'v2' -> 2. Null, empty or unparseable -> 0 (which never allows sharing).
int consentVersionNumber(String? version) {
  if (version == null) return 0;
  final m = RegExp(r'^v(\d+)$').firstMatch(version.trim());
  return m == null ? 0 : int.parse(m.group(1)!);
}

/// The version-1 paragraphs, verbatim, kept so the repository shows exactly what patients with a
/// v1 consent were shown. Not displayed anywhere. v1 consents remain valid for online grading.
const List<String> kConsentParagraphsV1 = [
  'We would like to check your eyes for signs of diabetic retinopathy, an eye '
      'problem that can affect people who have diabetes.',
  'What we record: your name, age, sex and phone number, photographs of the back '
      'of your eye (the retina), and the result of the screening.',
  'Where it is kept: on this phone. Your photographs stay on this phone unless '
      'the doctor uses "online detailed grading". If they do, the photograph is '
      'sent over the internet to a server, which sends back a more detailed '
      'grade. Your name and phone number are not sent with it, and the picture '
      'is sent without its camera, date and location details.',
  'This screening is an aid for the doctor. It is not a diagnosis. Only a '
      'doctor can diagnose an eye condition, and a normal result does not rule '
      'out disease.',
  'You do not have to agree. If you do not agree, you can still be screened on '
      'this phone, but your photograph will not be sent to the server.',
  'You can change your mind at any time. Ask the doctor to withdraw your '
      'consent, and online grading will stop for you. Your existing records stay '
      'on this phone unless you ask the doctor to delete them.',
];
