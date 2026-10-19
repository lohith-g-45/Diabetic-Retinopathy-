import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/screens/dashboard_screen.dart';
import 'package:dr_screening_app/screens/patient_detail_screen.dart';
import 'package:dr_screening_app/screens/visit_detail_screen.dart';
import 'package:dr_screening_app/utils/eye_label.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_search_order_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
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

  final db = DatabaseHelper.instance;

  Future<int> add(String name, String phone) => db.insertPatient(Patient(name: name, age: 50, gender: 'Female', phone: phone, createdAt: 't'));

  group('searchPatients (name or phone)', () {
    setUp(() async {
      await add('Asha Rao', '+91 98765 43210');
      await add('Ravi Kumar', '(040) 2345-6789');
      await add('Meena Shah', '9000000003');
      await add('100% Real_Name', '1112223333');
    });

    Future<List<String>> names(String q) async => (await db.searchPatients(q)).map((p) => p.name).toList();

    test('empty or blank returns everybody', () async {
      expect(await names(''), hasLength(4));
      expect(await names('   '), hasLength(4));
    });

    test('by part of the name, any case', () async {
      expect(await names('asha'), ['Asha Rao']);
      expect(await names('KUMAR'), ['Ravi Kumar']);
      expect(await names('a'), ['Asha Rao', 'Ravi Kumar', 'Meena Shah', '100% Real_Name']);
    });

    test('by part of the phone number, as typed', () async {
      expect(await names('9000000003'), ['Meena Shah']);
      expect(await names('0000'), ['Meena Shah']);
      expect(await names('(040)'), ['Ravi Kumar']);
    });

    test('by digits, ignoring spaces, dashes, dots and brackets in the stored number', () async {
      expect(await names('9876543210'), ['Asha Rao']);
      expect(await names('98765 43210'), ['Asha Rao']);
      expect(await names('040 2345 6789'), ['Ravi Kumar']);
      expect(await names('2345-6789'), ['Ravi Kumar']);
      expect(await names('919876'), ['Asha Rao']);
    });

    test('fewer than three digits are not turned into a number search (too loose), but still match as text', () async {
      expect(await names('90'), ['Meena Shah'], reason: 'matches the phone text "9000000003"');
      expect(await names('12'), ['100% Real_Name'], reason: 'plain text "12" appears in that phone only');
    });

    test('the characters % and _ are matched literally, never as wildcards', () async {
      expect(await names('%'), ['100% Real_Name']);
      expect(await names('_'), ['100% Real_Name']);
      expect(await names('0% R'), ['100% Real_Name']);
    });

    test('no match gives an empty list', () async {
      expect(await names('zzz'), isEmpty);
      expect(await names('12345678901'), isEmpty);
    });

    test('a quote in the query cannot break the search', () async {
      expect(await names("'; DROP TABLE patients; --"), isEmpty);
      expect(await db.getAllPatients(), hasLength(4));
    });
  });

  group('visits newest first', () {
    test('by visit date, then by id; the default stays oldest first', () async {
      final pid = await add('A Patient', '9000000000');
      Future<int> visit(String date, String eye) => db.insertVisit(Visit(patientId: pid, visitDate: date, eyeSide: eye));
      final a = await visit('2026-09-01', 'L');
      final b = await visit('2026-10-15', 'R');
      final c = await visit('2026-08-20', 'L');
      final d = await visit('2026-10-15', 'L'); // same date as b, entered later

      expect((await db.getVisitsForPatient(pid, newestFirst: true)).map((v) => v.id), [d, b, a, c]);
      expect((await db.getVisitsForPatient(pid)).map((v) => v.id), [a, b, c, d]);
    });
  });

  test('eye labels', () {
    expect(eyeLabel('L'), 'Left (L)');
    expect(eyeLabel('R'), 'Right (R)');
    expect(eyeLabel('?'), '?');
  });

  group('on screen', () {
    Future<void> settle(WidgetTester tester, {bool Function()? until, int rounds = 30}) async {
      for (var i = 0; i < rounds; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
        if (until != null && until()) return;
      }
    }

    Future<void> show(WidgetTester tester, Widget home) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: home));
    }

    testWidgets('the patient list finds people by name or by phone number, and says so in the hint', (tester) async {
      await tester.runAsync(() async {
        await add('Asha Rao', '+91 98765 43210');
        await add('Ravi Kumar', '(040) 2345-6789');
      });
      await show(tester, DashboardScreen(currentEmail: () => 'd@example.com', signOut: () async {}));
      await settle(tester, until: () => find.text('Asha Rao').evaluate().isNotEmpty);
      expect(find.text('Search by name or phone number'), findsOneWidget);
      expect(find.text('Asha Rao'), findsOneWidget);
      expect(find.text('Ravi Kumar'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '2345 6789');
      await settle(tester, until: () => find.text('Asha Rao').evaluate().isEmpty);
      expect(find.text('Ravi Kumar'), findsOneWidget);
      expect(find.text('Asha Rao'), findsNothing);

      await tester.enterText(find.byType(TextField), 'asha');
      await settle(tester, until: () => find.text('Ravi Kumar').evaluate().isEmpty);
      expect(find.text('Asha Rao'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'nobody');
      await settle(tester, until: () => find.text('No patients match your search.').evaluate().isNotEmpty);
      expect(find.text('No patients match your search.'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '');
      await settle(tester, until: () => find.text('Asha Rao').evaluate().isNotEmpty && find.text('Ravi Kumar').evaluate().isNotEmpty);
      expect(find.text('Ravi Kumar'), findsOneWidget);
    });

    testWidgets('the patient screen lists visits newest first, each with a clear eye label', (tester) async {
      final patient = (await tester.runAsync(() async {
        final pid = await add('A Patient', '9000000000');
        await db.insertVisit(Visit(patientId: pid, visitDate: '2026-09-01', eyeSide: 'L', notes: 'oldest'));
        await db.insertVisit(Visit(patientId: pid, visitDate: '2026-10-15', eyeSide: 'R', notes: 'newest'));
        await db.insertVisit(Visit(patientId: pid, visitDate: '2026-09-20', eyeSide: 'L', notes: 'middle'));
        return db.getPatient(pid);
      }))!;
      await show(tester, PatientDetailScreen(patient: patient));
      await settle(tester, until: () => find.text('newest').evaluate().isNotEmpty);

      final y = {for (final n in ['newest', 'middle', 'oldest']) n: tester.getTopLeft(find.text(n)).dy};
      expect(y['newest']!, lessThan(y['middle']!));
      expect(y['middle']!, lessThan(y['oldest']!));
      expect(find.text('15 Oct 2026 — Eye: Right (R)'), findsOneWidget);
      expect(find.text('20 Sep 2026 — Eye: Left (L)'), findsOneWidget);
      expect(find.text('1 Sep 2026 — Eye: Left (L)'), findsOneWidget);

      // let each row finish loading its photo and result before the test ends (no query left in flight)
      await settle(tester, rounds: 10);
      await tester.pumpWidget(const SizedBox());
      await settle(tester, rounds: 4);
    });

    testWidgets('the visit screen title uses the same label', (tester) async {
      final visit = (await tester.runAsync(() async {
        final pid = await add('A Patient', '9000000000');
        final vid = await db.insertVisit(Visit(patientId: pid, visitDate: '2026-10-15', eyeSide: 'R'));
        final imgId = await db.insertImage(ImageRecord(visitId: vid, localFilePath: p.join(tmp.path, 'x.jpg'), source: 'captured', timestamp: 't'));
        await db.insertDiagnosis(Diagnosis(imageId: imgId, prediction: 'No DR', confidence: 0.9, modelVersion: 'm'));
        return (await db.getVisitsForPatient(pid)).single;
      }))!;
      await show(tester, VisitDetailScreen(visit: visit));
      await settle(tester, until: () => find.text('No DR').evaluate().isNotEmpty);
      expect(find.text('15 Oct 2026 — Eye: Right (R)'), findsOneWidget);
    });
  });
}
