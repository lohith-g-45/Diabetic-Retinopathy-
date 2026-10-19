import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dr_screening_app/db/database_helper.dart';
import 'package:dr_screening_app/models/diagnosis.dart';
import 'package:dr_screening_app/models/image_record.dart';
import 'package:dr_screening_app/models/patient.dart';
import 'package:dr_screening_app/models/visit.dart';
import 'package:dr_screening_app/services/cache_sweeper.dart';
import 'package:dr_screening_app/services/data_wipe_service.dart';

const _uuid = '123e4567-e89b-12d3-a456-426614174000';

/// "Delete all data on this phone": a real temporary database, real temporary photo and cache folders.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tmp;
  late Directory photos;
  late Directory cache;
  var resets = 0;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dr_wipe_test');
    DatabaseHelper.testDbPath = p.join(tmp.path, 'test.db');
    photos = await Directory(p.join(tmp.path, 'retina_images')).create();
    cache = await Directory(p.join(tmp.path, 'cache')).create();
    resets = 0;
  });

  tearDown(() async {
    await DatabaseHelper.instance.close();
    DatabaseHelper.testDbPath = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  DataWipeService service() => DataWipeService(
        photosDirectory: () async => photos,
        sweeper: CacheSweeper(cacheDir: () async => cache),
        resetInMemoryState: () => resets++,
      );

  Future<Map<String, int>> counts() async {
    final db = await DatabaseHelper.instance.database;
    final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'android_%'");
    return {
      for (final t in tables) t['name'] as String: (await db.rawQuery('SELECT COUNT(*) AS c FROM "${t['name']}"')).single['c'] as int,
    };
  }

  /// Two patients with visits, photos and results, settings rows, a stray photo and cache leftovers.
  Future<void> seedEverything() async {
    final db = DatabaseHelper.instance;
    for (final name in ['alice', 'bob']) {
      final pid = await db.insertPatient(Patient(name: name, age: 50, gender: 'Female', phone: '9000000000', createdAt: 't'));
      final vid = await db.insertVisit(Visit(patientId: pid, visitDate: '2026-10-18', eyeSide: 'L'));
      final file = File(p.join(photos.path, '$name.jpg'))..writeAsBytesSync([1]);
      final iid = await db.insertImage(ImageRecord(visitId: vid, localFilePath: file.path, source: 'captured', timestamp: 't'));
      await db.insertDiagnosis(Diagnosis(imageId: iid, prediction: 'No DR', confidence: 0.9, modelVersion: 'm'));
    }
    await db.setSetting('online_grading_enabled', '1');
    await db.setSetting('online_grading_notice_ack', '1');
    File(p.join(photos.path, 'stray_without_row.jpg')).writeAsBytesSync([2]); // a photo no row points at
    Directory(p.join(photos.path, 'nested')).createSync();
    File(p.join(photos.path, 'nested', 'x.jpg')).writeAsBytesSync([3]);
    File(p.join(cache.path, '$_uuid/leftover.jpg')).createSync(recursive: true);
    File(p.join(cache.path, 'scaled_leftover.jpg')).writeAsBytesSync([4]);
    File(p.join(cache.path, 'unrelated.txt')).writeAsBytesSync([5]);
  }

  test('deletes every row of every table, every photo file, the photo folder and the cache leftovers', () async {
    await seedEverything();
    final before = await counts();
    expect(before.values.where((c) => c > 0), isNotEmpty);
    expect(before['patients'], 2);
    expect(before['app_settings'], 2);

    final result = await service().wipeAll();

    expect(result.complete, isTrue);
    final after = await counts();
    expect(after.keys.toSet(), before.keys.toSet(), reason: 'the schema stays');
    for (final entry in after.entries) {
      expect(entry.value, 0, reason: 'table ${entry.key} must be empty');
    }
    expect(photos.existsSync(), isFalse, reason: 'photo folder removed, with the stray file and nested folder');
    expect(Directory(p.join(cache.path, _uuid)).existsSync(), isFalse);
    expect(File(p.join(cache.path, 'scaled_leftover.jpg')).existsSync(), isFalse);
    expect(File(p.join(cache.path, 'unrelated.txt')).existsSync(), isTrue, reason: 'only picker leftovers are swept');
    expect(resets, 1, reason: 'in-memory per-image state is reset');
  });

  test('the app works normally afterwards and ids are not reused', () async {
    await seedEverything();
    final db = DatabaseHelper.instance;
    final oldMax = (await (await db.database).rawQuery('SELECT MAX(id) AS m FROM patients')).single['m'] as int;

    await service().wipeAll();

    final newId = await db.insertPatient(Patient(name: 'new', age: 30, gender: 'Male', phone: '1', createdAt: 't'));
    expect(newId, greaterThan(oldMax), reason: 'a new patient never gets an old id');
    expect(await db.getSetting('online_grading_enabled'), isNull, reason: 'settings are back to defaults (switch off)');
    expect((await db.getAllPatients()).single.name, 'new');
  });

  test('wiping an empty phone is fine', () async {
    final result = await service().wipeAll();
    expect(result.complete, isTrue);
    expect((await counts()).values.every((c) => c == 0), isTrue);
  });

  test('if the database part fails NOTHING is changed: no rows, no files, no reset', () async {
    await seedEverything();
    final db = await DatabaseHelper.instance.database;
    await db.execute("CREATE TRIGGER block_wipe BEFORE DELETE ON patients BEGIN SELECT RAISE(ABORT, 'simulated failure'); END");
    final before = await counts();

    await expectLater(service().wipeAll(), throwsA(anything));

    expect(await counts(), before, reason: 'the transaction rolled back');
    expect(File(p.join(photos.path, 'alice.jpg')).existsSync(), isTrue);
    expect(File(p.join(photos.path, 'stray_without_row.jpg')).existsSync(), isTrue);
    expect(File(p.join(cache.path, 'scaled_leftover.jpg')).existsSync(), isTrue);
    expect(resets, 0);
  });

  test('a photo that cannot be deleted is reported, and the records are still gone',
      () async {
    await seedEverything();
    final locked = File(p.join(photos.path, 'alice.jpg'));
    final handle = locked.openSync(mode: FileMode.append); // Windows refuses to delete an open file

    final WipeResult result;
    try {
      result = await service().wipeAll();
    } finally {
      handle.closeSync();
    }

    expect((await counts())['patients'], 0);
    expect(result.complete, isFalse);
    expect(result.photoFilesFailed, 1);
  }, skip: Platform.isWindows ? false : 'deleting an open file only fails on Windows');

  test('does not sign anybody out: the service has no dependency on authentication', () {
    // Documented decision: the doctor stays signed in (see DataWipeService). A source-level guard:
    final source = File('lib/services/data_wipe_service.dart').readAsStringSync();
    expect(source, isNot(contains('auth_service')));
    expect(source, isNot(contains('signOut')));
  });
}
