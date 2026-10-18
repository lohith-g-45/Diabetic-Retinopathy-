import 'package:flutter/foundation.dart';

/// The app's only logging entry point.
///
/// * Debug builds: prints one line per call.
/// * Release and profile builds: does nothing at all (no output, no buffering).
///
/// PRIVACY RULE FOR CALLERS: log what went wrong technically (an operation name
/// and the exception), never patient data. Do not pass a patient's name, phone,
/// age, notes, diagnosis, confidence or any other result, and do not build a
/// message from them. Ids and file paths are also best left out. This helper
/// cannot check that; reviewers must.
class AppLog {
  const AppLog._();

  /// Tests replace this to capture output; the default prints with [debugPrint].
  @visibleForTesting
  static void Function(String line) sink = debugPrint;

  /// Tests set this to simulate a release build; null means "use kDebugMode".
  @visibleForTesting
  static bool? debugModeOverride;

  static bool get _enabled => debugModeOverride ?? kDebugMode;

  /// [where] names the operation (for example `save visit`); [error] and
  /// [stack] are the technical detail.
  static void w(String where, {Object? error, StackTrace? stack}) {
    if (!_enabled) return;
    final detail = error == null ? '' : ' - $error';
    sink('[DR] $where$detail');
    if (stack != null) sink(stack.toString());
  }
}
