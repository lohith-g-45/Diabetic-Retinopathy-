import 'dart:async';
import 'dart:convert';

import '../db/database_helper.dart';
import '../models/sync_outbox_row.dart';
import '../utils/app_log.dart';
import 'consent_gate.dart';
import 'sync_client.dart';
import 'sync_payload.dart';

/// app_settings keys.
const String kSyncEnabledSettingKey = 'sync_enabled';
const String kSyncLastSuccessSettingKey = 'sync_last_success_at';

/// What a call to [SyncService.run] ended with.
enum SyncOutcome {
  /// Sharing is switched off.
  disabled,

  /// No server key in this build.
  notConfigured,

  /// Nothing was waiting (or nothing was due yet).
  nothingToSend,

  /// Everything that was due was sent.
  sent,

  /// The server could not be reached, timed out or failed; the rows stay queued with a retry time.
  willRetry,

  /// The server did not accept the key. Nothing was lost; it needs a different build.
  unauthorized,
}

class SyncRunResult {
  const SyncRunResult(this.outcome, {this.sent = 0, this.failed = 0});

  final SyncOutcome outcome;
  final int sent;

  /// Rows that became permanently failed during this run.
  final int failed;
}

class SyncStatus {
  const SyncStatus({
    required this.enabled,
    required this.configured,
    required this.pending,
    required this.synced,
    required this.failed,
    required this.lastSuccessAt,
  });

  final bool enabled;
  final bool configured;
  final int pending;
  final int synced;
  final int failed;

  /// ISO-8601 of the last successful send, or null.
  final String? lastSuccessAt;
}

/// Shares de-identified results with the study server. Sharing is OFF by default.
///
/// A record is queued (in the local outbox) only when: sharing is switched on, and the patient's
/// consent is given, not withdrawn, and recorded under consent text v2 or later. Consent is checked
/// AGAIN right before sending, and the payload is checked against the whitelist in sync_payload.dart.
/// Withdrawing consent deletes the patient's unsent rows. Retries use exponential backoff; a re-send
/// uses the same record_id, so the server updates instead of duplicating.
///
/// Nothing here ever blocks screening: every entry point is fire-and-forget safe and never throws.
class SyncService {
  SyncService({
    this.database,
    this.client,
    DateTime Function()? clock,
    this.baseBackoff = const Duration(seconds: 30),
    this.maxBackoff = const Duration(hours: 6),
    this.maxAttempts = 10,
    this.batchSize = 20,
    this.autoRunAfterQueue = true,
  }) : _clock = clock ?? DateTime.now;

  static final SyncService instance = SyncService();

  /// The database to use; null means [DatabaseHelper.instance]. Injectable for tests.
  final DatabaseHelper? database;
  /// The HTTP client; null means a [SyncClient] built from the build-time settings. Injectable for tests.
  final SyncClient? client;
  final DateTime Function() _clock;

  final Duration baseBackoff;
  final Duration maxBackoff;

  /// After this many failed attempts a record becomes 'failed' until the user taps "Sync now".
  final int maxAttempts;
  final int batchSize;

  /// Start a run right after something is queued. Tests turn this off.
  final bool autoRunAfterQueue;

  bool _running = false;

  DatabaseHelper get _db => database ?? DatabaseHelper.instance;
  SyncClient get _syncClient => client ?? (_defaultClient ??= SyncClient());
  static SyncClient? _defaultClient;

  String _now() => _clock().toIso8601String();

  /// Wait before attempt number [attempts]+1: base * 2^(attempts-1), at most [maxBackoff].
  /// attempts = 1 -> base, 2 -> 2 x base, 3 -> 4 x base ...
  Duration backoffAfter(int attempts) {
    if (attempts < 1) return Duration.zero;
    final factor = 1 << (attempts - 1).clamp(0, 30);
    final micros = baseBackoff.inMicroseconds * factor;
    final capped = micros > maxBackoff.inMicroseconds ? maxBackoff.inMicroseconds : micros;
    return Duration(microseconds: capped);
  }

  // ---- the switch ----

  Future<bool> isEnabled() async {
    try {
      return await _db.getSetting(kSyncEnabledSettingKey) == '1';
    } catch (e) {
      AppLog.w('read sync switch', error: e);
      return false;
    }
  }

  Future<void> setEnabled(bool enabled) => _db.setSetting(kSyncEnabledSettingKey, enabled ? '1' : '0');

  bool get isConfigured => _syncClient.isConfigured;

  // ---- queueing ----

  /// Queue (or refresh) the record for [imageId]'s result. Call it after the offline result is
  /// saved and again after the online result arrives. Does nothing, quietly, unless sharing is on
  /// and the patient's consent covers it. Never throws.
  Future<void> queueForImage(int imageId) async {
    try {
      if (!await isEnabled()) return;
      final source = await _db.syncSourceForImage(imageId);
      if (source == null) return;
      final patientId = source['patient_id'] as int;

      final status = consentStatusFrom(
        given: (source['consent_given'] as int? ?? 0) == 1,
        withdrawnAt: source['consent_withdrawn_at'] as String?,
      );
      if (!consentAllows(ConsentPurpose.sync, status, consentVersion: source['consent_version'] as String?)) return;

      final pid = await _db.ensureSyncPid(patientId);
      if (pid == null) return;

      Map<String, double>? probabilities;
      final rawProbabilities = source['class_probabilities'];
      if (rawProbabilities is String && rawProbabilities.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawProbabilities);
          if (decoded is Map) {
            probabilities = {for (final e in decoded.entries) e.key as String: (e.value as num).toDouble()};
          }
        } catch (_) {
          probabilities = null; // a damaged value is simply not shared
        }
      }

      final payload = buildSyncPayload(
        patientPid: pid,
        age: source['age'] as int,
        gender: source['gender'] as String,
        visitDate: source['visit_date'] as String,
        eyeSide: source['eye_side'] as String,
        prediction: source['prediction'] as String,
        confidence: (source['confidence'] as num).toDouble(),
        modelVersion: source['model_version'] as String,
        detailedGrade: source['detailed_grade'] as String?,
        classProbabilities: probabilities,
        onlineModelVersion: source['online_model_version'] as String?,
      );
      if (payload == null || !isPayloadAllowed(payload)) return;

      await _db.upsertOutbox(
        recordType: kSyncRecordType,
        patientId: patientId,
        imageId: imageId,
        payloadJson: jsonEncode(payload),
        now: _now(),
      );
      if (autoRunAfterQueue) unawaited(run());
    } catch (e, st) {
      AppLog.w('queue sync record', error: e, stack: st);
    }
  }

  // ---- sending ----

  /// Sends everything that is due. [manual] (the "Sync now" button) first gives failed rows another
  /// chance and makes waiting rows due immediately. Only one run at a time. Never throws.
  Future<SyncRunResult> run({bool manual = false}) async {
    if (_running) return const SyncRunResult(SyncOutcome.nothingToSend);
    _running = true;
    try {
      return await _run(manual: manual);
    } catch (e, st) {
      AppLog.w('sync run', error: e, stack: st);
      return const SyncRunResult(SyncOutcome.willRetry);
    } finally {
      _running = false;
    }
  }

  Future<SyncRunResult> _run({required bool manual}) async {
    if (!await isEnabled()) return const SyncRunResult(SyncOutcome.disabled);
    if (!isConfigured) return const SyncRunResult(SyncOutcome.notConfigured);
    if (manual) await _db.retryOutboxNow();

    var sent = 0;
    var failed = 0;
    while (true) {
      final due = await _db.dueOutbox(now: _now(), limit: batchSize);
      if (due.isEmpty) {
        return SyncRunResult(sent > 0 ? SyncOutcome.sent : SyncOutcome.nothingToSend, sent: sent, failed: failed);
      }

      final sendable = <OutboxRow>[];
      final payloads = <int, Map<String, Object?>>{};
      for (final row in due) {
        final verdict = await _checkBeforeSending(row);
        if (verdict == null) continue; // removed
        if (verdict.isEmpty) {
          failed++; // refused by the whitelist guard (already marked failed)
          continue;
        }
        sendable.add(row);
        payloads[row.id] = verdict;
      }
      if (sendable.isEmpty) continue; // the batch only held removed/refused rows: look at the next one

      final outcome = await _sendBatch(sendable, payloads);
      sent += outcome.sent;
      failed += outcome.failed;
      if (outcome.stop != null) return SyncRunResult(outcome.stop!, sent: sent, failed: failed);
    }
  }

  /// Returns null if the row was removed (consent gone), an empty map if the payload was refused
  /// (the row is marked failed), otherwise the payload to send.
  Future<Map<String, Object?>?> _checkBeforeSending(OutboxRow row) async {
    final patient = await _db.getPatient(row.patientId);
    if (patient == null || !patient.consentAllowsSharing) {
      await _db.deleteOutboxRow(row.id); // never send it
      return null;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(row.payload);
    } catch (_) {
      decoded = null;
    }
    if (!isPayloadAllowed(decoded)) {
      await _db.markOutboxFailed(row.id, errorCode: 'bad_payload');
      return <String, Object?>{};
    }
    return Map<String, Object?>.from(decoded as Map);
  }

  Future<_BatchOutcome> _sendBatch(List<OutboxRow> rows, Map<int, Map<String, Object?>> payloads) async {
    final result = await _syncClient.send([
      for (final r in rows) SyncRecordOut(recordType: r.recordType, recordId: r.recordId, payload: payloads[r.id]!),
    ]);
    switch (result) {
      case SyncSendOk():
        final now = _now();
        await _db.markOutboxSynced([for (final r in rows) r.id], now: now);
        await _db.setSetting(kSyncLastSuccessSettingKey, now);
        return _BatchOutcome(sent: rows.length);
      case SyncRejected():
        if (rows.length > 1) {
          // all-or-nothing on the server: find the bad record by sending one at a time
          var sent = 0;
          var failed = 0;
          for (final row in rows) {
            final single = await _sendBatch([row], payloads);
            sent += single.sent;
            failed += single.failed;
            if (single.stop != null) return _BatchOutcome(sent: sent, failed: failed, stop: single.stop);
          }
          return _BatchOutcome(sent: sent, failed: failed);
        }
        await _db.markOutboxFailed(rows.single.id, errorCode: 'rejected');
        return const _BatchOutcome(failed: 1);
      case SyncUnauthorized():
        return const _BatchOutcome(stop: SyncOutcome.unauthorized); // nothing consumed, nothing lost
      case SyncNotConfigured():
        return const _BatchOutcome(stop: SyncOutcome.notConfigured);
      case SyncTimeout():
        await _retryLater(rows, 'timeout');
        return const _BatchOutcome(stop: SyncOutcome.willRetry);
      case SyncNoNetwork():
        await _retryLater(rows, 'network');
        return const _BatchOutcome(stop: SyncOutcome.willRetry);
      case SyncServerError(:final statusCode):
        await _retryLater(rows, statusCode == 0 ? 'unexpected' : 'http_$statusCode');
        return const _BatchOutcome(stop: SyncOutcome.willRetry);
    }
  }

  /// Each row gets its own retry time from its own attempt count.
  Future<void> _retryLater(List<OutboxRow> rows, String errorCode) async {
    for (final row in rows) {
      final next = _clock().add(backoffAfter(row.attempts + 1)).toIso8601String();
      await _db.markOutboxAttemptFailed([row.id], errorCode: errorCode, nextAttemptAt: next, maxAttempts: maxAttempts);
    }
  }

  // ---- status ----

  Future<SyncStatus> status() async {
    final counts = await _db.outboxCounts();
    return SyncStatus(
      enabled: await isEnabled(),
      configured: isConfigured,
      pending: counts[OutboxStatus.pending] ?? 0,
      synced: counts[OutboxStatus.synced] ?? 0,
      failed: counts[OutboxStatus.failed] ?? 0,
      lastSuccessAt: await _db.getSetting(kSyncLastSuccessSettingKey),
    );
  }
}

class _BatchOutcome {
  const _BatchOutcome({this.sent = 0, this.failed = 0, this.stop});

  final int sent;
  final int failed;

  /// Set when the run must end (network down, key refused, ...).
  final SyncOutcome? stop;
}
