import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dr_screening_app/services/cache_sweeper.dart';

const _uuid = '123e4567-e89b-12d3-a456-426614174000';
const _uuid2 = 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE';

void main() {
  group('which names are image_picker leftovers (pure)', () {
    test('folders: only a UUID', () {
      expect(CacheSweeper.isLeftover(_uuid, isDirectory: true), isTrue);
      expect(CacheSweeper.isLeftover(_uuid2, isDirectory: true), isTrue);
      for (final other in ['image_picker', 'libCachedImageData', 'scaled_x', '123e4567-e89b-12d3-a456', '$_uuid-extra', 'x$_uuid', '']) {
        expect(CacheSweeper.isLeftover(other, isDirectory: true), isFalse, reason: other);
      }
    });

    test('files: scaled_* and the camera temp name <uuid><digits>.<image extension>', () {
      expect(CacheSweeper.isLeftover('scaled_eye.jpg', isDirectory: false), isTrue);
      expect(CacheSweeper.isLeftover('scaled_', isDirectory: false), isTrue);
      expect(CacheSweeper.isLeftover('${_uuid}8472916301.jpg', isDirectory: false), isTrue);
      expect(CacheSweeper.isLeftover('${_uuid}8472916301.PNG', isDirectory: false), isTrue);
      for (final other in [
        'scaledeye.jpg', // no underscore
        'my_scaled_eye.jpg',
        '$_uuid.jpg', // no digits: not a createTempFile name
        '${_uuid}123.txt',
        '${_uuid}123',
        'image_picker_abc.jpg',
        'eye.jpg',
        '.nomedia',
      ]) {
        expect(CacheSweeper.isLeftover(other, isDirectory: false), isFalse, reason: other);
      }
    });

    test('a UUID-looking FILE name without the camera pattern is not a leftover, a scaled_ FOLDER is not either', () {
      expect(CacheSweeper.isLeftover(_uuid, isDirectory: false), isFalse);
      expect(CacheSweeper.isLeftover('scaled_dir', isDirectory: true), isFalse);
    });
  });

  group('sweep', () {
    late Directory tmp;
    late Directory cache;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('dr_sweeper_test');
      cache = await Directory(p.join(tmp.path, 'cache')).create();
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    File write(String relative, [List<int> bytes = const [1, 2, 3]]) {
      final f = File(p.join(cache.path, relative));
      f.parent.createSync(recursive: true);
      return f..writeAsBytesSync(bytes);
    }

    CacheSweeper sweeper() => CacheSweeper(cacheDir: () async => cache);

    test('removes UUID folders (with their content), scaled_ files and camera temp files', () async {
      final folderPhoto = write('$_uuid/eye.jpg');
      write('$_uuid2/sub/deeper.jpg');
      final scaled = write('scaled_eye.jpg');
      final camera = write('${_uuid}5550123.jpg');

      final result = await sweeper().sweep();

      expect(result.folders, 2);
      expect(result.files, 2);
      expect(folderPhoto.existsSync(), isFalse);
      expect(Directory(p.join(cache.path, _uuid)).existsSync(), isFalse);
      expect(Directory(p.join(cache.path, _uuid2)).existsSync(), isFalse);
      expect(scaled.existsSync(), isFalse);
      expect(camera.existsSync(), isFalse);
      expect(cache.existsSync(), isTrue, reason: 'the cache folder itself stays');
    });

    test('leaves EVERYTHING else alone', () async {
      final keep = <File>[
        write('flutter_log.txt'),
        write('image_picker_abc.jpg'),
        write('eye.jpg'),
        write('$_uuid.jpg'),
        write('libCachedImageData/data.bin'),
        write('some_folder/$_uuid/inside.jpg'), // a UUID folder NESTED in another folder: not top level
        write('not-a-uuid-folder/x.jpg'),
        write('my_scaled_x.jpg'),
      ];
      write('$_uuid/gone.jpg');

      final result = await sweeper().sweep();

      expect(result.total, 1, reason: 'only the one UUID folder');
      for (final f in keep) {
        expect(f.existsSync(), isTrue, reason: '${p.relative(f.path, from: cache.path)} must be untouched');
      }
    });

    test('sweeping twice, or an empty cache, is fine', () async {
      write('scaled_a.jpg');
      expect((await sweeper().sweep()).total, 1);
      expect((await sweeper().sweep()).total, 0);
    });

    test('a missing cache folder or a failing lookup returns nothing and never throws', () async {
      final missing = CacheSweeper(cacheDir: () async => Directory(p.join(tmp.path, 'nope')));
      expect((await missing.sweep()).total, 0);
      final broken = CacheSweeper(cacheDir: () async => throw StateError('no path provider'));
      expect((await broken.sweep()).total, 0);
      final none = CacheSweeper(cacheDir: () async => null);
      expect((await none.sweep()).total, 0);
    });

    test('a symbolic link with a leftover name is not followed or deleted through', () async {
      final outside = await Directory(p.join(tmp.path, 'outside')).create();
      final precious = File(p.join(outside.path, 'precious.jpg'))..writeAsBytesSync([9]);
      try {
        await Link(p.join(cache.path, _uuid)).create(outside.path);
      } on FileSystemException {
        return; // creating symlinks needs a privilege on some systems: nothing to test then
      }

      await sweeper().sweep();

      expect(precious.existsSync(), isTrue, reason: 'the target of a link must never be touched');
    });
  });
}
