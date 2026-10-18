import '../consent/consent_text.dart';
import '../db/database_helper.dart';
import '../utils/app_log.dart';
import 'auth_service.dart';
import 'consent_gate.dart';

/// Thrown when consent would be recorded but nobody is signed in. Consent is
/// never stored without the uid of the doctor who recorded it, and never with a
/// placeholder.
class NoSignedInUserException implements Exception {
  const NoSignedInUserException();

  @override
  String toString() => 'NoSignedInUserException';
}

/// The fields stored with a consent.
typedef ConsentRecord = ({String at, String version, String recordedBy});

/// Plain message for the screen when [NoSignedInUserException] is caught.
const String kNoSignedInUserMessage =
    'Consent cannot be recorded because no user is signed in. Please sign in again.';

/// Plain message when recording or withdrawing fails for any other reason.
const String kConsentSaveFailedMessage = 'Could not update consent. Nothing was changed. Please try again.';

/// Records and withdraws patient consent, and answers "may this image go online?".
class ConsentService {
  ConsentService({this.database, String? Function()? currentUid, DateTime Function()? clock})
      : _currentUid = currentUid ?? _firebaseUid,
        _clock = clock ?? DateTime.now;

  static final ConsentService instance = ConsentService();

  /// The database to use; null means [DatabaseHelper.instance]. Injectable for tests.
  final DatabaseHelper? database;
  final String? Function() _currentUid;
  final DateTime Function() _clock;

  DatabaseHelper get _db => database ?? DatabaseHelper.instance;

  /// The signed-in Firebase user's uid. Firebase keeps the signed-in user across
  /// app restarts, so this also works offline. Any failure (Firebase not ready,
  /// nobody signed in) means "no user".
  static String? _firebaseUid() {
    try {
      return AuthService.instance.getCurrentUser()?.uid;
    } catch (e) {
      AppLog.w('read signed-in user', error: e);
      return null;
    }
  }

  String _requireUid() {
    final uid = _currentUid();
    if (uid == null || uid.trim().isEmpty) throw const NoSignedInUserException();
    return uid;
  }

  /// The consent fields to store together with a brand-new patient (the
  /// "save patient with consent" path). Throws [NoSignedInUserException].
  ConsentRecord newConsentRecord() {
    return (at: _clock().toIso8601String(), version: kConsentVersion, recordedBy: _requireUid());
  }

  /// Records (or re-records after a withdrawal) consent for an existing patient.
  /// Throws [NoSignedInUserException] and writes nothing if nobody is signed in.
  Future<void> record(int patientId) async {
    final c = newConsentRecord();
    final updated = await _db.setPatientConsent(patientId, at: c.at, version: c.version, recordedBy: c.recordedBy);
    if (updated == 0) throw StateError('patient $patientId not found');
  }

  /// Withdraws consent for [patientId]. Keeps every record; only stops online
  /// grading (and future sync) for this patient.
  Future<void> withdraw(int patientId) async {
    final updated = await _db.withdrawPatientConsent(patientId, at: _clock().toIso8601String());
    if (updated == 0) throw StateError('patient $patientId not found');
  }

  /// The consent status of the patient who owns [imageId], or null if the image
  /// or its visit/patient no longer exists.
  Future<ConsentStatus?> statusForImage(int imageId) async {
    final patient = await _db.getPatientForImage(imageId);
    return patient?.consentStatus;
  }
}
