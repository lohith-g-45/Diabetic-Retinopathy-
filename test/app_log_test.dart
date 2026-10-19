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

  test('a database error is logged without its SQL statement or parameters (patient data)', () {
    AppLog.debugModeOverride = true;
    final dbError = Exception(
      'SqfliteFfiException(sqlite_error: 1811, constraint failed (code 1811)\n'
      '  Causing statement: INSERT INTO patients (name, phone) VALUES (?, ?), parameters: Asha Rao, 9000000001, firebase-uid-123)\n'
      "  sql 'INSERT INTO patients ...' args [Asha Rao, 9000000001]",
    );
    AppLog.w('save new patient', error: dbError);
    final out = lines.join(' | ');
    expect(out, contains('constraint failed'));
    expect(out, isNot(contains('Asha Rao')));
    expect(out, isNot(contains('9000000001')));
    expect(out, isNot(contains('firebase-uid-123')));
    expect(out, isNot(contains('INSERT INTO')));
  });

  test('file paths are replaced by a placeholder', () {
    AppLog.debugModeOverride = true;
    AppLog.w('delete photo file', error: "PathAccessException: Cannot delete file, path = 'C:\\data\\retina_images\\visit_1.jpg' (OS Error)");
    final out = lines.join(' | ');
    expect(out, contains('Cannot delete file'));
    expect(out, contains('path = <path>'));
    expect(out, isNot(contains('retina_images')));
    expect(out, isNot(contains('visit_1')));
  });

  test('a very long error message is cut short', () {
    AppLog.debugModeOverride = true;
    AppLog.w('op', error: 'x' * 1000);
    expect(lines.single.length, lessThan(260));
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
