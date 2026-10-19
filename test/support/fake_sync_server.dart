import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'fake_grading_server.dart' show fakeApiKey;

/// A local HTTP server that behaves like POST /sync of D:\dr_backend\main.py (read from the
/// source, not guessed):
///  * header `x-api-key` must equal the key, else 401;
///  * the body is a JSON array; every item must be an object with `record_type` in
///    {patient, visit, image, diagnosis}, an integer `record_id` (not a bool) and an object
///    `payload`; one bad item rejects the WHOLE batch with 422 and nothing is stored;
///  * UNIQUE(record_type, record_id): a repeat updates the stored payload;
///  * answers {inserted, updated, total_received}.
class FakeSyncServer {
  FakeSyncServer._(this._server);

  final HttpServer _server;

  /// (record_type, record_id) -> payload, like the server's synced_records table.
  final Map<String, Map<String, Object?>> stored = {};

  /// Every parsed request body, in order.
  final List<List<dynamic>> batches = [];

  /// Every raw request body, in order.
  final List<String> rawBodies = [];

  /// Requests received, including rejected ones.
  int get requestCount => rawBodies.length;

  /// If a batch contains one of these record ids the server answers 422 (as it would for a malformed record).
  final Set<int> rejectIds = {};

  /// When set, every request gets this status and nothing is stored.
  int? forceStatus;

  /// When set, the server waits this long before answering.
  Duration? delay;

  String apiKey = fakeApiKey;

  /// From now on the server wants a different key than the one the app sends (so it answers 401).
  void useADifferentKey() => apiKey = apiKey.toUpperCase();

  static Future<FakeSyncServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeSyncServer._(server);
    server.listen((request) async {
      final bytes = await request.fold<List<int>>([], (b, chunk) => b..addAll(chunk));
      final body = utf8.decode(bytes);
      final response = request.response;
      try {
        if (request.method != 'POST' || request.uri.path != '/sync') {
          response.statusCode = 404;
        } else {
          fake.rawBodies.add(body);
          if (fake.delay != null) await Future<void>.delayed(fake.delay!);
          await fake._handle(request, body, response);
        }
      } catch (_) {
        // client went away
      }
      try {
        await response.close();
      } catch (_) {}
    });
    return fake;
  }

  Future<void> _handle(HttpRequest request, String body, HttpResponse response) async {
    if (forceStatus != null) {
      response.statusCode = forceStatus!;
      response.write('{"detail":"forced"}');
      return;
    }
    if (request.headers.value('x-api-key') != apiKey) {
      response.statusCode = 401;
      response.write('{"detail":"Invalid or missing API key"}');
      return;
    }
    final decoded = jsonDecode(body);
    if (decoded is! List) {
      response.statusCode = 422;
      return;
    }
    batches.add(decoded);
    final errors = <Map<String, Object?>>[];
    for (var i = 0; i < decoded.length; i++) {
      final rec = decoded[i];
      if (rec is! Map) {
        errors.add({'index': i, 'field': '(record)'});
        continue;
      }
      if (!const ['patient', 'visit', 'image', 'diagnosis'].contains(rec['record_type'])) errors.add({'index': i, 'field': 'record_type'});
      final rid = rec['record_id'];
      if (rid is! int) errors.add({'index': i, 'field': 'record_id'});
      if (rec['payload'] is! Map) errors.add({'index': i, 'field': 'payload'});
      if (rid is int && rejectIds.contains(rid)) errors.add({'index': i, 'field': 'rejected by test'});
    }
    if (errors.isNotEmpty) {
      response.statusCode = 422;
      response.write(jsonEncode({'detail': errors}));
      return;
    }
    var inserted = 0, updated = 0;
    for (final rec in decoded.cast<Map>()) {
      final key = '${rec['record_type']}:${rec['record_id']}';
      if (stored.containsKey(key)) {
        updated++;
      } else {
        inserted++;
      }
      stored[key] = Map<String, Object?>.from(rec['payload'] as Map);
    }
    response.statusCode = 200;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode({'inserted': inserted, 'updated': updated, 'total_received': decoded.length}));
  }

  String get baseUrl => 'http://${_server.address.address}:${_server.port}';
  Future<void> stop() => _server.close(force: true);
}
