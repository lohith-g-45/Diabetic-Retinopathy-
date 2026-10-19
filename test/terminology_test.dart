import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// One vocabulary for the doctor: the result computed on the phone is the **on-device** result (screening);
/// the one from the server is the **online** result (detailed grading). The word "offline" is only used for the
/// state of the connection ("works offline", "the phone also looks offline"), never for a result.
void main() {
  final uiFiles = [
    ...Directory('lib/screens').listSync(recursive: true),
    ...Directory('lib/widgets').listSync(recursive: true),
  ].whereType<File>().where((f) => f.path.endsWith('.dart')).toList();

  /// Text inside string literals only (comments and code are ignored).
  Iterable<(String file, String text)> literals() sync* {
    final literal = RegExp(r''''((?:[^'\\\n]|\\.)*)'|"((?:[^"\\\n]|\\.)*)"''');
    for (final f in uiFiles) {
      for (final line in f.readAsLinesSync()) {
        if (line.trimLeft().startsWith('//')) continue;
        for (final m in literal.allMatches(line)) {
          yield (f.path.replaceAll('\\', '/'), m.group(1) ?? m.group(2) ?? '');
        }
      }
    }
  }

  test('no user-facing text calls a result "offline"', () {
    // connection-state phrases that are fine
    final allowed = [RegExp(r'works offline'), RegExp(r'looks offline'), RegExp(r'if you are offline', caseSensitive: false)];
    final hits = <String>[];
    for (final (file, rawText) in literals()) {
      final text = rawText.replaceAll(RegExp(r'\$\{?\w+\}?'), ''); // names of interpolated variables are not text
      if (!RegExp('offline', caseSensitive: false).hasMatch(text)) continue;
      if (text.contains('about-offline-model')) continue; // a widget key, not text
      if (allowed.any((a) => a.hasMatch(text))) continue;
      hits.add('$file: "$text"');
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
  });

  test('the words for the two tiers are used, in their agreed forms', () {
    final all = literals().map((l) => l.$2).join('\n');
    expect(all, contains('On-device screening'));
    expect(all, contains('on-device'));
    expect(all, contains('Online detailed grading'));
    expect(all, contains('Detailed grading (online)'));
    // never the older mixed-up wordings
    for (final old in ['offline result', 'Offline result', 'offline screening', 'Offline screening', 'online screening', 'Online screening', 'offline grading']) {
      expect(all, isNot(contains(old)), reason: old);
    }
  });

  test('"Eye:" is always followed by a written-out side', () {
    final bad = <String>[];
    for (final (file, text) in literals()) {
      if (text.contains('Eye: \${') && !text.contains('eyeLabel(')) bad.add('$file: $text');
    }
    expect(bad, isEmpty, reason: bad.join('\n'));
  });
}
