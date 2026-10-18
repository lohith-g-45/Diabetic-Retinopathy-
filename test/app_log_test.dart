import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/utils/app_log.dart';

void main() {
  final lines = <String>[];

  setUp(() {
    lines.clear();
    AppLog.sink = lines.add;
  });

  tearDown(() {
    AppLog.debugModeOverride = null;
    AppLog.sink = (line) {};
  });

  test('debug mode prints the operation and the technical detail', () {
    AppLog.debugModeOverride = true;
    AppLog.w('save visit', error: StateError('disk full'));
    expect(lines, hasLength(1));
    expect(lines.single, contains('save visit'));
    expect(lines.single, contains('disk full'));
  });

  test('a stack trace is printed as a second line only when given', () {
    AppLog.debugModeOverride = true;
    AppLog.w('op');
    expect(lines, hasLength(1));
    AppLog.w('op', error: 'x', stack: StackTrace.current);
    expect(lines, hasLength(3));
  });

  test('release mode prints nothing at all', () {
    AppLog.debugModeOverride = false;
    AppLog.w('save visit', error: StateError('disk full'), stack: StackTrace.current);
    expect(lines, isEmpty);
  });

  test('with no override the helper follows the build mode (tests run in debug)', () {
    AppLog.debugModeOverride = null;
    AppLog.w('op');
    expect(lines, hasLength(1));
  });
}
