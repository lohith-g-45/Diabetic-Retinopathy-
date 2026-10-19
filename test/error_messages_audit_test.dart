import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/consent/consent_text.dart';
import 'package:dr_screening_app/db/database_codec.dart';
import 'package:dr_screening_app/db/encryption_migrator.dart';
import 'package:dr_screening_app/db/encryption_service.dart';
import 'package:dr_screening_app/screens/about_screen.dart';
import 'package:dr_screening_app/services/consent_service.dart';
import 'package:dr_screening_app/services/online_grading_service.dart';
import 'package:dr_screening_app/services/visit_save_service.dart';
import 'package:dr_screening_app/utils/error_handling.dart';
import 'package:dr_screening_app/widgets/online_grading_card.dart';

/// "No raw exception text or file path ever reaches the screen."
///
/// Two layers: (1) a source scan of every screen and widget for code that would put an exception, a
/// stack trace or a library message into the UI; (2) a scan of every fixed error / status message the app
/// can show, for anything that looks like a technical message.
void main() {
  final uiFiles = [
    ...Directory('lib/screens').listSync(recursive: true),
    ...Directory('lib/widgets').listSync(recursive: true),
    File('lib/utils/error_handling.dart'),
  ].whereType<File>().where((f) => f.path.endsWith('.dart')).toList();

  String code(File f) => f.readAsLinesSync().where((l) => !l.trimLeft().startsWith('//')).join('\n');

  group('source scan of screens and widgets', () {
    final forbidden = <String, RegExp>{
      r'interpolating the caught error ($e / ${e})': RegExp(r'\$e\b|\$\{e[\.\}]'),
      r'interpolating an error object ($error / $exception)': RegExp(r'\$\{?(error|exception|err)\b'),
      r'interpolating a stack trace': RegExp(r'\$\{?(st|stack|stackTrace|trace)\b'),
      'reading a library error message (e.message / e.details / e.code shown)': RegExp(r'\b(e|error|exception|err)\.(message|details|toString\(\))'),
      'showing snapshot.error': RegExp(r'snapshot\.error\b(?!\s*\))'),
      'runtimeType in the UI': RegExp(r'\.runtimeType'),
      'a stack trace object': RegExp(r'\bStackTrace\b'),
    };
    // utils/error_handling.dart takes a StackTrace in order to LOG it; it never draws one
    bool allowed(File f, String rule) => rule == 'a stack trace object' && f.path.replaceAll('\\', '/').endsWith('utils/error_handling.dart');

    for (final entry in forbidden.entries) {
      test('no screen or widget does: ${entry.key}', () {
        final hits = <String>[];
        for (final f in uiFiles) {
          final lines = code(f).split('\n');
          if (allowed(f, entry.key)) continue;
          for (var i = 0; i < lines.length; i++) {
            final line = lines[i];
            if (line.contains('AppLog.')) continue; // logging is allowed to take the error; it never reaches the UI
            if (line.contains('catch (') || line.contains('} on ')) continue; // the catch clause itself
            if (entry.value.hasMatch(line)) hits.add('${f.path}: ${line.trim()}');
          }
        }
        expect(hits, isEmpty, reason: hits.join('\n'));
      });
    }

    test('the scan really looks at the screens (it found the files)', () {
      expect(uiFiles.length, greaterThanOrEqualTo(15));
    });

    test('every catch in a screen either logs through AppLog or deliberately ignores the error', () {
      final unlogged = <String>[];
      for (final f in uiFiles) {
        final text = code(f);
        for (final m in RegExp(r'catch \((\w+)(?:, (\w+))?\) \{([^}]*)\}').allMatches(text)) {
          final body = m.group(3)!;
          final name = m.group(1)!;
          final usesIt = RegExp('\\b$name\\b').hasMatch(body);
          final logs = body.contains('AppLog.');
          // the caught object may only be used for logging; and a body that does not log must not use it either
          if (usesIt && !logs) unlogged.add('${f.path}: catch ($name) uses the error without AppLog: ${body.trim().split('\n').first}');
        }
      }
      expect(unlogged, isEmpty, reason: unlogged.join('\n'));
    });
  });

  group('every fixed message the app can show looks like plain language', () {
    bool looksTechnical(String s) {
      final lower = s.toLowerCase();
      const markers = [
        'exception', 'error:', 'stacktrace', 'stack trace', 'package:', '.dart', 'null check', 'nosuchmethod', "type '",
        'sqliteexception', 'databaseexception', 'socketexception', 'platformexception', '/data/', 'file://', '\\users\\',
        'errno', 'dart:', 'instance of', '#0',
      ];
      return markers.any(lower.contains) || RegExp(r'[A-Za-z]:\\').hasMatch(s) || RegExp(r'\b0x[0-9a-f]{4,}\b').hasMatch(lower);
    }

    final messages = <String, String>{
      'kSaveFailedMessage': kSaveFailedMessage,
      'kAnalysisFailedMessage': kAnalysisFailedMessage,
      'kNoSignedInUserMessage': kNoSignedInUserMessage,
      'kConsentSaveFailedMessage': kConsentSaveFailedMessage,
      'kFriendlyErrorTitle': kFriendlyErrorTitle,
      'kFriendlyErrorBody': kFriendlyErrorBody,
      'kStartupErrorTitle': kStartupErrorTitle,
      'kStartupErrorBody': kStartupErrorBody,
      'AboutScreen.disclaimer': AboutScreen.disclaimer,
      'AboutScreen.dataNote': AboutScreen.dataNote,
      for (final f in OnlineFailure.values)
        'onlineFailureMessage($f)': onlineFailureMessage(OnlineGradingState.failed(f, statusCode: f == OnlineFailure.serverError ? 503 : null)),
      for (final s in EncryptionStatus.values)
        for (final r in [null, EncryptionReason.keyMissing, EncryptionReason.wrongKey, EncryptionReason.keystoreUnavailable, EncryptionReason.migrationFailed, EncryptionReason.verificationFailed])
          'EncryptionService.describe($s, $r)': EncryptionService.describe(_plan(s, r)),
      'blockedMessage(key_missing)': EncryptionService.blockedMessage(EncryptionReason.keyMissing),
      'blockedMessage(wrong_key)': EncryptionService.blockedMessage(EncryptionReason.wrongKey),
      for (final p in kConsentParagraphs) 'consent paragraph: ${p.substring(0, 24)}': p,
    };

    for (final entry in messages.entries) {
      test(entry.key, () {
        expect(entry.value, isNotEmpty);
        expect(looksTechnical(entry.value), isFalse, reason: entry.value);
      });
    }

    test('the checker itself catches technical text (so the tests above mean something)', () {
      for (final bad in [
        "Saved, but analysis failed: Exception: Could not decode image at /data/user/0/x/y.jpg",
        'SqfliteDatabaseException(sqlite_error: 1)',
        "type 'Null' is not a subtype of type 'String'",
        r'C:\Users\x\file.db',
        'PlatformException(no_available_camera)',
        '#0 main (package:dr/main.dart:1)',
      ]) {
        expect(looksTechnical(bad), isTrue, reason: bad);
      }
    });
  });
}

DatabasePlan _plan(EncryptionStatus s, String? r) =>
    DatabasePlan(path: 'x', codec: const PlainSqfliteCodec(), status: s, reason: r);
