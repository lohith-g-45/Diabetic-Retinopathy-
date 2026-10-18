import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../config/online_config.dart';

/// The five classes the server returns, in severity order.
const List<String> onlineClassNames = ['No DR', 'Mild', 'Moderate', 'Severe', 'Proliferative'];

/// Typed outcome of one grading request. The request outcome is the only thing
/// that decides success or failure; nothing here is inferred from a
/// connectivity check.
sealed class OnlineGradeResult {
  const OnlineGradeResult();
}

class OnlineGradeSuccess extends OnlineGradeResult {
  const OnlineGradeSuccess({
    required this.probabilities,
    required this.topClass,
    required this.modelVersion,
  });

  /// All five classes -> probability.
  final Map<String, double> probabilities;
  final String topClass;
  final String modelVersion;
}

/// HTTP 401: the server key is wrong or missing.
class OnlineUnauthorized extends OnlineGradeResult {
  const OnlineUnauthorized();
}

/// HTTP 400: the server could not read the uploaded image.
class OnlineBadImage extends OnlineGradeResult {
  const OnlineBadImage();
}

/// HTTP 413: over the server's size limit (15 MiB or 13 megapixels).
class OnlineTooLarge extends OnlineGradeResult {
  const OnlineTooLarge();
}

/// Any other HTTP status, or a 200 whose body is not the expected shape.
class OnlineServerError extends OnlineGradeResult {
  const OnlineServerError({this.statusCode, this.detail});
  final int? statusCode;
  final String? detail;
}

/// The whole request did not finish within the total time allowed.
class OnlineTimeout extends OnlineGradeResult {
  const OnlineTimeout();
}

/// The connection could not be made or broke (offline, DNS failure, refused,
/// TLS failure, dropped connection).
class OnlineNoNetwork extends OnlineGradeResult {
  const OnlineNoNetwork();
}

/// No server key was supplied at build time (DR_API_KEY).
class OnlineNotConfigured extends OnlineGradeResult {
  const OnlineNotConfigured();
}

/// Uploads one photo copy to POST {base}/predict (multipart field "file",
/// header X-API-Key) and returns a typed result. Never throws for expected
/// failures and never retries by itself.
class OnlineGradingClient {
  OnlineGradingClient({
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

  Future<OnlineGradeResult> grade(Uint8List jpegBytes) async {
    if (!isConfigured) return const OnlineNotConfigured();

    final client = _clientFactory();
    try {
      // One total deadline for connect + upload + server wake-up + response.
      return await _send(client, jpegBytes).timeout(
        timeout,
        onTimeout: () => const OnlineTimeout(),
      );
    } on TimeoutException {
      return const OnlineTimeout();
    } on SocketException {
      return const OnlineNoNetwork();
    } on HandshakeException {
      return const OnlineNoNetwork();
    } on http.ClientException {
      return const OnlineNoNetwork();
    } on HttpException {
      return const OnlineNoNetwork();
    } on TlsException {
      return const OnlineNoNetwork();
    } catch (e) {
      return OnlineServerError(detail: 'unexpected: ${e.runtimeType}');
    } finally {
      client.close(); // also tears down a request that timed out
    }
  }

  Future<OnlineGradeResult> _send(http.Client client, Uint8List jpegBytes) async {
    final uri = Uri.parse('${baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl}/predict');
    final request = http.MultipartRequest('POST', uri)
      ..headers['X-API-Key'] = _apiKey
      ..files.add(http.MultipartFile.fromBytes('file', jpegBytes, filename: 'photo.jpg'));

    final streamed = await client.send(request);
    final response = await http.Response.fromStream(streamed);
    return _interpret(response.statusCode, response.bodyBytes);
  }

  OnlineGradeResult _interpret(int status, List<int> bodyBytes) {
    switch (status) {
      case 200:
        return _parseSuccess(bodyBytes);
      case 401:
        return const OnlineUnauthorized();
      case 400:
        return const OnlineBadImage();
      case 413:
        return const OnlineTooLarge();
      default:
        return OnlineServerError(statusCode: status);
    }
  }

  OnlineGradeResult _parseSuccess(List<int> bodyBytes) {
    try {
      final body = jsonDecode(utf8.decode(bodyBytes));
      if (body is! Map) return const OnlineServerError(statusCode: 200, detail: 'unexpected body');
      final predictions = body['predictions'];
      final topClass = body['top_class'];
      final modelVersion = body['model_version'];
      if (predictions is! Map || topClass is! String || modelVersion is! String) {
        return const OnlineServerError(statusCode: 200, detail: 'missing fields');
      }
      final probabilities = <String, double>{};
      for (final name in onlineClassNames) {
        final v = predictions[name];
        if (v is! num) return OnlineServerError(statusCode: 200, detail: 'missing class $name');
        probabilities[name] = v.toDouble();
      }
      if (!probabilities.containsKey(topClass)) {
        return const OnlineServerError(statusCode: 200, detail: 'unknown top class');
      }
      return OnlineGradeSuccess(
        probabilities: probabilities,
        topClass: topClass,
        modelVersion: modelVersion,
      );
    } catch (_) {
      return const OnlineServerError(statusCode: 200, detail: 'unparseable body');
    }
  }
}
