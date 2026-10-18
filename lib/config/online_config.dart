/// Build-time configuration for online detailed grading.
///
/// Nothing here is stored in the repo: the server key is supplied when the app
/// is built or run, e.g.
///
///   flutter run --dart-define=DR_API_KEY=`key` [--dart-define=DR_API_BASE=`url`]
///
/// Without a key the app still works fully offline; online grading just
/// reports "not configured".
class OnlineConfig {
  const OnlineConfig._();

  /// Secret. Empty unless passed with --dart-define=DR_API_KEY=...
  static const String apiKey = String.fromEnvironment('DR_API_KEY');

  /// Not secret. Override with --dart-define=DR_API_BASE=...
  static const String baseUrl = String.fromEnvironment(
    'DR_API_BASE',
    defaultValue: 'https://dr-backend-ywyw.onrender.com',
  );

  static bool get isConfigured => apiKey.isNotEmpty;

  /// Total time allowed for one grading request (connect + upload + the
  /// server possibly waking from sleep + response). The free server can take
  /// about a minute to wake, and a large upload 8-25 s on top.
  static const Duration requestTimeout = Duration(seconds: 100);
}
