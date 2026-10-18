import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Not a real key: only used to check that the client sends X-API-Key to the
/// local fake server.
const fakeApiKey = 'fake-local-test-key';

const goodGradeBody = {
  'predictions': {
    'No DR': 0.05,
    'Mild': 0.10,
    'Moderate': 0.60,
    'Severe': 0.15,
    'Proliferative': 0.10,
  },
  'top_class': 'Moderate',
  'model_version': 'v1-qwk0.80',
};

class RecordedRequest {
  RecordedRequest(this.method, this.path, this.headers, this.body);
  final String method;
  final String path;
  final HttpHeaders headers;
  final Uint8List body;
}

/// A local HTTP server standing in for the real grading server.
class FakeServer {
  FakeServer._(this._server);
  final HttpServer _server;
  final List<RecordedRequest> requests = [];

  /// Decide what to send for each request.
  Future<void> Function(HttpRequest request, HttpResponse response) handler =
      (req, res) async {
    res.statusCode = 200;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(goodGradeBody));
  };

  static Future<FakeServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeServer._(server);
    server.listen((request) async {
      final body = await request.fold<BytesBuilder>(BytesBuilder(), (b, chunk) => b..add(chunk));
      fake.requests.add(RecordedRequest(request.method, request.uri.path, request.headers, body.toBytes()));
      final response = request.response;
      try {
        await fake.handler(request, response);
      } catch (_) {
        // client went away (e.g. after a timeout); nothing to do
      }
      try {
        await response.close();
      } catch (_) {}
    });
    return fake;
  }

  String get baseUrl => 'http://${_server.address.address}:${_server.port}';
  int get port => _server.port;
  Future<void> stop() => _server.close(force: true);

  void replyStatus(int status, [String body = '']) {
    handler = (req, res) async {
      res.statusCode = status;
      res.write(body);
    };
  }

  void replyGood() {
    handler = (req, res) async {
      res.statusCode = 200;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(goodGradeBody));
    };
  }
}
