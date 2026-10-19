import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../db/database_helper.dart';
import '../models/diagnosis.dart';
import '../models/visit.dart';
import '../utils/app_log.dart';
import 'cache_sweeper.dart';
import 'dr_inference_service.dart';
import 'online_grading_service.dart';
import 'sync_service.dart';

/// Shown when saving a visit failed. Nothing was stored.
const String kSaveFailedMessage = 'Could not save this visit. Nothing was stored. Please try again.';

/// Shown when the visit is saved but the on-device analysis did not produce a
/// result. No exception text and no file path.
const String kAnalysisFailedMessage =
    'The visit was saved, but the photo could not be analysed. Open the visit and tap "Analyse again".';

/// The database operations the save flow needs (injectable for tests).
abstract class VisitStore {
  /// Visit row and image row in one transaction: both exist afterwards or
  /// neither does.
  Future<({int visitId, int imageId})> insertVisitWithImage(
    Visit visit, {
    required String localFilePath,
    required String source,
    required String timestamp,
  });

  Future<void> insertDiagnosis(Diagnosis diagnosis);

  Future<bool> hasDiagnosis(int imageId);
}

class DatabaseVisitStore implements VisitStore {
  const DatabaseVisitStore();

  @override
  Future<({int visitId, int imageId})> insertVisitWithImage(
    Visit visit, {
    required String localFilePath,
    required String source,
    required String timestamp,
  }) =>
      DatabaseHelper.instance.insertVisitWithImage(
        visit,
        localFilePath: localFilePath,
        source: source,
        timestamp: timestamp,
      );

  @override
  Future<void> insertDiagnosis(Diagnosis diagnosis) async {
    await DatabaseHelper.instance.insertDiagnosis(diagnosis);
  }

  @override
  Future<bool> hasDiagnosis(int imageId) async => await DatabaseHelper.instance.getDiagnosisForImage(imageId) != null;
}

/// Copies a picked photo into the app's private storage and returns the new
/// path. Throws if it cannot; must not leave a partial file behind.
typedef PhotoCopier = Future<String> Function(String sourcePath);

/// The default [PhotoCopier]: `<app documents>/retina_images/visit_<unique><ext>`.
Future<String> copyPhotoToAppStorage(String sourcePath) async {
  final appDir = await getApplicationDocumentsDirectory();
  return copyPhotoInto(Directory(p.join(appDir.path, 'retina_images')), sourcePath);
}

/// Copies [sourcePath] into [imagesDir] (created if needed) under a unique name
/// that does not contain the visit id, because the photo is copied before the
/// database rows exist. A failed or interrupted copy leaves no file behind.
Future<String> copyPhotoInto(Directory imagesDir, String sourcePath) async {
  if (!await imagesDir.exists()) await imagesDir.create(recursive: true);
  final unique = '${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(1 << 32).toRadixString(16)}';
  final target = p.join(imagesDir.path, 'visit_$unique${p.extension(sourcePath)}');
  try {
    await File(sourcePath).copy(target);
  } catch (_) {
    try {
      final partial = File(target);
      if (await partial.exists()) await partial.delete();
    } catch (_) {}
    rethrow;
  }
  return target;
}

/// Removes the temporary copy that image_picker makes of every photo.
///
/// Reading the plugin source (image_picker_android 0.8.13+19) shows that every
/// picked or captured photo, and the re-compressed copy made for
/// `imageQuality`, is written inside the app's cache directory
/// (`Context.getCacheDir()`, which is what `getTemporaryDirectory()` returns on
/// Android), and the plugin only schedules an unreliable `deleteOnExit`.
///
/// Safety: a file is deleted ONLY if it lies inside one of [cacheRoots]; a
/// picker that returned the user's original gallery file is never touched.
class PickerCacheCleaner {
  PickerCacheCleaner({Future<List<String>> Function()? cacheRoots}) : _cacheRoots = cacheRoots ?? _defaultRoots;

  final Future<List<String>> Function() _cacheRoots;

  static Future<List<String>> _defaultRoots() async => [(await getTemporaryDirectory()).path];

  /// Never throws.
  Future<void> discard(String path) async {
    try {
      final roots = await _cacheRoots();
      bool inCache(String candidate) => roots.any((root) => p.isWithin(root, candidate));
      if (!inCache(path)) return;
      await _deleteWithRetry(File(path));
      // gallery picks are copied to <cache>/<uuid>/<name>: drop that folder once empty
      final parent = p.dirname(path);
      if (inCache(parent)) {
        final dir = Directory(parent);
        if (await dir.exists() && await dir.list().isEmpty) await dir.delete();
      }
    } catch (e) {
      AppLog.w('discard picker cache copy', error: e);
    }
  }
}

/// Deletes [file] if it exists. A file that is still open (for example by the
/// preview image that is being closed) can refuse deletion for a moment on some
/// systems, so a failed delete is retried a few times before giving up.
Future<void> _deleteWithRetry(File file, {int attempts = 4}) async {
  for (var i = 1; i <= attempts; i++) {
    try {
      if (await file.exists()) await file.delete();
      return;
    } on FileSystemException {
      if (i == attempts) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }
}

class VisitSaveResult {
  const VisitSaveResult.failed()
      : saved = false,
        visitId = null,
        imageId = null,
        photoPath = null,
        prediction = null,
        analysisFailed = false,
        onlineGradingStarted = false;

  const VisitSaveResult.saved({
    required this.visitId,
    required this.imageId,
    required this.photoPath,
    this.prediction,
    required this.analysisFailed,
    required this.onlineGradingStarted,
  }) : saved = true;

  /// False means nothing at all was stored.
  final bool saved;
  final int? visitId;
  final int? imageId;
  final String? photoPath;

  /// Null when the analysis failed (the visit is still saved).
  final DrPrediction? prediction;
  final bool analysisFailed;
  final bool onlineGradingStarted;
}

class AnalysisOutcome {
  const AnalysisOutcome({this.prediction, required this.failed, required this.onlineGradingStarted});

  final DrPrediction? prediction;
  final bool failed;
  final bool onlineGradingStarted;
}

/// Saves a visit: copy the photo, write the visit and image rows, analyse,
/// write the diagnosis, optionally start online grading.
///
/// Guarantees:
///  * If copying the photo or writing the rows fails for ANY reason, the copied
///    photo is deleted, no visit/image row exists (the rows are written in one
///    transaction) and [save] returns [VisitSaveResult.failed].
///  * If only the analysis fails, the visit and photo stay saved and the result
///    says so; [analyseExisting] can be run again later.
///  * Neither method throws.
class VisitSaveService {
  VisitSaveService({
    VisitStore? store,
    PhotoCopier? copyPhoto,
    Future<DrPrediction> Function(String photoPath)? predict,
    Future<bool> Function(int imageId, String photoPath)? startOnlineGrading,
    PickerCacheCleaner? pickerCleaner,
    CacheSweeper? sweeper,
    Future<void> Function(int imageId)? afterResultSaved,
    Future<void> Function(String path)? deleteFile,
    DateTime Function()? clock,
  })  : _sweeper = sweeper ?? CacheSweeper.instance,
        _afterResultSaved = afterResultSaved ?? ((imageId) => SyncService.instance.queueForImage(imageId)),
        _store = store ?? const DatabaseVisitStore(),
        _copyPhoto = copyPhoto ?? copyPhotoToAppStorage,
        _predict = predict ?? ((path) => DrInferenceService.instance.predict(path)),
        _startOnlineGrading = startOnlineGrading ?? _defaultStartOnlineGrading,
        _cleaner = pickerCleaner ?? PickerCacheCleaner(),
        _deleteFile = deleteFile ?? _defaultDeleteFile,
        _clock = clock ?? DateTime.now;

  static final VisitSaveService instance = VisitSaveService();

  final VisitStore _store;
  final PhotoCopier _copyPhoto;
  final Future<DrPrediction> Function(String photoPath) _predict;
  final Future<bool> Function(int imageId, String photoPath) _startOnlineGrading;
  final PickerCacheCleaner _cleaner;
  final CacheSweeper _sweeper;

  /// Called once the on-device result is stored. Queues it for sharing if (and only if) sharing is
  /// switched on and the patient's consent covers it; the default does exactly that.
  final Future<void> Function(int imageId) _afterResultSaved;
  final Future<void> Function(String path) _deleteFile;
  final DateTime Function() _clock;

  static Future<void> _defaultDeleteFile(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  /// Fire-and-forget online grading, only after the offline result is saved.
  static Future<bool> _defaultStartOnlineGrading(int imageId, String photoPath) async {
    final service = OnlineGradingService.instance;
    // switch on, key present AND the patient has consent on record
    if (!await service.willGradeImage(imageId)) return false;
    // not awaited on purpose: it never delays or changes the offline flow
    service.enqueue(imageId, photoPath);
    return true;
  }

  /// Removes the picker's temporary copy of [pickedPath] (see
  /// [PickerCacheCleaner]). Never throws.
  Future<void> discardPickedFile(String pickedPath) => _cleaner.discard(pickedPath);

  /// Sweeps every image_picker leftover out of the cache (see [CacheSweeper]). Never throws.
  Future<SweepResult> sweepCache() => _sweeper.sweep();

  /// [pickedPath] is the file image_picker returned. On success it is deleted
  /// from the picker cache (it has been copied). On failure it is KEPT so the
  /// doctor can press Save again; the screen discards it when it is replaced or
  /// the screen is left.
  Future<VisitSaveResult> save({
    required int patientId,
    required String eyeSide,
    String? notes,
    required String pickedPath,
    required String source,
    void Function()? onAnalysisStarted,
  }) async {
    String? savedPath;
    final ({int visitId, int imageId}) ids;
    try {
      savedPath = await _copyPhoto(pickedPath);
      final now = _clock();
      ids = await _store.insertVisitWithImage(
        Visit(
          patientId: patientId,
          visitDate: now.toIso8601String().split('T').first,
          eyeSide: eyeSide,
          notes: notes,
        ),
        localFilePath: savedPath,
        source: source,
        timestamp: now.toIso8601String(),
      );
    } catch (e, st) {
      AppLog.w('save visit (copy or database write)', error: e, stack: st);
      if (savedPath != null) {
        try {
          await _deleteFile(savedPath);
        } catch (e2) {
          AppLog.w('remove photo after failed save', error: e2);
        }
      }
      return const VisitSaveResult.failed();
    }

    // The photo is safely copied: the picker's temporary copy is no longer needed,
    // and neither is anything else image_picker left in the cache.
    await _cleaner.discard(pickedPath);
    await _sweeper.sweep();

    onAnalysisStarted?.call();
    final outcome = await _analyse(ids.imageId, savedPath);
    return VisitSaveResult.saved(
      visitId: ids.visitId,
      imageId: ids.imageId,
      photoPath: savedPath,
      prediction: outcome.prediction,
      analysisFailed: outcome.failed,
      onlineGradingStarted: outcome.onlineGradingStarted,
    );
  }

  /// Runs the analysis for an image that is already saved (used when the first
  /// analysis failed). Does nothing if the image already has a result.
  Future<AnalysisOutcome> analyseExisting(int imageId, String photoPath) async {
    try {
      if (await _store.hasDiagnosis(imageId)) {
        return const AnalysisOutcome(failed: false, onlineGradingStarted: false);
      }
    } catch (e, st) {
      AppLog.w('check existing result', error: e, stack: st);
      return const AnalysisOutcome(failed: true, onlineGradingStarted: false);
    }
    return _analyse(imageId, photoPath);
  }

  Future<AnalysisOutcome> _analyse(int imageId, String photoPath) async {
    DrPrediction prediction;
    try {
      prediction = await _predict(photoPath);
      await _store.insertDiagnosis(
        Diagnosis(
          imageId: imageId,
          prediction: prediction.label,
          confidence: prediction.confidence,
          modelVersion: DrInferenceService.modelVersion,
        ),
      );
    } catch (e, st) {
      AppLog.w('analyse photo', error: e, stack: st);
      return const AnalysisOutcome(failed: true, onlineGradingStarted: false);
    }

    try {
      unawaited(_afterResultSaved(imageId));
    } catch (e) {
      AppLog.w('queue result for sharing', error: e);
    }

    var onlineStarted = false;
    try {
      onlineStarted = await _startOnlineGrading(imageId, photoPath);
    } catch (e) {
      AppLog.w('start online grading', error: e);
    }
    return AnalysisOutcome(prediction: prediction, failed: false, onlineGradingStarted: onlineStarted);
  }
}
