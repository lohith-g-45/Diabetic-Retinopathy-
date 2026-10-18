import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/services/online_grading_client.dart';

import 'support/fake_grading_server.dart';

void main() {
  late FakeServer server;
  // 40 recognisable bytes standing in for a JPEG
  final payload = Uint8List.fromList(List<int>.generate(40, (i) => 200 - i));

  setUp(() async => server = await FakeServer.start());
  tearDown(() async => server.stop());

  OnlineGradingClient client({String? key = fakeApiKey, Duration? timeout, String? base}) =>
      OnlineGradingClient(baseUrl: base ?? server.baseUrl, apiKey: key, timeout: timeout);

  test('200: parsed into a typed success, and the request has the right shape', () async {
    final result = await client().grade(payload);
    expect(result, isA<OnlineGradeSuccess>());
    final ok = result as OnlineGradeSuccess;
    expect(ok.topClass, 'Moderate');
    expect(ok.modelVersion, 'v1-qwk0.80');
    expect(ok.probabilities.keys.toList(), onlineClassNames);
    expect(ok.probabilities['Moderate'], 0.6);

    expect(server.requests, hasLength(1));
    final r = server.requests.single;
    expect(r.method, 'POST');
    expect(r.path, '/predict');
    expect(r.headers.value('x-api-key'), fakeApiKey);
    expect(r.headers.contentType?.mimeType, 'multipart/form-data');
    final text = latin1.decode(r.body);
    expect(text, contains('name="file"'));
    expect(text, contains('filename="photo.jpg"'));
    // the upload bytes are inside the body, untouched
    expect(latin1.decode(r.body).contains(latin1.decode(payload)), isTrue);
  });

  test('a trailing slash on the base URL is fine', () async {
    final result = await client(base: '${server.baseUrl}/').grade(payload);
    expect(result, isA<OnlineGradeSuccess>());
    expect(server.requests.single.path, '/predict');
  });

  test('401 -> unauthorized', () async {
    server.replyStatus(401, '{"detail":"Invalid or missing API key"}');
    expect(await client().grade(payload), isA<OnlineUnauthorized>());
  });

  test('400 -> bad image', () async {
    server.replyStatus(400, '{"detail":"Could not process image: not a valid image file"}');
    expect(await client().grade(payload), isA<OnlineBadImage>());
  });

  test('413 -> too large', () async {
    server.replyStatus(413, '{"detail":"Image too large"}');
    expect(await client().grade(payload), isA<OnlineTooLarge>());
  });

  for (final status in [500, 502, 503, 504, 404, 422, 429]) {
    test('$status -> server error carrying the status code, and no automatic retry', () async {
      server.replyStatus(status, 'nope');
      final r = await client().grade(payload);
      expect(r, isA<OnlineServerError>());
      expect((r as OnlineServerError).statusCode, status);
      expect(server.requests, hasLength(1), reason: 'the client must never retry by itself');
    });
  }

  group('a 200 that is not the expected shape is a server error, not a crash', () {
    final bad = <String, String>{
      'not json': 'hello',
      'json but not an object': '[1,2,3]',
      'missing predictions': '{"top_class":"Mild","model_version":"v"}',
      'missing a class': jsonEncode({
        'predictions': {'No DR': 1.0},
        'top_class': 'No DR',
        'model_version': 'v',
      }),
      'unknown top class': jsonEncode({...goodGradeBody, 'top_class': 'Banana'}),
      'non-numeric probability': jsonEncode({
        ...goodGradeBody,
        'predictions': {...goodGradeBody['predictions']! as Map, 'Mild': 'high'},
      }),
    };
    bad.forEach((name, body) {
      test(name, () async {
        server.replyStatus(200, body);
        final r = await client().grade(payload);
        expect(r, isA<OnlineServerError>());
        expect((r as OnlineServerError).statusCode, 200);
      });
    });
  });

  test('timeout when the server is slow to answer', () async {
    server.handler = (req, res) async {
      await Future<void>.delayed(const Duration(seconds: 3));
      res.statusCode = 200;
      res.write(jsonEncode(goodGradeBody));
    };
    final sw = Stopwatch()..start();
    final r = await client(timeout: const Duration(milliseconds: 400)).grade(payload);
    expect(r, isA<OnlineTimeout>());
    expect(sw.elapsedMilliseconds, lessThan(2500));
  });

  test('the timeout is a TOTAL deadline: headers arrive but the body never finishes', () async {
    server.handler = (req, res) async {
      res.statusCode = 200;
      res.headers.contentType = ContentType.json;
      res.headers.chunkedTransferEncoding = true;
      res.write('{"predictions":'); // start the body ...
      await res.flush();
      await Future<void>.delayed(const Duration(seconds: 3)); // ... then stall
    };
    final sw = Stopwatch()..start();
    final r = await client(timeout: const Duration(milliseconds: 500)).grade(payload);
    expect(r, isA<OnlineTimeout>());
    expect(sw.elapsedMilliseconds, lessThan(2500));
  });

  test('no network: nothing is listening on the port', () async {
    final dead = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final deadBase = 'http://127.0.0.1:${dead.port}';
    await dead.close(force: true);
    expect(await client(base: deadBase).grade(payload), isA<OnlineNoNetwork>());
  });

  test('no network: the host name does not resolve', () async {
    final r = await client(base: 'http://no-such-host.invalid').grade(payload);
    expect(r, isA<OnlineNoNetwork>());
  });

  test('connection dropped mid-request -> no network, not a crash', () async {
    server.handler = (req, res) async {
      final socket = await res.detachSocket(writeHeaders: false);
      socket.destroy();
    };
    final r = await client().grade(payload);
    expect(r, isA<OnlineNoNetwork>());
  });

  test('not configured: an empty key never contacts the server', () async {
    final r = await client(key: '').grade(payload);
    expect(r, isA<OnlineNotConfigured>());
    expect(server.requests, isEmpty);
  });

  test('default configuration (no --dart-define) is "not configured", without crashing', () async {
    final c = OnlineGradingClient();
    expect(c.isConfigured, isFalse);
    expect(await c.grade(payload), isA<OnlineNotConfigured>());
  });
}

