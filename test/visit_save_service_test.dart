import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/services/dr_inference_service.dart';
import 'package:dr_screening_app/services/visit_save_service.dart';
import 'package:dr_screening_app/utils/app_log.dart';

/// The save flow over a REAL temporary SQLite database and real temporary
/// folders; only the failures are injected.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late Directory cacheDir; // plays the app's cache (where image_picker puts its copy)
  late Directory photosDir; // plays <app documents>/retina_images
  late int patientId;
  late File picked; // the picker's temporary copy, inside the cache
  late List<String> online; // image paths online grading was started for
  late List<String> logged; // what the log helper was given

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_save_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    cacheDir = await Directory(p.join(tmp.path, 'cache')).create();
    photosDir = Directory(p.join(tmp.path, 'retina_images')); // created by the copier
    final pickedDir = await Directory(p.join(cacheDir.path, 'a1b2-uuid')).create();
    picked = await File(p.join(pickedDir.path, 'eye.jpg')).writeAsBytes([1, 2, 3, 4]);
    patientId = await DatabaseHelper.instance.insertPatient(
      Patient(name: 'Test Patient', age: 50, gender: 'F', phone: '9000000000', createdAt: '2026-10-18T10:00:00'),
    );
    online = [];
    logged = [];
    AppLog.sink = logged.add;
  });

  tearDown(() async {
    AppLog.sink = (line) {};
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  VisitSaveService service({
    VisitStore? store,
    PhotoCopier? copyPhoto,
    Future<DrPrediction> Function(String)? predict,
    Future<bool> Function(int, String)? startOnline,
  }) =>
      VisitSaveService(
        store: store ?? const DatabaseVisitStore(),
        copyPhoto: copyPhoto ?? (source) => copyPhotoInto(photosDir, source),
        predict: predict ?? (_) async => DrPrediction(label: 'No DR', confidence: 0.97),
        startOnlineGrading: startOnline ??
            (id, path) async {
              online.add(path);
              return true;
            },
        pickerCleaner: PickerCacheCleaner(cacheRoots: () async => [cacheDir.path]),
      );

  Future<VisitSaveResult> save(VisitSaveService s) => s.save(
        patientId: patientId,
        eyeSide: 'L',
        notes: 'n',
        pickedPath: picked.path,
        source: 'captured',
      );

  Future<int> count(String table) async {
    final db = await DatabaseHelper.instance.database;
    return (await db.rawQuery('SELECT COUNT(*) AS c FROM $table')).single['c'] as int;
  }

  List<String> filesIn(Directory d) =>
      d.existsSync() ? d.listSync(recursive: true).whereType<File>().map((f) => f.path).toList() : <String>[];

  /// The "nothing was stored" proof used by every failure test.
  Future<void> expectNothingStored() async {
    expect(await count('visits'), 0, reason: 'no orphan visit');
    expect(await count('images'), 0, reason: 'no orphan image row');
    expect(await count('diagnoses'), 0, reason: 'no diagnosis');
    expect(filesIn(photosDir), isEmpty, reason: 'no orphan photo file');
  }

  group('success', () {
    test('writes visit + image + diagnosis, keeps the copied photo, removes the picker cache copy', () async {
      final r = await save(service());

      expect(r.saved, isTrue);
      expect(r.analysisFailed, isFalse);
      expect(r.prediction!.label, 'No DR');
      expect(r.onlineGradingStarted, isTrue);
      expect(await count('visits'), 1);
      expect(await count('images'), 1);
      expect(await count('diagnoses'), 1);

      expect(File(r.photoPath!).existsSync(), isTrue);
      expect(r.photoPath, startsWith(photosDir.path));
      expect(online, [r.photoPath], reason: 'online grading starts only after the offline result is saved');

      expect(picked.existsSync(), isFalse, reason: 'picker cache copy deleted after the copy succeeded');
      expect(picked.parent.existsSync(), isFalse, reason: 'its emptied <uuid> folder is removed too');
      expect(cacheDir.existsSync(), isTrue, reason: 'the cache folder itself stays');
    });
  });

  group('a failure while saving leaves nothing behind', () {
    test('file copy fails', () async {
      final r = await save(service(copyPhoto: (_) async => throw const FileSystemException('disk full')));

      expect(r.saved, isFalse);
      await expectNothingStored();
      expect(picked.existsSync(), isTrue, reason: 'the picked photo is kept so Save can be pressed again');
      expect(online, isEmpty);
    });

    test('the first database insert fails (after the photo was copied)', () async {
      final r = await save(service(store: _FailingStore(failAt: _Fail.insertVisitWithImage)));

      expect(r.saved, isFalse);
      await expectNothingStored();
      expect(picked.existsSync(), isTrue);
    });

    test('the SECOND insert fails (image row): the visit row is rolled back, and the photo is deleted', () async {
      final db = await DatabaseHelper.instance.database;
      await db.execute(
        "CREATE TRIGGER fail_image_insert BEFORE INSERT ON images BEGIN SELECT RAISE(ABORT, 'simulated failure'); END",
      );

      final r = await save(service());

      expect(r.saved, isFalse);
      await expectNothingStored();
      expect(picked.existsSync(), isTrue);
    });

    test('a failure after the copy removes exactly the copied photo and nothing else in that folder', () async {
      await photosDir.create(recursive: true);
      final bystander = await File(p.join(photosDir.path, 'visit_other.jpg')).writeAsBytes([9]);

      final r = await save(service(store: _FailingStore(failAt: _Fail.insertVisitWithImage)));

      expect(r.saved, isFalse);
      expect(filesIn(photosDir), [bystander.path]);
    });

    test('an unexpected error type (not an Exception) is also contained', () async {
      final r = await save(service(copyPhoto: (_) async => throw StateError('boom')));
      expect(r.saved, isFalse);
      await expectNothingStored();
    });

    test('the technical detail goes to the log helper, and no patient data is in it', () async {
      final r = await save(service(copyPhoto: (_) async => throw const FileSystemException('disk full')));

      expect(r.saved, isFalse);
      final log = logged.join(' | ');
      expect(log, contains('save visit'));
      expect(log, contains('disk full'));
      expect(log, isNot(contains('Test Patient')));
      expect(log, isNot(contains('9000000000')));
    });

    test('a retry after a failure works and stores exactly one visit', () async {
      final s = service(copyPhoto: _failOnce(photosDir));
      final first = await save(s);
      expect(first.saved, isFalse);
      expect(picked.existsSync(), isTrue);

      final second = await save(s);
      expect(second.saved, isTrue);
      expect(await count('visits'), 1);
      expect(await count('images'), 1);
      expect(filesIn(photosDir), hasLength(1));
    });
  });

  group('a failure while analysing keeps the visit', () {
    test('predict fails: visit, image and photo stay; no result; online grading not started', () async {
      final r = await save(service(predict: (_) async => throw Exception('model failed to load: /data/user/0/x/y')));

      expect(r.saved, isTrue);
      expect(r.analysisFailed, isTrue);
      expect(r.prediction, isNull);
      expect(r.onlineGradingStarted, isFalse);
      expect(await count('visits'), 1);
      expect(await count('images'), 1);
      expect(await count('diagnoses'), 0);
      expect(File(r.photoPath!).existsSync(), isTrue);
      expect(online, isEmpty);
      expect(picked.existsSync(), isFalse, reason: 'the photo itself was copied, so the cache copy is still removed');
    });

    test('the diagnosis insert fails: still saved, flagged as an analysis failure', () async {
      final r = await save(service(store: _FailingStore(failAt: _Fail.insertDiagnosis, delegate: const DatabaseVisitStore())));
      expect(r.saved, isTrue);
      expect(r.analysisFailed, isTrue);
      expect(await count('visits'), 1);
      expect(await count('diagnoses'), 0);
    });

    test('analyseExisting later produces the result, once', () async {
      final failed = await save(service(predict: (_) async => throw Exception('no')));
      final db = await DatabaseHelper.instance.database;
      final imageId = (await db.query('images')).single['id'] as int;
      expect(failed.analysisFailed, isTrue);

      final ok = service();
      final again = await ok.analyseExisting(imageId, failed.photoPath!);
      expect(again.failed, isFalse);
      expect(again.prediction!.label, 'No DR');
      expect(await count('diagnoses'), 1);
      expect(online, [failed.photoPath]);

      // running it again does not add a second diagnosis
      final third = await ok.analyseExisting(imageId, failed.photoPath!);
      expect(third.failed, isFalse);
      expect(third.prediction, isNull);
      expect(await count('diagnoses'), 1);
    });

    test('analyseExisting reports a failure without throwing', () async {
      final s = service(predict: (_) async => throw Exception('still broken'));
      final r = await s.analyseExisting(1, '/nowhere.jpg');
      expect(r.failed, isTrue);
    });

    test('an error while starting online grading never affects the saved result', () async {
      final r = await save(service(startOnline: (_, _) async => throw Exception('network stack exploded')));
      expect(r.saved, isTrue);
      expect(r.analysisFailed, isFalse);
      expect(r.onlineGradingStarted, isFalse);
      expect(await count('diagnoses'), 1);
    });
  });

  group('picker cache cleaner', () {
    test('never deletes a file outside the cache (e.g. an original gallery photo)', () async {
      final original = await File(p.join(tmp.path, 'DCIM_original.jpg')).writeAsBytes([1]);
      final cleaner = PickerCacheCleaner(cacheRoots: () async => [cacheDir.path]);

      await cleaner.discard(original.path);

      expect(original.existsSync(), isTrue);
    });

    test('is quiet about a file that is already gone or a path that makes no sense', () async {
      final cleaner = PickerCacheCleaner(cacheRoots: () async => [cacheDir.path]);
      await cleaner.discard(p.join(cacheDir.path, 'missing.jpg'));
      await cleaner.discard('');
      await PickerCacheCleaner(cacheRoots: () async => throw StateError('no cache dir')).discard(picked.path);
      expect(picked.existsSync(), isTrue, reason: 'unknown cache location: delete nothing');
    });

    test('keeps a <uuid> folder that still holds other files', () async {
      final other = await File(p.join(picked.parent.path, 'other.jpg')).writeAsBytes([2]);
      await PickerCacheCleaner(cacheRoots: () async => [cacheDir.path]).discard(picked.path);
      expect(picked.existsSync(), isFalse);
      expect(other.existsSync(), isTrue);
      expect(picked.parent.existsSync(), isTrue);
    });
  });

  group('copyPhotoInto', () {
    test('copies to a unique name that keeps the extension; two copies never collide', () async {
      final a = await copyPhotoInto(photosDir, picked.path);
      final b = await copyPhotoInto(photosDir, picked.path);
      expect(a, isNot(b));
      expect(p.extension(a), '.jpg');
      expect(File(a).readAsBytesSync(), [1, 2, 3, 4]);
    });

    test('a missing source throws and leaves no file in the folder', () async {
      await expectLater(copyPhotoInto(photosDir, p.join(tmp.path, 'nope.jpg')), throwsA(isA<FileSystemException>()));
      expect(filesIn(photosDir), isEmpty);
    });
  });

  group('the transactional insert itself (DatabaseHelper)', () {
    test('both rows are written together', () async {
      final ids = await DatabaseHelper.instance.insertVisitWithImage(
        Visit(patientId: patientId, visitDate: '2026-10-18', eyeSide: 'R'),
        localFilePath: '/x/y.jpg',
        source: 'uploaded',
        timestamp: '2026-10-18T10:00:00',
      );
      final images = await DatabaseHelper.instance.getImagesForVisit(ids.visitId);
      expect(images.single.id, ids.imageId);
      expect(images.single.localFilePath, '/x/y.jpg');
    });
  });
}

PhotoCopier _failOnce(Directory photosDir) {
  var calls = 0;
  return (source) async {
    calls++;
    if (calls == 1) throw const FileSystemException('first attempt fails');
    return copyPhotoInto(photosDir, source);
  };
}

enum _Fail { insertVisitWithImage, insertDiagnosis }

/// A store that fails at one operation (and otherwise behaves like the real one
/// unless it has nothing to delegate to).
class _FailingStore implements VisitStore {
  _FailingStore({required this.failAt, this.delegate});

  final _Fail failAt;
  final VisitStore? delegate;

  @override
  Future<({int visitId, int imageId})> insertVisitWithImage(
    Visit visit, {
    required String localFilePath,
    required String source,
    required String timestamp,
  }) async {
    if (failAt == _Fail.insertVisitWithImage) throw Exception('simulated database failure');
    return delegate!.insertVisitWithImage(visit, localFilePath: localFilePath, source: source, timestamp: timestamp);
  }

  @override
  Future<void> insertDiagnosis(Diagnosis diagnosis) async {
    if (failAt == _Fail.insertDiagnosis) throw Exception('simulated database failure');
    await delegate!.insertDiagnosis(diagnosis);
  }

  @override
  Future<bool> hasDiagnosis(int imageId) async => delegate?.hasDiagnosis(imageId) ?? false;
}
