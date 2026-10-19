/// One row of the local sync outbox (table `sync_outbox`): a de-identified record that is
/// waiting to be sent to, or has been sent to, the study server.
///
/// [patientId] and [imageId] are LOCAL ids, used only on this phone to find the patient's
/// consent and to remove the row when the patient or visit is deleted. They are never sent.
class OutboxRow {
  const OutboxRow({
    required this.id,
    required this.recordType,
    required this.recordId,
    required this.patientId,
    required this.imageId,
    required this.payload,
    required this.status,
    required this.attempts,
    required this.nextAttemptAt,
    required this.lastError,
    required this.createdAt,
    required this.syncedAt,
  });

  final int id;

  /// The server's record_type (we only use 'diagnosis').
  final String recordType;

  /// The server's record_id: a random 52-bit integer generated once for this record
  /// and never changed; re-sending the same record re-uses it so the server updates
  /// instead of duplicating.
  final int recordId;

  final int patientId;
  final int imageId;

  /// JSON text of the payload (built by `buildSyncPayload`).
  final String payload;

  /// 'pending', 'synced' or 'failed'.
  final String status;
  final int attempts;

  /// ISO-8601; do not retry before this time.
  final String? nextAttemptAt;

  /// A short fixed code such as `network` or `http_500`. Never contains patient data.
  final String? lastError;
  final String createdAt;
  final String? syncedAt;

  factory OutboxRow.fromMap(Map<String, Object?> m) => OutboxRow(
        id: m['id'] as int,
        recordType: m['record_type'] as String,
        recordId: m['record_id'] as int,
        patientId: m['patient_id'] as int,
        imageId: m['image_id'] as int,
        payload: m['payload'] as String,
        status: m['status'] as String,
        attempts: m['attempts'] as int,
        nextAttemptAt: m['next_attempt_at'] as String?,
        lastError: m['last_error'] as String?,
        createdAt: m['created_at'] as String,
        syncedAt: m['synced_at'] as String?,
      );
}

abstract final class OutboxStatus {
  static const String pending = 'pending';
  static const String synced = 'synced';
  static const String failed = 'failed';
}
