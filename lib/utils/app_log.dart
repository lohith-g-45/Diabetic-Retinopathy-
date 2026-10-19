import 'package:flutter/foundation.dart';

/// The app's only logging entry point.
///
/// * Debug builds: prints one line per call.
/// * Release and profile builds: does nothing at all (no output, no buffering).
///
/// PRIVACY RULE FOR CALLERS: log what went wrong technically (an operation name
/// and the exception), never patient data. As a second line of defence only the
/// first line of an error is printed, and SQL statements/parameters are cut off. Do not pass a patient's name, phone,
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
    final detail = error == null ? '' : ' - ${_describe(error)}';
    sink('[DR] $where$detail');
    if (stack != null) sink(stack.toString());
  }

  /// Only the first line of the error, cut off before any SQL detail and capped
  /// in length. Database exceptions carry the statement AND its parameters
  /// (a patient's name, phone, ...) after the first line; those must never be
  /// printed.
  static String _describe(Object error) {
    var text = error.toString().split('\n').first;
    for (final marker in const ['Causing statement', ' sql ', 'args [', 'parameters:']) {
      final at = text.indexOf(marker);
      if (at >= 0) text = text.substring(0, at);
    }
    // file paths are not logged either (dart:io puts them in its messages as `path = '...'`)
    text = text.replaceAllMapped(RegExp("path = '[^']*'"), (_) => 'path = <path>');
    text = text.trim();
    if (text.length > 200) text = '${text.substring(0, 200)}...';
    return text.isEmpty ? error.runtimeType.toString() : text;
  }
}
