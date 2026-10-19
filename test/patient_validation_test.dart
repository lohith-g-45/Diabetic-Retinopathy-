import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/screens/add_patient_screen.dart';
import 'package:dr_screening_app/services/consent_service.dart';
import 'package:dr_screening_app/utils/patient_validation.dart';

void main() {
  group('name', () {
    test('accepts ordinary and unusual names', () {
      for (final ok in ['Asha Rao', 'Li', "D'Souza", 'Mary-Ann O’Neil', 'Venkataramanan Subramaniam Iyer-Krishnamurthy', 'Ana María', 'Nguyễn Văn A']) {
        expect(validatePatientName(ok), isNull, reason: ok);
      }
    });

    test('refuses empty, one letter and over 100 characters', () {
      expect(validatePatientName(null), 'Enter patient name');
      expect(validatePatientName('   '), 'Enter patient name');
      expect(validatePatientName('A'), 'The name is too short');
      expect(validatePatientName(' A '), 'The name is too short');
      expect(validatePatientName('x' * 100), isNull);
      expect(validatePatientName('x' * 101), contains('too long'));
    });
  });

  group('age', () {
    test('1 to 120 inclusive', () {
      for (final ok in ['1', '5', '54', '99', '120', ' 54 ']) {
        expect(validatePatientAge(ok), isNull, reason: ok);
      }
    });

    test('refuses 0, 121, empty, and anything that is not a whole number', () {
      expect(validatePatientAge(''), 'Enter the age');
      expect(validatePatientAge(null), 'Enter the age');
      for (final bad in ['0', '121', '500', '-3', '12.5', 'abc', '1e2', '٣٠']) {
        expect(validatePatientAge(bad), 'Enter an age between 1 and 120', reason: bad);
      }
    });
  });

  group('phone', () {
    test('accepts the usual ways of writing a number (7 to 15 digits)', () {
      for (final ok in ['9000000001', '+91 98765 43210', '(040) 2345-6789', '040.2345.6789', '+1-202-555-0143', '1234567', '123456789012345', ' 98765 43210 ']) {
        expect(validatePatientPhone(ok), isNull, reason: ok);
      }
    });

    test('refuses empty, too short, too long and anything with letters', () {
      expect(validatePatientPhone(''), 'Enter phone number');
      expect(validatePatientPhone('   '), 'Enter phone number');
      for (final short in ['123', '123456', '+91 12 34']) {
        expect(validatePatientPhone(short), 'Enter a valid phone number (7 to 15 digits)', reason: short);
      }
      expect(validatePatientPhone('1234567890123456'), 'Enter a valid phone number (7 to 15 digits)');
      for (final letters in ['98765abcde', 'call me', '9876543210x', '98765#43210']) {
        expect(validatePatientPhone(letters), contains('may only contain digits'), reason: letters);
      }
    });
  });

  group('the form', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    late Directory tmp;
    Object? popped;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('dr_validation_form_test');
      DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
      popped = null;
    });

    tearDown(() async {
      await DatabaseHelper.instance.close();
      DatabaseHelper.testDbPath = null;
      for (var i = 0; i < 10; i++) {
        try {
          if (await tmp.exists()) await tmp.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    });

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async => popped = await Navigator.of(context).push<Object?>(
                  MaterialPageRoute(builder: (_) => AddPatientScreen(consentService: ConsentService(currentUid: () => 'uid'))),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    /// The text field underneath a labelled form field (TextFormField itself does not expose its keyboard type).
    EditableText field(WidgetTester tester, String label) =>
        tester.widget<EditableText>(find.descendant(of: find.widgetWithText(TextFormField, label), matching: find.byType(EditableText)));
    Future<void> type(WidgetTester tester, String label, String text) async {
      await tester.enterText(find.widgetWithText(TextFormField, label), text);
      await tester.pump();
    }

    String typed(WidgetTester tester, String label) => field(tester, label).controller.text;

    testWidgets('sensible keyboards', (tester) async {
      await open(tester);
      expect(field(tester, 'Name').keyboardType, TextInputType.name);
      expect(field(tester, 'Age').keyboardType, TextInputType.number);
      expect(field(tester, 'Phone').keyboardType, TextInputType.phone);
    });

    testWidgets('age takes digits only, at most three', (tester) async {
      await open(tester);
      await type(tester, 'Age', 'a1b2c3d4');
      expect(typed(tester, 'Age'), '123');
    });

    testWidgets('phone takes digits and + - ( ) . and spaces, not letters', (tester) async {
      await open(tester);
      await type(tester, 'Phone', '+91 (98765) 43-210 ext.9 abc');
      expect(typed(tester, 'Phone'), '+91 (98765) 43-210 .9 ');
    });

    testWidgets('the messages appear under the fields, and nothing is saved', (tester) async {
      await open(tester);
      await type(tester, 'Name', 'A');
      await type(tester, 'Age', '0');
      await type(tester, 'Phone', '123');

      await tester.tap(find.byKey(const Key('save-without-consent')));
      await tester.pump();

      expect(find.text('The name is too short'), findsOneWidget);
      expect(find.text('Enter an age between 1 and 120'), findsOneWidget);
      expect(find.text('Enter a valid phone number (7 to 15 digits)'), findsOneWidget);
      expect(popped, isNull);
      final rows = await tester.runAsync(() async => (await DatabaseHelper.instance.database).query('patients'));
      expect(rows, isEmpty);
    });

    testWidgets('a valid form with a formatted number saves, with the number as typed', (tester) async {
      await open(tester);
      await type(tester, 'Name', 'Asha Rao');
      await type(tester, 'Age', '54');
      await type(tester, 'Phone', '+91 98765 43210');

      await tester.tap(find.byKey(const Key('save-without-consent')));
      for (var i = 0; i < 20 && popped == null; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(popped, isNotNull);
      final rows = await tester.runAsync(() async => (await DatabaseHelper.instance.database).query('patients'));
      expect(rows!.single['phone'], '+91 98765 43210');
      expect(rows.single['age'], 54);
    });
  });
}
