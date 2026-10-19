/// What may be shared with the study server, and nothing else. Pure Dart.
///
/// ONE record per image result, `record_type` 'diagnosis' (the server accepts patient,
/// visit, image and diagnosis; we deliberately use only this one so that no patient or
/// image record, and no local id, ever leaves the phone).
///
/// Payload (schema 1):
/// ```
/// { "schema": 1,
///   "patient_pid": "<32 random hex characters, not derived from any patient field>",
///   "age_band": "50-54" | ... | "90+",
///   "sex": "M" | "F" | "O" | "U",
///   "visit_month": "2026-10",
///   "eye": "L" | "R",
///   "offline_result": { "label": "...", "confidence": 0.97, "model": "..." },
///   "online_result": null | { "grade": "...", "probabilities": {5 classes}, "model": "..." } }
/// ```
/// NEVER included: name, phone, notes, the photograph, any file path, the exact visit date,
/// local database ids (patient, visit, image, diagnosis), the uid of the doctor.
///
/// Both the builder and [isPayloadAllowed] enforce the whitelist; the service checks it again
/// immediately before sending, so a row that was altered or built by a future bug is refused.
library;

/// The server's record_type used for everything we send.
const String kSyncRecordType = 'diagnosis';

const int kSyncPayloadSchema = 1;

/// Every key that may appear at the top level of a payload. Adding a key here is a
/// privacy decision: it needs a test update (sync_payload_test.dart) and a docs update.
const Set<String> kSyncPayloadKeys = {
  'schema',
  'patient_pid',
  'age_band',
  'sex',
  'visit_month',
  'eye',
  'offline_result',
  'online_result',
};

const Set<String> kSyncOfflineKeys = {'label', 'confidence', 'model'};
const Set<String> kSyncOnlineKeys = {'grade', 'probabilities', 'model'};

const List<String> kOnlineClasses = ['No DR', 'Mild', 'Moderate', 'Severe', 'Proliferative'];

/// A 5-year band: 0-4, 5-9, ... 85-89, then "90+" (very old ages are rare enough to identify).
/// Throws for an age that is not 0..130.
String ageBand(int age) {
  if (age < 0 || age > 130) throw ArgumentError.value(age, 'age', 'out of range');
  if (age >= 90) return '90+';
  final low = (age ~/ 5) * 5;
  return '$low-${low + 4}';
}

/// 'Male' -> 'M', 'Female' -> 'F', 'Other' -> 'O', anything else -> 'U'.
String sexCode(String gender) {
  switch (gender.trim().toLowerCase()) {
    case 'male':
    case 'm':
      return 'M';
    case 'female':
    case 'f':
      return 'F';
    case 'other':
    case 'o':
      return 'O';
    default:
      return 'U';
  }
}

/// 'YYYY-MM' from 'YYYY-MM-DD' (or a longer ISO date-time); null if it is not a date.
String? visitMonth(String visitDate) {
  final m = RegExp(r'^(\d{4})-(0[1-9]|1[0-2])(-\d{2}.*)?$').firstMatch(visitDate.trim());
  return m == null ? null : '${m.group(1)}-${m.group(2)}';
}

/// Builds the payload, or returns null if something needed is unusable (bad date, eye, age,
/// pseudonym). Nothing identifying is accepted as an argument except what is turned into a
/// coarse form here: [age] -> band, [visitDate] -> month, [gender] -> code.
Map<String, Object?>? buildSyncPayload({
  required String patientPid,
  required int age,
  required String gender,
  required String visitDate,
  required String eyeSide,
  required String prediction,
  required double confidence,
  required String modelVersion,
  String? detailedGrade,
  Map<String, double>? classProbabilities,
  String? onlineModelVersion,
}) {
  if (!_pidPattern.hasMatch(patientPid)) return null;
  final month = visitMonth(visitDate);
  if (month == null) return null;
  if (eyeSide != 'L' && eyeSide != 'R') return null;
  final String band;
  try {
    band = ageBand(age);
  } on ArgumentError {
    return null;
  }
  if (!confidence.isFinite) return null;

  Map<String, Object?>? online;
  if (detailedGrade != null && classProbabilities != null && onlineModelVersion != null) {
    final probs = <String, Object?>{};
    for (final name in kOnlineClasses) {
      final p = classProbabilities[name];
      if (p == null || !p.isFinite) return null;
      probs[name] = p;
    }
    online = {'grade': detailedGrade, 'probabilities': probs, 'model': onlineModelVersion};
  }

  return {
    'schema': kSyncPayloadSchema,
    'patient_pid': patientPid,
    'age_band': band,
    'sex': sexCode(gender),
    'visit_month': month,
    'eye': eyeSide,
    'offline_result': {'label': prediction, 'confidence': confidence, 'model': modelVersion},
    'online_result': online,
  };
}

final RegExp _pidPattern = RegExp(r'^[0-9a-f]{32}$');
final RegExp _bandPattern = RegExp(r'^(\d{1,2}-\d{1,3}|90\+)$');
final RegExp _monthPattern = RegExp(r'^\d{4}-(0[1-9]|1[0-2])$');

/// True only for a payload that has exactly the whitelisted structure with plausible values.
/// Used right before sending and by the tests; it is deliberately strict.
bool isPayloadAllowed(Object? payload) {
  if (payload is! Map) return false;
  if (!payload.keys.every((k) => k is String && kSyncPayloadKeys.contains(k))) return false;
  if (payload.length != kSyncPayloadKeys.length) return false; // every key present (online_result may be null)
  if (payload['schema'] != kSyncPayloadSchema) return false;
  final pid = payload['patient_pid'];
  if (pid is! String || !_pidPattern.hasMatch(pid)) return false;
  final band = payload['age_band'];
  if (band is! String || !_bandPattern.hasMatch(band)) return false;
  if (!const {'M', 'F', 'O', 'U'}.contains(payload['sex'])) return false;
  final month = payload['visit_month'];
  if (month is! String || !_monthPattern.hasMatch(month)) return false;
  if (!const {'L', 'R'}.contains(payload['eye'])) return false;

  final offline = payload['offline_result'];
  if (offline is! Map || !_exactKeys(offline, kSyncOfflineKeys)) return false;
  if (offline['label'] is! String || offline['model'] is! String) return false;
  final conf = offline['confidence'];
  if (conf is! num || !conf.isFinite) return false;

  final online = payload['online_result'];
  if (online != null) {
    if (online is! Map || !_exactKeys(online, kSyncOnlineKeys)) return false;
    if (online['grade'] is! String || online['model'] is! String) return false;
    final probs = online['probabilities'];
    if (probs is! Map || !_exactKeys(probs, kOnlineClasses.toSet())) return false;
    if (!probs.values.every((v) => v is num && v.isFinite)) return false;
  }
  return true;
}

bool _exactKeys(Map map, Set<String> allowed) =>
    map.length == allowed.length && map.keys.every((k) => k is String && allowed.contains(k));
