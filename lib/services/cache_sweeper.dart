import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../utils/app_log.dart';

class SweepResult {
  const SweepResult({this.files = 0, this.folders = 0});

  final int files;
  final int folders;

  int get total => files + folders;
}

/// Deletes the temporary copies that image_picker leaves in the app's cache
/// folder, and NOTHING else.
///
/// What image_picker_android 0.8.13+19 leaves behind (read from its source):
///  * a folder named with a random UUID for every gallery pick (the picked photo is
///    copied into it);
///  * `scaled_<name>` files, the re-compressed copy made for `imageQuality`;
///  * for a camera capture, a temp file named `<uuid><digits>.jpg`.
/// These are patient photographs, so they must not pile up. The plugin itself only
/// schedules an unreliable `deleteOnExit`.
///
/// Only entries directly inside the cache folder that match these exact patterns are
/// removed; symbolic links are never followed; every other file or folder in the cache
/// is left alone. Runs at app start, after a successful save and when the capture screen
/// is left. It never throws.
class CacheSweeper {
  CacheSweeper({Future<Directory?> Function()? cacheDir}) : _cacheDir = cacheDir ?? _defaultCacheDir;

  static final CacheSweeper instance = CacheSweeper();

  final Future<Directory?> Function() _cacheDir;

  static Future<Directory?> _defaultCacheDir() => getTemporaryDirectory();

  static const String _hex = r'[0-9a-fA-F]';
  static final RegExp _uuidFolder = RegExp('^$_hex{8}-$_hex{4}-$_hex{4}-$_hex{4}-$_hex{12}\$');
  static final RegExp _cameraTemp =
      RegExp('^$_hex{8}-$_hex{4}-$_hex{4}-$_hex{4}-$_hex{12}\\d+\\.(jpg|jpeg|png)\$', caseSensitive: false);

  /// True if an entry with this [name] is an image_picker leftover. Pure, for tests.
  static bool isLeftover(String name, {required bool isDirectory}) {
    if (isDirectory) return _uuidFolder.hasMatch(name);
    return name.startsWith('scaled_') || _cameraTemp.hasMatch(name);
  }

  Future<SweepResult> sweep() async {
    var files = 0;
    var folders = 0;
    try {
      final dir = await _cacheDir();
      if (dir == null || !await dir.exists()) return const SweepResult();
      await for (final entity in dir.list(followLinks: false)) {
        try {
          final type = await FileSystemEntity.type(entity.path, followLinks: false);
          final name = p.basename(entity.path);
          if (type == FileSystemEntityType.directory && isLeftover(name, isDirectory: true)) {
            await Directory(entity.path).delete(recursive: true);
            folders++;
          } else if (type == FileSystemEntityType.file && isLeftover(name, isDirectory: false)) {
            await File(entity.path).delete();
            files++;
          }
          // links, other names, other types: untouched
        } catch (e) {
          AppLog.w('sweep one cache entry', error: e);
        }
      }
    } catch (e) {
      AppLog.w('sweep cache', error: e);
    }
    return SweepResult(files: files, folders: folders);
  }
}
