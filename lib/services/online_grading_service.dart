import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../config/online_config.dart';
import '../db/database_helper.dart';
import 'consent_gate.dart';
import 'online_grading_client.dart';
import 'sync_service.dart';
import 'upload_copy_builder.dart';

/// Why online grading did not produce a result for an image.
enum OnlineFailure {
  /// Built without a server key (DR_API_KEY).
  notConfigured,

  /// The photo is over the on-device size guard (25 MP); never uploaded.
  photoTooLarge,

  /// The photo file is missing or cannot be read as an image.
  unreadablePhoto,

  /// Server answered 401.
  unauthorized,

  /// Server answered 400.
  badImage,

  /// Server answered 413.
  serverTooLarge,

  /// Any other server answer, or an unexpected reply.
  serverError,

  /// No answer within the total time allowed.
  timeout,

  /// Could not reach the server.
  noNetwork,

  /// The server answered but the result could not be written to the local DB.
  saveFailed,

  /// The patient has no consent on record (or withdrew it): nothing was sent.
  consentRequired,

  /// Consent could not be checked (database error): nothing was sent.
  consentCheckFailed,
}

enum OnlineGradingPhase {
  /// Nothing has been attempted for this image in this app session.
  idle,

  /// Building the smaller upload copy.
  preparing,

  /// Copy is being uploaded / the server is working.
  uploading,

  /// The result was saved to the database.
  done,

  failed,
}

class OnlineGradingState {
  const OnlineGradingState._(
    this.phase, {
    this.failure,
    this.startedAt,
    this.result,
    this.statusCode,
    this.deviceLooksOffline = false,
  });

  const OnlineGradingState.idle() : this._(OnlineGradingPhase.idle);
  const OnlineGradingState.preparing(DateTime startedAt)
      : this._(OnlineGradingPhase.preparing, startedAt: startedAt);
  const OnlineGradingState.uploading(DateTime startedAt)
      : this._(OnlineGradingPhase.uploading, startedAt: startedAt);
  const OnlineGradingState.done(OnlineGradeSuccess result, {DateTime? startedAt})
      : this._(OnlineGradingPhase.done, result: result, startedAt: startedAt);
  const OnlineGradingState.failed(
    OnlineFailure failure, {
    DateTime? startedAt,
    int? statusCode,
    bool deviceLooksOffline = false,
  }) : this._(
          OnlineGradingPhase.failed,
          failure: failure,
          startedAt: startedAt,
          statusCode: statusCode,
          deviceLooksOffline: deviceLooksOffline,
        );

  final OnlineGradingPhase phase;
  final OnlineFailure? failure;

  /// When this attempt began (drives the "waking up the server" message).
  final DateTime? startedAt;
  final OnlineGradeSuccess? result;
  final int? statusCode;

  /// Only a hint, set after a network failure or timeout: a quick DNS lookup
  /// also failed, so the device probably has no connection. It never decides
  /// anything; the request outcome does.
  final bool deviceLooksOffline;

  bool get isRunning => phase == OnlineGradingPhase.preparing || phase == OnlineGradingPhase.uploading;
}

/// A cheap "does the device seem to be online?" check (DNS lookup of the
/// server host). Used only to word a failure message; never to decide whether
/// to try or whether something succeeded.
class ConnectivityHint {
  ConnectivityHint({
    String? host,
    Future<List<InternetAddress>> Function(String host)? lookup,
    this.timeout = const Duration(seconds: 3),
  })  : _host = host ?? Uri.parse(OnlineConfig.baseUrl).host,
        _lookup = lookup ?? InternetAddress.lookup;

  final String _host;
  final Future<List<InternetAddress>> Function(String host) _lookup;
  final Duration timeout;

  Future<bool> looksOnline() async {
    try {
      final addresses = await _lookup(_host).timeout(timeout);
      return addresses.isNotEmpty;
    } catch (_) {
      return false;
    }
  }
}

/// What the Settings screen needs. Implemented by [OnlineGradingService]; the
/// interface lets the screen be tested without a database.
abstract class OnlineGradingSettings {
  /// True if the build has a server key.
  bool get isConfigured;

  Future<bool> isEnabled();
  Future<void> setEnabled(bool enabled);

  /// The first time the switch is turned on, the user must read a notice that
  /// the photo is sent to a server. This remembers that they did.
  Future<bool> isNoticeAcknowledged();
  Future<void> acknowledgeNotice();
}

/// What the "Detailed grading (online)" card needs. Implemented by
/// [OnlineGradingService]; the interface lets the card be tested with a
/// controllable fake.
abstract class OnlineGradingStatusSource {
  bool get isConfigured;
  Future<bool> isEnabled();
  ValueListenable<OnlineGradingState> stateFor(int imageId);
  OnlineGradingState currentState(int imageId);

  /// One explicit grading attempt (the Retry / "Grade online" buttons).
  Future<void> gradeNow(int imageId, String imagePath);
}

/// Runs online detailed grading for saved images and writes the result to the
/// database, independent of any screen: a screen that started or watches an
/// image can be closed and the result is still saved.
class OnlineGradingService implements OnlineGradingSettings, OnlineGradingStatusSource {
  OnlineGradingService({
    OnlineGradingClient? client,
    Future<UploadCopyResult> Function(String imagePath)? copyBuilder,
    ConnectivityHint? connectivityHint,
    DatabaseHelper? database,
    DateTime Function()? clock,
    Future<ConsentStatus?> Function(int imageId)? consentLookup,
    Future<void> Function(int imageId)? afterResultSaved,
  })  : _client = client ?? OnlineGradingClient(),
        _afterResultSaved = afterResultSaved ?? ((imageId) => SyncService.instance.queueForImage(imageId)),
        _copyBuilder = copyBuilder ?? UploadCopyBuilder.build,
        _hint = connectivityHint ?? ConnectivityHint(),
        _db = database ?? DatabaseHelper.instance,
        _clock = clock ?? DateTime.now,
        _consentLookup = consentLookup ??
            ((imageId) async => (await (database ?? DatabaseHelper.instance).getPatientForImage(imageId))?.consentStatus);

  static final OnlineGradingService instance = OnlineGradingService();

  /// Key in app_settings; '1' = on. Absent or anything else = off (the default).
  static const String enabledSettingKey = 'online_grading_enabled';

  /// Key in app_settings; '1' = the user has seen the "photo is sent to a
  /// server" notice.
  static const String noticeSettingKey = 'online_grading_notice_ack';

  final OnlineGradingClient _client;
  final Future<UploadCopyResult> Function(String imagePath) _copyBuilder;
  final ConnectivityHint _hint;
  final DatabaseHelper _db;
  final DateTime Function() _clock;

  /// image -> visit -> patient -> consent status; null if the patient is gone.
  /// This is the gate that decides whether a photo may leave the phone, and it
  /// lives here (not in the UI) so that no screen can bypass it.
  final Future<ConsentStatus?> Function(int imageId) _consentLookup;

  /// Called once the online result is stored, so the shared copy of the result is refreshed.
  final Future<void> Function(int imageId) _afterResultSaved;

  final Map<int, ValueNotifier<OnlineGradingState>> _states = {};

  // Gradings run one at a time (small free server; large decodes).
  Future<void> _tail = Future<void>.value();

  // ---- settings ----

  @override
  Future<bool> isEnabled() async => (await _db.getSetting(enabledSettingKey)) == '1';

  @override
  Future<void> setEnabled(bool enabled) => _db.setSetting(enabledSettingKey, enabled ? '1' : '0');

  @override
  Future<bool> isNoticeAcknowledged() async => (await _db.getSetting(noticeSettingKey)) == '1';

  @override
  Future<void> acknowledgeNotice() => _db.setSetting(noticeSettingKey, '1');

  /// True if the build has a server key.
  @override
  bool get isConfigured => _client.isConfigured;

  /// Whether a freshly saved image will be graded online right now (switch on
  /// and a key present). Says nothing about consent; see [willGradeImage].
  Future<bool> willGrade() async => isConfigured && await isEnabled();

  /// [willGrade] AND the image's patient has consent on record. Never throws.
  Future<bool> willGradeImage(int imageId) async {
    try {
      return await willGrade() && await _consentFailure(imageId) == null;
    } catch (_) {
      return false;
    }
  }

  /// Null when the patient's consent allows online grading; otherwise why not.
  /// Any doubt (patient not found, database error) blocks the upload.
  Future<OnlineFailure?> _consentFailure(int imageId) async {
    final ConsentStatus? status;
    try {
      status = await _consentLookup(imageId);
    } catch (_) {
      return OnlineFailure.consentCheckFailed;
    }
    if (status == null) return OnlineFailure.consentRequired;
    return consentAllows(ConsentPurpose.onlineGrading, status) ? null : OnlineFailure.consentRequired;
  }

  /// Sets the failed state and returns true if consent does not allow going on.
  Future<bool> _blockedByConsent(int imageId, DateTime startedAt) async {
    final failure = await _consentFailure(imageId);
    if (failure == null) return false;
    _set(imageId, OnlineGradingState.failed(failure, startedAt: startedAt));
    return true;
  }

  // ---- state ----

  /// Live state for an image (created on first use). Screens listen to this;
  /// the work does not depend on anyone listening.
  @override
  ValueListenable<OnlineGradingState> stateFor(int imageId) => _notifier(imageId);

  @override
  OnlineGradingState currentState(int imageId) => _states[imageId]?.value ?? const OnlineGradingState.idle();

  ValueNotifier<OnlineGradingState> _notifier(int imageId) =>
      _states.putIfAbsent(imageId, () => ValueNotifier(const OnlineGradingState.idle()));

  void _set(int imageId, OnlineGradingState state) => _notifier(imageId).value = state;

  /// Forgets every in-memory per-image state (used after "Delete all data", so a
  /// result shown for an old image cannot appear on a new one with the same id).
  void resetAll() {
    for (final notifier in _states.values) {
      notifier.value = const OnlineGradingState.idle();
    }
    _states.clear();
  }

  // ---- entry points ----

  /// Hook for "the offline result has just been saved". Does nothing unless
  /// online grading is switched on. Never throws. The returned future completes
  /// when the attempt is over; callers do not need to await it.
  Future<void> enqueue(int imageId, String imagePath) async {
    try {
      if (!await isEnabled()) return;
    } catch (_) {
      return; // settings unreadable -> behave as off
    }
    return gradeNow(imageId, imagePath);
  }

  /// Grade now regardless of the switch (used by the Retry button). One
  /// attempt, no automatic retry. Never throws.
  @override
  Future<void> gradeNow(int imageId, String imagePath) {
    final run = _tail.then((_) => _run(imageId, imagePath));
    _tail = run.catchError((Object _) {});
    return run;
  }

  // ---- the work ----

  Future<void> _run(int imageId, String imagePath) async {
    final startedAt = _clock();
    try {
      if (!_client.isConfigured) {
        _set(imageId, OnlineGradingState.failed(OnlineFailure.notConfigured, startedAt: startedAt));
        return;
      }

      // Consent is checked here, when the work actually starts (not only when
      // it was queued), so a withdrawal made while it waited is respected.
      if (await _blockedByConsent(imageId, startedAt)) return;

      _set(imageId, OnlineGradingState.preparing(startedAt));
      final copy = await _copyBuilder(imagePath);
      switch (copy.status) {
        case UploadCopyStatus.photoTooLarge:
          _set(imageId, OnlineGradingState.failed(OnlineFailure.photoTooLarge, startedAt: startedAt));
          return;
        case UploadCopyStatus.unreadable:
          _set(imageId, OnlineGradingState.failed(OnlineFailure.unreadablePhoto, startedAt: startedAt));
          return;
        case UploadCopyStatus.ok:
          break;
      }

      // ... and once more right before the photo leaves the phone (building the
      // copy of a large photo can take seconds).
      if (await _blockedByConsent(imageId, startedAt)) return;

      _set(imageId, OnlineGradingState.uploading(startedAt));
      final result = await _client.grade(copy.jpegBytes!);

      // Withdrawn while the upload was in flight: the photo is already sent and
      // cannot be recalled, but the answer is not stored or shown.
      if (result is OnlineGradeSuccess && await _blockedByConsent(imageId, startedAt)) return;

      switch (result) {
        case OnlineGradeSuccess():
          await _save(imageId, result, startedAt);
        case OnlineUnauthorized():
          _set(imageId, OnlineGradingState.failed(OnlineFailure.unauthorized, startedAt: startedAt));
        case OnlineBadImage():
          _set(imageId, OnlineGradingState.failed(OnlineFailure.badImage, startedAt: startedAt));
        case OnlineTooLarge():
          _set(imageId, OnlineGradingState.failed(OnlineFailure.serverTooLarge, startedAt: startedAt));
        case OnlineServerError(:final statusCode):
          _set(imageId, OnlineGradingState.failed(OnlineFailure.serverError, startedAt: startedAt, statusCode: statusCode));
        case OnlineTimeout():
          _set(
            imageId,
            OnlineGradingState.failed(
              OnlineFailure.timeout,
              startedAt: startedAt,
              deviceLooksOffline: !await _hint.looksOnline(),
            ),
          );
        case OnlineNoNetwork():
          _set(
            imageId,
            OnlineGradingState.failed(
              OnlineFailure.noNetwork,
              startedAt: startedAt,
              deviceLooksOffline: !await _hint.looksOnline(),
            ),
          );
        case OnlineNotConfigured():
          _set(imageId, OnlineGradingState.failed(OnlineFailure.notConfigured, startedAt: startedAt));
      }
    } catch (_) {
      // Whatever went wrong, the offline result is untouched and the app must
      // not crash because an optional online step failed.
      _set(imageId, OnlineGradingState.failed(OnlineFailure.serverError, startedAt: startedAt));
    }
  }

  Future<void> _save(int imageId, OnlineGradeSuccess result, DateTime startedAt) async {
    try {
      final updated = await _db.updateOnlineGrade(
        imageId,
        grade: result.topClass,
        probabilities: result.probabilities,
        modelVersion: result.modelVersion,
      );
      if (updated == 0) {
        // The visit/diagnosis was deleted while the upload was in flight:
        // nothing to attach the result to, and nothing is re-created.
        _set(imageId, const OnlineGradingState.idle());
        return;
      }
      _set(imageId, OnlineGradingState.done(result, startedAt: startedAt));
      try {
        unawaited(_afterResultSaved(imageId));
      } catch (_) {
        // sharing is optional and must never affect the result that was just saved
      }
    } catch (_) {
      _set(imageId, OnlineGradingState.failed(OnlineFailure.saveFailed, startedAt: startedAt));
    }
  }
}
