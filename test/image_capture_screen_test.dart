import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/screens/image_capture_screen.dart';
import 'package:dr_screening_app/services/dr_inference_service.dart';
import 'package:dr_screening_app/services/visit_save_service.dart';
import 'package:dr_screening_app/utils/app_log.dart';

/// The real New Visit screen over a real temporary database and real temporary
/// folders; the camera/picker, the permission request and the failures are injected.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late Directory cacheDir;
  late Directory photosDir;
  late Patient patient;
  late List<String> logged;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_capture_screen_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    cacheDir = await Directory(p.join(tmp.path, 'cache')).create();
    photosDir = Directory(p.join(tmp.path, 'retina_images'));
    final id = await DatabaseHelper.instance.insertPatient(
      Patient(name: 'Test Patient', age: 50, gender: 'F', phone: '9000000000', createdAt: '2026-10-18T10:00:00'),
    );
    patient = Patient(id: id, name: 'Test Patient', age: 50, gender: 'F', phone: '9000000000', createdAt: '2026-10-18T10:00:00');
    logged = [];
    AppLog.sink = logged.add;
  });

  tearDown(() async {
    AppLog.sink = (line) {};
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    // Windows can hold a file for a moment after the last use: retry the cleanup
    for (var i = 0; i < 10; i++) {
      try {
        if (await tmp.exists()) await tmp.delete(recursive: true);
        break;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  /// A photo as image_picker leaves it: inside the cache, in a <uuid> folder.
  File pickerFile(String uuid) {
    final dir = Directory(p.join(cacheDir.path, uuid))..createSync();
    return File(p.join(dir.path, 'eye.jpg'))..writeAsBytesSync(_tinyPng);
  }

  VisitSaveService service({
    PhotoCopier? copyPhoto,
    VisitStore? store,
    Future<DrPrediction> Function(String)? predict,
  }) =>
      VisitSaveService(
        store: store ?? const DatabaseVisitStore(),
        copyPhoto: copyPhoto ?? (source) => copyPhotoInto(photosDir, source),
        predict: predict ?? (_) async => DrPrediction(label: 'Referable DR', confidence: 0.91),
        startOnlineGrading: (_, _) async => false,
        pickerCleaner: PickerCacheCleaner(cacheRoots: () async => [cacheDir.path]),
      );

  /// Real I/O completes in real time, widget tests run on fake time: alternate
  /// the two until [until] holds.
  Future<void> settle(WidgetTester tester, {bool Function()? until, int rounds = 60}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50)); // also lets route animations run
      if (until != null && until()) return;
    }
  }

  Future<void> openScreen(
    WidgetTester tester, {
    required VisitSaveService saveService,
    required Future<XFile?> Function(ImageSource) pickImage,
    Future<PermissionStatus> Function(Permission)? requestPermission,
  }) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<bool>(
                    builder: (_) => ImageCaptureScreen(
                      patient: patient,
                      saveService: saveService,
                      pickImage: pickImage,
                      requestPermission: requestPermission ?? (_) async => PermissionStatus.granted,
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<int> count(WidgetTester tester, String table) async {
    return (await tester.runAsync(() async {
      final db = await DatabaseHelper.instance.database;
      return (await db.rawQuery('SELECT COUNT(*) AS c FROM $table')).single['c'] as int;
    }))!;
  }

  List<String> photoFiles() =>
      photosDir.existsSync() ? photosDir.listSync(recursive: true).whereType<File>().map((f) => f.path).toList() : [];

  final saveButton = find.widgetWithText(FilledButton, 'Save');

  Future<void> pickWithCamera(WidgetTester tester) async {
    await tester.tap(find.text('Capture Photo'));
    await tester.pump();
    await tester.pump();
  }

  /// "Nothing was stored, and the button works again."
  Future<void> expectFailedCleanly(WidgetTester tester, {required File picked}) async {
    expect(find.text(kSaveFailedMessage), findsOneWidget);
    expect(find.byType(ImageCaptureScreen), findsOneWidget, reason: 'the doctor stays on the screen');
    expect(tester.widget<FilledButton>(saveButton).onPressed, isNotNull, reason: 'Save is enabled again');
    expect(find.text('Saving...'), findsNothing);
    expect(await count(tester, 'visits'), 0, reason: 'no orphan visit');
    expect(await count(tester, 'images'), 0, reason: 'no orphan image row');
    expect(photoFiles(), isEmpty, reason: 'no orphan photo file');
    expect(picked.existsSync(), isTrue, reason: 'the picked photo is kept so Save can be tried again');
    expect(find.textContaining('Exception'), findsNothing);
    expect(find.textContaining('simulated'), findsNothing);
  }

  group('a save that fails leaves nothing behind and re-enables Save', () {
    testWidgets('the photo copy fails', (tester) async {
      final picked = pickerFile('u1');
      await openScreen(
        tester,
        saveService: service(copyPhoto: (_) async => throw const FileSystemException('simulated: disk full')),
        pickImage: (_) async => XFile(picked.path),
      );
      await pickWithCamera(tester);

      await tester.tap(saveButton);
      await settle(tester, until: () => find.text(kSaveFailedMessage).evaluate().isNotEmpty);

      await expectFailedCleanly(tester, picked: picked);
      expect(logged.join(' | '), contains('disk full'), reason: 'the technical detail went to the log helper');
    });

    testWidgets('the first database insert fails (after the photo was copied)', (tester) async {
      final picked = pickerFile('u2');
      await openScreen(
        tester,
        saveService: service(store: _FailingInsertStore()),
        pickImage: (_) async => XFile(picked.path),
      );
      await pickWithCamera(tester);

      await tester.tap(saveButton);
      await settle(tester, until: () => find.text(kSaveFailedMessage).evaluate().isNotEmpty);

      await expectFailedCleanly(tester, picked: picked);
    });

    testWidgets('the SECOND insert (image row) fails: the visit row is rolled back', (tester) async {
      await tester.runAsync(() async {
        final db = await DatabaseHelper.instance.database;
        await db.execute(
          "CREATE TRIGGER fail_image_insert BEFORE INSERT ON images BEGIN SELECT RAISE(ABORT, 'simulated failure'); END",
        );
      });
      final picked = pickerFile('u3');
      await openScreen(tester, saveService: service(), pickImage: (_) async => XFile(picked.path));
      await pickWithCamera(tester);

      await tester.tap(saveButton);
      await settle(tester, until: () => find.text(kSaveFailedMessage).evaluate().isNotEmpty);

      await expectFailedCleanly(tester, picked: picked);
    });

    testWidgets('after a failure the doctor can press Save again and it works', (tester) async {
      final picked = pickerFile('u4');
      var calls = 0;
      await openScreen(
        tester,
        saveService: service(
          copyPhoto: (source) async {
            if (++calls == 1) throw const FileSystemException('first attempt fails');
            return copyPhotoInto(photosDir, source);
          },
        ),
        pickImage: (_) async => XFile(picked.path),
      );
      await pickWithCamera(tester);

      await tester.tap(saveButton);
      await settle(tester, until: () => find.text(kSaveFailedMessage).evaluate().isNotEmpty);
      expect(await count(tester, 'visits'), 0);

      await tester.tap(saveButton);
      await settle(tester, until: () => find.text('Referable DR').evaluate().isNotEmpty);
      expect(find.text('Referable DR'), findsOneWidget, reason: 'the result dialog');
      expect(await count(tester, 'visits'), 1);
      expect(await count(tester, 'images'), 1);
    });
  });

  group('a save that works', () {
    testWidgets('shows the result, stores everything, pops back, and the picker cache copy is gone', (tester) async {
      final picked = pickerFile('u5');
      await openScreen(tester, saveService: service(), pickImage: (_) async => XFile(picked.path));
      await pickWithCamera(tester);

      await tester.tap(saveButton);
      await settle(tester, until: () => find.text('Referable DR').evaluate().isNotEmpty);
      expect(find.textContaining('Confidence: 91.0%'), findsOneWidget);
      expect(find.textContaining('not a clinical diagnosis'), findsOneWidget);

      await tester.tap(find.text('OK'));
      await settle(tester, until: () => find.byType(ImageCaptureScreen).evaluate().isEmpty);

      expect(find.byType(ImageCaptureScreen), findsNothing, reason: 'back on the previous screen');
      expect(await count(tester, 'visits'), 1);
      expect(await count(tester, 'diagnoses'), 1);
      expect(photoFiles(), hasLength(1));
      await settle(tester, rounds: 4);
      expect(picked.existsSync(), isFalse, reason: 'picker cache copy removed after the copy succeeded');
    });
  });

  group('an analysis failure shows a plain message', () {
    testWidgets('no exception text and no file path on screen; the visit stays saved without a result', (tester) async {
      final picked = pickerFile('u6');
      await openScreen(
        tester,
        saveService: service(
          predict: (path) async => throw Exception('Failed to load model at /data/user/0/com.example/secret.tflite'),
        ),
        pickImage: (_) async => XFile(picked.path),
      );
      await pickWithCamera(tester);

      await tester.tap(saveButton);
      await settle(tester, until: () => find.text(kAnalysisFailedMessage).evaluate().isNotEmpty);

      await settle(tester, until: () => find.byType(ImageCaptureScreen).evaluate().isEmpty, rounds: 20);
      expect(find.text(kAnalysisFailedMessage), findsOneWidget, reason: 'the snackbar survives the screen closing');
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('/data'), findsNothing);
      expect(find.textContaining('tflite'), findsNothing);
      expect(find.textContaining('analysis failed:'), findsNothing, reason: 'the old raw-text message is gone');

      expect(await count(tester, 'visits'), 1, reason: 'the visit is still saved');
      expect(await count(tester, 'images'), 1);
      expect(await count(tester, 'diagnoses'), 0, reason: 'no result stored');
      expect(photoFiles(), hasLength(1));
      expect(logged.join(' | '), contains('secret.tflite'), reason: 'the detail went to the log helper only');
    });
  });

  group('the picker fails', () {
    testWidgets('camera: no camera / picker crash gives a plain message, no raw text, and the screen keeps working',
        (tester) async {
      await openScreen(
        tester,
        saveService: service(),
        pickImage: (_) async => throw PlatformException(code: 'no_available_camera', message: 'No cameras available for taking pictures.'),
      );

      await tester.tap(find.text('Capture Photo'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Could not open the camera. Please try again.'), findsOneWidget);
      expect(find.textContaining('no_available_camera'), findsNothing);
      expect(find.textContaining('PlatformException'), findsNothing);
      expect(find.text('No image selected yet'), findsOneWidget);
      expect(tester.widget<FilledButton>(saveButton).onPressed, isNotNull);
      expect(logged.join(' | '), contains('no_available_camera'));
    });

    testWidgets('gallery: a picker failure gives its own plain message', (tester) async {
      await openScreen(
        tester,
        saveService: service(),
        pickImage: (_) async => throw StateError('picker exploded'),
      );

      await tester.tap(find.text('Upload from Gallery'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Could not open the photo picker. Please try again.'), findsOneWidget);
      expect(find.textContaining('exploded'), findsNothing);
    });

    testWidgets('the permission request itself throwing is handled too', (tester) async {
      await openScreen(
        tester,
        saveService: service(),
        pickImage: (_) async => null,
        requestPermission: (_) async => throw StateError('permission plugin failed'),
      );

      await tester.tap(find.text('Capture Photo'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Could not open the camera. Please try again.'), findsOneWidget);
    });

    testWidgets('cancelling the picker is not an error', (tester) async {
      await openScreen(tester, saveService: service(), pickImage: (_) async => null);

      await tester.tap(find.text('Capture Photo'));
      await tester.pump();
      await tester.pump();

      expect(find.byType(SnackBar), findsNothing);
      expect(find.text('No image selected yet'), findsOneWidget);
    });
  });

  group('leaving with unsaved work asks first', () {
    testWidgets('nothing picked and no notes: leaves at once, no question', (tester) async {
      await openScreen(tester, saveService: service(), pickImage: (_) async => null);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('leave-dialog')), findsNothing);
      expect(find.byType(ImageCaptureScreen), findsNothing);
    });

    testWidgets('a picked photo: asks; "Keep editing" stays and keeps the photo', (tester) async {
      final picked = pickerFile('l1');
      await openScreen(tester, saveService: service(), pickImage: (_) async => XFile(picked.path));
      await pickWithCamera(tester);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('leave-dialog')), findsOneWidget);
      expect(find.text('Discard this visit?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('leave-keep')));
      await tester.pumpAndSettle();

      expect(find.byType(ImageCaptureScreen), findsOneWidget);
      expect(find.byKey(const Key('leave-dialog')), findsNothing);
      expect(picked.existsSync(), isTrue);
    });

    testWidgets('a picked photo: "Discard" leaves, and nothing was saved', (tester) async {
      final picked = pickerFile('l2');
      await openScreen(tester, saveService: service(), pickImage: (_) async => XFile(picked.path));
      await pickWithCamera(tester);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('leave-discard')));
      await tester.pumpAndSettle();

      expect(find.byType(ImageCaptureScreen), findsNothing);
      expect(await count(tester, 'visits'), 0);
    });

    testWidgets('typed notes alone also count as unsaved', (tester) async {
      await openScreen(tester, saveService: service(), pickImage: (_) async => null);
      await tester.enterText(find.widgetWithText(TextField, 'Notes (optional)'), 'left eye looked red');
      await tester.pump();

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('leave-dialog')), findsOneWidget);
    });

    testWidgets('after a successful save the screen closes without asking', (tester) async {
      final picked = pickerFile('l3');
      await openScreen(tester, saveService: service(), pickImage: (_) async => XFile(picked.path));
      await pickWithCamera(tester);

      await tester.tap(saveButton);
      await settle(tester, until: () => find.text('Referable DR').evaluate().isNotEmpty);
      await tester.tap(find.text('OK'));
      await settle(tester, until: () => find.byType(ImageCaptureScreen).evaluate().isEmpty);

      expect(find.byKey(const Key('leave-dialog')), findsNothing);
      expect(find.byType(ImageCaptureScreen), findsNothing);
    });

    testWidgets('after a FAILED save the work is still unsaved, so leaving still asks', (tester) async {
      final picked = pickerFile('l4');
      await openScreen(
        tester,
        saveService: service(copyPhoto: (_) async => throw const FileSystemException('simulated: disk full')),
        pickImage: (_) async => XFile(picked.path),
      );
      await pickWithCamera(tester);
      await tester.tap(saveButton);
      await settle(tester, until: () => find.text(kSaveFailedMessage).evaluate().isNotEmpty);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('leave-dialog')), findsOneWidget);
    });
  });

  group('permissions: only the camera asks', () {
    testWidgets('the gallery never requests any permission and works', (tester) async {
      final picked = pickerFile('p1');
      final asked = <Permission>[];
      await openScreen(
        tester,
        saveService: service(),
        pickImage: (_) async => XFile(picked.path),
        requestPermission: (permission) async {
          asked.add(permission);
          return PermissionStatus.denied; // even a phone that would deny everything must not block the gallery
        },
      );

      await tester.tap(find.text('Upload from Gallery'));
      await tester.pump();
      await tester.pump();

      expect(asked, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text('No image selected yet'), findsNothing, reason: 'the photo was taken over');
    });

    testWidgets('the camera asks for the camera permission, and goes ahead when it is granted', (tester) async {
      final picked = pickerFile('p2');
      final asked = <Permission>[];
      await openScreen(
        tester,
        saveService: service(),
        pickImage: (_) async => XFile(picked.path),
        requestPermission: (permission) async {
          asked.add(permission);
          return PermissionStatus.granted;
        },
      );

      await pickWithCamera(tester);

      expect(asked, [Permission.camera]);
      expect(find.text('No image selected yet'), findsNothing);
    });

    testWidgets('a denied camera permission: plain message, the picker is never opened, nothing is saved', (tester) async {
      var pickerCalls = 0;
      await openScreen(
        tester,
        saveService: service(),
        pickImage: (_) async {
          pickerCalls++;
          return null;
        },
        requestPermission: (_) async => PermissionStatus.denied,
      );

      await tester.tap(find.text('Capture Photo'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Camera permission is required to take a photo.'), findsOneWidget);
      expect(find.text('Settings'), findsNothing, reason: 'it can still be asked again, so no Settings shortcut yet');
      expect(pickerCalls, 0);
      expect(find.text('No image selected yet'), findsOneWidget);
    });

    testWidgets('a permanently denied camera permission offers a way to open the phone settings', (tester) async {
      await openScreen(
        tester,
        saveService: service(),
        pickImage: (_) async => null,
        requestPermission: (_) async => PermissionStatus.permanentlyDenied,
      );

      await tester.tap(find.text('Capture Photo'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Camera permission is required to take a photo.'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
    });
  });

  group('the picker cache copy does not pile up', () {
    testWidgets('leaving the screen without saving removes the picked photo', (tester) async {
      final picked = pickerFile('u7');
      await openScreen(tester, saveService: service(), pickImage: (_) async => XFile(picked.path));
      await pickWithCamera(tester);
      expect(picked.existsSync(), isTrue);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('leave-discard'))); // "Discard this visit?"
      await tester.pumpAndSettle();
      await settle(tester, until: () => !picked.existsSync(), rounds: 20);

      expect(find.byType(ImageCaptureScreen), findsNothing);
      expect(picked.existsSync(), isFalse);
      expect(await count(tester, 'visits'), 0);
    });

    testWidgets('picking a second photo removes the first one\'s cache copy', (tester) async {
      final first = pickerFile('u8');
      final second = pickerFile('u9');
      final queue = [first, second];
      await openScreen(tester, saveService: service(), pickImage: (_) async => XFile(queue.removeAt(0).path));

      await pickWithCamera(tester);
      await pickWithCamera(tester);
      await settle(tester, until: () => !first.existsSync(), rounds: 20);

      expect(first.existsSync(), isFalse);
      expect(second.existsSync(), isTrue, reason: 'the photo now shown is kept');
    });

    testWidgets('a photo outside the cache (the user\'s original) is never deleted', (tester) async {
      final original = File(p.join(tmp.path, 'DCIM_original.jpg'))..writeAsBytesSync(_tinyPng);
      await openScreen(tester, saveService: service(), pickImage: (_) async => XFile(original.path));
      await pickWithCamera(tester);

      await tester.tap(saveButton);
      await settle(tester, until: () => find.text('Referable DR').evaluate().isNotEmpty);
      await tester.tap(find.text('OK'));
      await settle(tester, until: () => find.byType(ImageCaptureScreen).evaluate().isEmpty);

      expect(original.existsSync(), isTrue);
      expect(await count(tester, 'visits'), 1);
    });
  });
}

/// A real, decodable 4x4 image, so the preview widget has nothing to complain about.
final List<int> _tinyPng = img.encodePng(img.Image(width: 4, height: 4));

class _FailingInsertStore implements VisitStore {
  @override
  Future<({int visitId, int imageId})> insertVisitWithImage(
    Visit visit, {
    required String localFilePath,
    required String source,
    required String timestamp,
  }) async =>
      throw Exception('simulated database failure');

  @override
  Future<void> insertDiagnosis(Diagnosis diagnosis) async {}

  @override
  Future<bool> hasDiagnosis(int imageId) async => false;
}
