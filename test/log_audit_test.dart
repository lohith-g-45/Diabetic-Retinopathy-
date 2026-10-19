import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A source-level audit of everything that can reach a log:
///  * nothing in lib/ prints except the logging helper (lib/utils/app_log.dart);
///  * every AppLog.w call names the operation with a plain string literal, never with
///    interpolated values (so a patient's name, phone, id or result cannot be built into a message).
/// Errors passed as `error:` are cut to their first line and stripped of SQL by the helper itself
/// (see app_log_test.dart).
void main() {
  final dartFiles = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  String code(File f) {
    // drop comment lines so documentation that mentions print() is not a hit
    return f
        .readAsLinesSync()
        .where((l) => !l.trimLeft().startsWith('//'))
        .join('\n');
  }

  bool isHelper(File f) => f.path.replaceAll('\\', '/').endsWith('lib/utils/app_log.dart');

  test('only the logging helper prints', () {
    final offenders = <String>[];
    final patterns = {
      'print(': RegExp(r'(?<![A-Za-z0-9_.$])print\('),
      'debugPrint(': RegExp(r'debugPrint\('),
      'developer.log': RegExp(r'developer\.log\('),
      'stdout/stderr': RegExp(r'\b(stdout|stderr)\.(write|writeln)\('),
      'debugPrintStack': RegExp(r'debugPrintStack\('),
      'dumpErrorToConsole': RegExp(r'dumpErrorToConsole'),
    };
    for (final f in dartFiles.where((f) => !isHelper(f))) {
      final text = code(f);
      patterns.forEach((name, re) {
        if (re.hasMatch(text)) offenders.add('${f.path}: $name');
      });
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('every AppLog.w call starts with a plain string literal (no interpolation)', () {
    // the first argument must be a single- or double-quoted literal
    final call = RegExp('AppLog\\.w\\(\\s*(\'(?:[^\'\\\\]|\\\\.)*\'|"(?:[^"\\\\]|\\\\.)*")');
    final anyCall = RegExp(r'AppLog\.w\(');
    final bad = <String>[];
    var total = 0;
    for (final f in dartFiles.where((f) => !isHelper(f))) {
      final text = code(f);
      final calls = anyCall.allMatches(text).length;
      total += calls;
      final good = call.allMatches(text).where((m) => !m.group(1)!.contains(r'$')).length;
      if (good != calls) bad.add('${f.path}: $calls call(s), $good with a plain literal');
    }
    expect(total, greaterThan(10), reason: 'the audit must actually find the call sites');
    expect(bad, isEmpty, reason: bad.join('\n'));
  });

  test('log messages never mention patient fields by name', () {
    final fieldWords = RegExp(r"AppLog\.w\(\s*'[^']*\b(name|phone|age|gender|confidence|prediction|diagnosis|notes)\b[^']*'", caseSensitive: false);
    final hits = <String>[];
    for (final f in dartFiles.where((f) => !isHelper(f))) {
      for (final m in fieldWords.allMatches(code(f))) {
        hits.add('${f.path}: ${m.group(0)}');
      }
    }
    // operation names like "reload patient" or "delete all data" are fine; field names are not
    expect(hits, isEmpty, reason: hits.join('\n'));
  });
}
