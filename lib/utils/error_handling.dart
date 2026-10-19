import 'dart:async';

import 'package:flutter/material.dart';

import 'app_log.dart';

/// What a user sees when a screen cannot be built. Fixed text: no exception message, no stack, no file path.
const String kFriendlyErrorTitle = 'Something went wrong';
const String kFriendlyErrorBody = 'This screen could not be shown. Please go back and try again.';

/// What a user sees when the app itself could not start.
const String kStartupErrorTitle = 'The app could not start';
const String kStartupErrorBody =
    'Please close the app and open it again. If this keeps happening, restart the phone.';

/// Connects Flutter's error reporting to the logging helper, and replaces the red error screen with a
/// plain one. Call once, early in `main`, inside the guarded zone.
///
/// * [FlutterError.onError] receives errors thrown while building, laying out or painting widgets;
/// * [ErrorWidget.builder] decides what is drawn in place of a widget that failed to build;
/// * [reportZoneError] (used by `runZonedGuarded`) receives every other uncaught error, such as a failed
///   `Future` nobody awaited.
/// Details go to [AppLog] (debug builds only); nothing is shown to the user except the fixed text above.
void installErrorHandlers() {
  FlutterError.onError = (details) {
    AppLog.w('flutter framework error', error: details.exception, stack: details.stack);
  };
  ErrorWidget.builder = (details) {
    AppLog.w('widget build error', error: details.exception, stack: details.stack);
    return const FriendlyErrorView();
  };
}

/// The handler for `runZonedGuarded`.
void reportZoneError(Object error, StackTrace stack) {
  AppLog.w('uncaught error', error: error, stack: stack);
}

/// Runs [body] so that any error it (or anything it starts) leaves uncaught is logged instead of crashing.
void runGuarded(Future<void> Function() body) {
  runZonedGuarded(body, reportZoneError);
}

/// Shown in place of a widget that could not be built.
class FriendlyErrorView extends StatelessWidget {
  const FriendlyErrorView({super.key});

  @override
  Widget build(BuildContext context) {
    // Deliberately no Theme/MediaQuery assumptions: this can be drawn where very little exists yet.
    return Container(
      key: const Key('friendly-error'),
      color: const Color(0xFFF5F5F5),
      padding: const EdgeInsets.all(16),
      alignment: Alignment.center,
      child: const Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 40, color: Color(0xFF9E9E9E)),
            SizedBox(height: 8),
            Text(
              kFriendlyErrorTitle,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF212121), decoration: TextDecoration.none),
            ),
            SizedBox(height: 4),
            Text(
              kFriendlyErrorBody,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: Color(0xFF424242), decoration: TextDecoration.none),
            ),
          ],
        ),
      ),
    );
  }
}
