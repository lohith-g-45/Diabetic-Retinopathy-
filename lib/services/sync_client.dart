import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../config/online_config.dart';

/// One record as the server's POST /sync expects it:
/// `{"record_type": str, "record_id": int, "payload": object}`.
class SyncRecordOut {
  const SyncRecordOut({required this.recordType, required this.recordId, required this.payload});

  final String recordType;
  final int recordId;
  final Map<String, Object?> payload;

  Map<String, Object?> toJson() => {'record_type': recordType, 'record_id': recordId, 'payload': payload};
}

sealed class SyncSendResult {
  const SyncSendResult();
}

/// HTTP 200. The server answers {inserted, updated, total_received}; a re-send of a record it
/// already has counts as `updated`.
class SyncSendOk extends SyncSendResult {
  const SyncSendOk({this.inserted = 0, this.updated = 0});
  final int inserted;
  final int updated;
}

/// HTTP 401 (wrong or missing key). Retrying cannot help until the build changes.
class SyncUnauthorized extends SyncSendResult {
  const SyncUnauthorized();
}

/// HTTP 422 or 400: the server refused the batch (the whole batch, it is all-or-nothing).
class SyncRejected extends SyncSendResult {
  const SyncRejected();
}

class SyncServerError extends SyncSendResult {
  const SyncServerError(this.statusCode);
  final int statusCode;
}

class SyncTimeout extends SyncSendResult {
  const SyncTimeout();
}

class SyncNoNetwork extends SyncSendResult {
  const SyncNoNetwork();
}

/// No server key in this build (DR_API_KEY).
class SyncNotConfigured extends SyncSendResult {
  const SyncNotConfigured();
}

/// POST {base}/sync with header X-API-Key and a JSON array of records. Never throws for expected
/// failures and never retries by itself. The key is read from the same build-time setting as online
/// grading (`--dart-define=DR_API_KEY=...`) and is never logged or stored.
class SyncClient {
  SyncClient({
    String? baseUrl,
    String? apiKey,
    Duration? timeout,
    http.Client Function()? clientFactory,
  })  : baseUrl = baseUrl ?? OnlineConfig.baseUrl,
        _apiKey = apiKey ?? OnlineConfig.apiKey,
        timeout = timeout ?? OnlineConfig.requestTimeout,
        _clientFactory = clientFactory ?? http.Client.new;

  final String baseUrl;
  final Duration timeout;
  final String _apiKey;
  final http.Client Function() _clientFactory;

  bool get isConfigured => _apiKey.isNotEmpty;

  Future<SyncSendResult> send(List<SyncRecordOut> records) async {
    if (!isConfigured) return const SyncNotConfigured();
    final client = _clientFactory();
    try {
      return await _post(client, records).timeout(timeout, onTimeout: () => const SyncTimeout());
    } on TimeoutException {
      return const SyncTimeout();
    } on SocketException {
      return const SyncNoNetwork();
    } on HandshakeException {
      return const SyncNoNetwork();
    } on http.ClientException {
      return const SyncNoNetwork();
    } on HttpException {
      return const SyncNoNetwork();
    } on TlsException {
      return const SyncNoNetwork();
    } catch (_) {
      return const SyncServerError(0);
    } finally {
      client.close();
    }
  }

  Future<SyncSendResult> _post(http.Client client, List<SyncRecordOut> records) async {
    final base = baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;
    final response = await client.post(
      Uri.parse('$base/sync'),
      headers: {'X-API-Key': _apiKey, 'Content-Type': 'application/json'},
      body: jsonEncode([for (final r in records) r.toJson()]),
    );
    switch (response.statusCode) {
      case 200:
        try {
          final body = jsonDecode(utf8.decode(response.bodyBytes));
          if (body is Map && body['total_received'] == records.length) {
            return SyncSendOk(inserted: (body['inserted'] as num?)?.toInt() ?? 0, updated: (body['updated'] as num?)?.toInt() ?? 0);
          }
        } catch (_) {}
        return const SyncServerError(200); // answered, but not the way we expect: do not call it done
      case 401:
        return const SyncUnauthorized();
      case 400:
      case 422:
        return const SyncRejected();
      default:
        return SyncServerError(response.statusCode);
    }
  }
}
