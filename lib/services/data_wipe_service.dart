import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../db/database_helper.dart';
import '../db/encryption_service.dart';
import '../utils/app_log.dart';
import 'cache_sweeper.dart';
import 'online_grading_service.dart';

/// What the user must type to confirm "Delete all data on this phone".
const String kWipeConfirmationWord = 'DELETE';

class WipeResult {
  const WipeResult({required this.photoFilesFailed});

  /// Photo files that could not be removed (the database was cleared regardless).
  final int photoFilesFailed;

  bool get complete => photoFilesFailed == 0;
}

/// Deletes everything the app holds about patients: every row of every table
/// (patients, visits, images, diagnoses, settings, and any later table such as the
/// sync outbox), every photo file, and the picker leftovers in the cache.
///
/// Deliberately NOT done: the doctor stays signed in. The account belongs to the
/// doctor, not to a patient, and signing out would need the internet to sign in again,
/// which may not be available in the field. Id counters are not reset, so a new
/// patient never reuses an old id.
class DataWipeService {
  DataWipeService({
    this.database,
    Future<Directory> Function()? photosDirectory,
    CacheSweeper? sweeper,
    void Function()? resetInMemoryState,
    Future<int> Function()? deleteOldDatabaseCopy,
  })  : _deleteOldDatabaseCopy = deleteOldDatabaseCopy ?? (() => EncryptionService.instance.deleteOldCopyForWipe()),
        _photosDirectory = photosDirectory ?? _defaultPhotosDirectory,
        _sweeper = sweeper ?? CacheSweeper.instance,
        _resetInMemoryState = resetInMemoryState ?? (() => OnlineGradingService.instance.resetAll());

  static final DataWipeService instance = DataWipeService();

  /// The database to wipe; null means [DatabaseHelper.instance]. Injectable for tests.
  final DatabaseHelper? database;
  final Future<Directory> Function() _photosDirectory;
  final CacheSweeper _sweeper;
  final void Function() _resetInMemoryState;

  /// Deletes the kept copy of the old UNENCRYPTED database (if any); returns how many files stayed.
  final Future<int> Function() _deleteOldDatabaseCopy;

  DatabaseHelper get _db => database ?? DatabaseHelper.instance;

  /// `<app documents>/retina_images`, where [copyPhotoToAppStorage] puts every photo.
  static Future<Directory> _defaultPhotosDirectory() async {
    final appDir = await getApplicationDocumentsDirectory();
    return Directory(p.join(appDir.path, 'retina_images'));
  }

  /// Throws if the database part fails (a transaction: then nothing was changed and
  /// no file was touched). Otherwise returns how many photo files could not be removed.
  Future<WipeResult> wipeAll() async {
    final photoPaths = await _db.allImagePaths();
    await _db.wipeAllData(); // all-or-nothing

    final failed = <String>{};
    for (final path in photoPaths) {
      if (!await _deleteFile(path)) failed.add(path);
    }
    // anything else in the photo folder (a photo whose row was already gone)
    try {
      final dir = await _photosDirectory();
      if (await dir.exists()) {
        await for (final entity in dir.list(recursive: true, followLinks: false)) {
          if (entity is File && !await _deleteFile(entity.path)) failed.add(entity.path);
        }
        try {
          await dir.delete(recursive: true);
        } catch (e) {
          AppLog.w('remove photo folder', error: e);
        }
      }
    } catch (e) {
      AppLog.w('clear photo folder', error: e);
    }

    // the old unencrypted database kept after encryption holds the same patient data
    final oldCopyLeft = await _deleteOldDatabaseCopy();

    await _sweeper.sweep();
    _resetInMemoryState();
    return WipeResult(photoFilesFailed: failed.length + oldCopyLeft);
  }

  /// True if the file is gone afterwards.
  Future<bool> _deleteFile(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
      return true;
    } catch (e) {
      AppLog.w('delete photo file', error: e);
      return false;
    }
  }
}
