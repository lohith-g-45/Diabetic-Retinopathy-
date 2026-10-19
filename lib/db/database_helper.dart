import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

import '../models/diagnosis.dart';
import '../models/image_record.dart';
import '../models/patient.dart';
import '../models/visit.dart';

class DatabaseHelper {
  DatabaseHelper._internal();
  static final DatabaseHelper instance = DatabaseHelper._internal();

  static Database? _database;

  // Overrides the on-disk path used by _initDatabase. Tests point this at a
  // disposable temp file instead of the app's real database file.
  static String? testDbPath;

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  // Closes the cached connection so the next `database` access re-opens
  // (picking up a fresh testDbPath, or a fresh file at the same path).
  Future<void> close() async {
    final db = _database;
    if (db != null) {
      await db.close();
      _database = null;
    }
  }

  Future<Database> _initDatabase() async {
    final path = testDbPath ?? join(await getDatabasesPath(), 'dr_screening_app.db');

    return openDatabase(
      path,
      version: schemaVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  /// Schema history:
  ///  1 - patients, visits, images, diagnoses (offline app)
  ///  2 - diagnoses gain the nullable online-grading columns detailed_grade,
  ///      class_probabilities (JSON text) and online_model_version; new
  ///      app_settings key/value table (online grading switch)
  ///  3 - patients gain consent_given (NOT NULL DEFAULT 0), consent_at,
  ///      consent_version, consent_recorded_by, consent_withdrawn_at
  static const int schemaVersion = 3;

  /// Upgrades an existing database in place. Existing rows are kept: the new
  /// diagnoses columns are nullable and start out NULL.
  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE diagnoses ADD COLUMN detailed_grade TEXT');
      await db.execute('ALTER TABLE diagnoses ADD COLUMN class_probabilities TEXT');
      await db.execute('ALTER TABLE diagnoses ADD COLUMN online_model_version TEXT');
      await _createSettingsTable(db);
    }
    if (oldVersion < 3) {
      // Additive only: every existing patient keeps all their data and starts
      // with consent_given = 0 ("not recorded").
      await db.execute('ALTER TABLE patients ADD COLUMN consent_given INTEGER NOT NULL DEFAULT 0');
      await db.execute('ALTER TABLE patients ADD COLUMN consent_at TEXT');
      await db.execute('ALTER TABLE patients ADD COLUMN consent_version TEXT');
      await db.execute('ALTER TABLE patients ADD COLUMN consent_recorded_by TEXT');
      await db.execute('ALTER TABLE patients ADD COLUMN consent_withdrawn_at TEXT');
    }
  }

  Future<void> _createSettingsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE patients (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        age INTEGER NOT NULL,
        gender TEXT NOT NULL,
        phone TEXT NOT NULL,
        created_at TEXT NOT NULL,
        consent_given INTEGER NOT NULL DEFAULT 0,
        consent_at TEXT,
        consent_version TEXT,
        consent_recorded_by TEXT,
        consent_withdrawn_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE visits (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL,
        visit_date TEXT NOT NULL,
        eye_side TEXT NOT NULL,
        notes TEXT,
        FOREIGN KEY (patient_id) REFERENCES patients (id)
      )
    ''');

    await db.execute('''
      CREATE TABLE images (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        visit_id INTEGER NOT NULL,
        local_file_path TEXT NOT NULL,
        source TEXT NOT NULL,
        timestamp TEXT NOT NULL,
        FOREIGN KEY (visit_id) REFERENCES visits (id)
      )
    ''');

    await db.execute('''
      CREATE TABLE diagnoses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        image_id INTEGER NOT NULL,
        prediction TEXT NOT NULL,
        confidence REAL NOT NULL,
        model_version TEXT NOT NULL,
        detailed_grade TEXT,
        class_probabilities TEXT,
        online_model_version TEXT,
        FOREIGN KEY (image_id) REFERENCES images (id)
      )
    ''');

    await _createSettingsTable(db);
  }

  // ---- Patient ----

  Future<int> insertPatient(Patient patient) async {
    final db = await database;
    return db.insert('patients', patient.toMap()..remove('id'));
  }

  Future<void> updatePatient(Patient patient) async {
    final db = await database;
    // Profile columns only: editing a patient must never touch their consent.
    await db.update(
      'patients',
      patient.toProfileMap(),
      where: 'id = ?',
      whereArgs: [patient.id],
    );
  }

  /// Records consent for an existing patient (also re-records after a
  /// withdrawal: the withdrawal date is cleared and the date/version/uid are
  /// replaced). Refuses an empty [recordedBy] - consent is never stored without
  /// knowing who recorded it. Returns the number of rows updated (0 = no such patient).
  Future<int> setPatientConsent(
    int patientId, {
    required String at,
    required String version,
    required String recordedBy,
  }) async {
    if (recordedBy.trim().isEmpty) throw ArgumentError.value(recordedBy, 'recordedBy', 'must not be empty');
    if (version.trim().isEmpty) throw ArgumentError.value(version, 'version', 'must not be empty');
    final db = await database;
    return db.update(
      'patients',
      {
        'consent_given': 1,
        'consent_at': at,
        'consent_version': version,
        'consent_recorded_by': recordedBy,
        'consent_withdrawn_at': null,
      },
      where: 'id = ?',
      whereArgs: [patientId],
    );
  }

  /// Withdraws consent: consent_given becomes 0 and the date is recorded. The
  /// earlier consent date/version/uid are kept as history; no visit, photo or
  /// result is touched. Returns the number of rows updated.
  Future<int> withdrawPatientConsent(int patientId, {required String at}) async {
    final db = await database;
    return db.update(
      'patients',
      {'consent_given': 0, 'consent_withdrawn_at': at},
      where: 'id = ?',
      whereArgs: [patientId],
    );
  }

  /// The patient an image belongs to (image -> visit -> patient), or null.
  Future<Patient?> getPatientForImage(int imageId) async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT p.* FROM patients p '
      'JOIN visits v ON v.patient_id = p.id '
      'JOIN images i ON i.visit_id = v.id '
      'WHERE i.id = ?',
      [imageId],
    );
    if (rows.isEmpty) return null;
    return Patient.fromMap(rows.first);
  }

  /// Deletes a patient and every visit/image/diagnosis linked to them
  /// (the schema has no ON DELETE CASCADE, so this is done explicitly in
  /// one transaction), then best-effort removes the now-orphaned image
  /// files from disk. A missing/locked file is ignored — it must never
  /// block the actual record deletion.
  Future<void> deletePatient(int patientId) async {
    final db = await database;
    final imagePaths = <String>[];

    await db.transaction((txn) async {
      final visits = await txn.query(
        'visits',
        where: 'patient_id = ?',
        whereArgs: [patientId],
      );
      for (final visitMap in visits) {
        await _deleteVisitWithinTxn(txn, visitMap['id'] as int, imagePaths);
      }
      await txn.delete('patients', where: 'id = ?', whereArgs: [patientId]);
    });

    await _deleteFiles(imagePaths);
  }

  Future<Patient?> getPatient(int id) async {
    final db = await database;
    final maps = await db.query(
      'patients',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (maps.isEmpty) return null;
    return Patient.fromMap(maps.first);
  }

  Future<List<Patient>> getAllPatients() async {
    final db = await database;
    final maps = await db.query('patients', orderBy: 'id');
    return maps.map((map) => Patient.fromMap(map)).toList();
  }

  Future<List<Patient>> searchPatientsByName(String query) async {
    final db = await database;
    final maps = await db.query(
      'patients',
      where: 'name LIKE ?',
      whereArgs: ['%$query%'],
      orderBy: 'id',
    );
    return maps.map((map) => Patient.fromMap(map)).toList();
  }

  // ---- Visit ----

  Future<int> insertVisit(Visit visit) async {
    final db = await database;
    return db.insert('visits', visit.toMap()..remove('id'));
  }

  Future<List<Visit>> getVisitsForPatient(int patientId) async {
    final db = await database;
    final maps = await db.query(
      'visits',
      where: 'patient_id = ?',
      whereArgs: [patientId],
      orderBy: 'id',
    );
    return maps.map((map) => Visit.fromMap(map)).toList();
  }

  /// Deletes a single visit and its image/diagnosis (removing that visit's
  /// image from patient history without touching the patient or their
  /// other visits), then best-effort removes the orphaned image file.
  Future<void> deleteVisit(int visitId) async {
    final db = await database;
    final imagePaths = <String>[];

    await db.transaction((txn) async {
      await _deleteVisitWithinTxn(txn, visitId, imagePaths);
    });

    await _deleteFiles(imagePaths);
  }

  /// Deletes one visit's images and diagnoses, then the visit row itself,
  /// within an already-open transaction. Deleted image file paths are
  /// appended to [imagePaths] for the caller to clean up from disk after
  /// the transaction commits.
  Future<void> _deleteVisitWithinTxn(
    Transaction txn,
    int visitId,
    List<String> imagePaths,
  ) async {
    final images = await txn.query('images', where: 'visit_id = ?', whereArgs: [visitId]);
    for (final imageMap in images) {
      final imageId = imageMap['id'] as int;
      imagePaths.add(imageMap['local_file_path'] as String);
      await txn.delete('diagnoses', where: 'image_id = ?', whereArgs: [imageId]);
    }
    await txn.delete('images', where: 'visit_id = ?', whereArgs: [visitId]);
    await txn.delete('visits', where: 'id = ?', whereArgs: [visitId]);
  }

  Future<void> _deleteFiles(List<String> paths) async {
    for (final path in paths) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {
        // best-effort cleanup only
      }
    }
  }

  // ---- Image ----

  Future<int> insertImage(ImageRecord image) async {
    final db = await database;
    return db.insert('images', image.toMap()..remove('id'));
  }

  /// Inserts a visit and its image row in ONE transaction: either both exist
  /// afterwards or neither does. The save flow uses this so that a failure can
  /// never leave a visit without an image row.
  Future<({int visitId, int imageId})> insertVisitWithImage(
    Visit visit, {
    required String localFilePath,
    required String source,
    required String timestamp,
  }) async {
    final db = await database;
    return db.transaction((txn) async {
      final visitId = await txn.insert('visits', visit.toMap()..remove('id'));
      final image = ImageRecord(
        visitId: visitId,
        localFilePath: localFilePath,
        source: source,
        timestamp: timestamp,
      );
      final imageId = await txn.insert('images', image.toMap()..remove('id'));
      return (visitId: visitId, imageId: imageId);
    });
  }

  Future<List<ImageRecord>> getImagesForVisit(int visitId) async {
    final db = await database;
    final maps = await db.query(
      'images',
      where: 'visit_id = ?',
      whereArgs: [visitId],
      orderBy: 'id',
    );
    return maps.map((map) => ImageRecord.fromMap(map)).toList();
  }

  // ---- Diagnosis ----

  Future<int> insertDiagnosis(Diagnosis diagnosis) async {
    final db = await database;
    return db.insert('diagnoses', diagnosis.toMap()..remove('id'));
  }

  Future<Diagnosis?> getDiagnosisForImage(int imageId) async {
    final db = await database;
    final maps = await db.query(
      'diagnoses',
      where: 'image_id = ?',
      whereArgs: [imageId],
    );
    if (maps.isEmpty) return null;
    return Diagnosis.fromMap(maps.first);
  }

  /// Saves the online (5-class) result onto the existing diagnosis row for
  /// [imageId]. Returns the number of rows updated: 0 means the row is gone
  /// (e.g. the visit was deleted while the upload was in flight) and nothing
  /// was written.
  Future<int> updateOnlineGrade(
    int imageId, {
    required String grade,
    required Map<String, double> probabilities,
    required String modelVersion,
  }) async {
    final db = await database;
    return db.update(
      'diagnoses',
      {
        'detailed_grade': grade,
        'class_probabilities': jsonEncode(probabilities),
        'online_model_version': modelVersion,
      },
      where: 'image_id = ?',
      whereArgs: [imageId],
    );
  }

  // ---- Whole-database operations ----

  /// Every stored photo path (used by "Delete all data" before the rows go).
  Future<List<String>> allImagePaths() async {
    final db = await database;
    final rows = await db.query('images', columns: ['local_file_path']);
    return [for (final r in rows) r['local_file_path'] as String];
  }

  /// Deletes EVERY row of EVERY table the app owns (patients, visits, images,
  /// diagnoses, settings and any table added later, such as the sync outbox), in one
  /// transaction: either everything is gone or nothing changed. The schema, the id
  /// counters and the connection stay. Afterwards the file is compacted so deleted
  /// rows do not linger in free pages (best effort, not a forensic guarantee).
  Future<void> wipeAllData() async {
    final db = await database;
    await db.transaction((txn) async {
      final tableRows = await txn.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'android_%'",
      );
      final tables = [for (final r in tableRows) r['name'] as String];
      // children before parents (foreign keys are on), then everything else
      const childrenFirst = ['diagnoses', 'images', 'visits', 'patients'];
      final ordered = [
        ...childrenFirst.where(tables.contains),
        ...tables.where((t) => !childrenFirst.contains(t)),
      ];
      for (final table in ordered) {
        await txn.delete('"$table"');
      }
    });
    try {
      await db.execute('VACUUM');
    } catch (_) {
      // compaction is best effort; the rows are already deleted
    }
  }

  // ---- Settings ----

  Future<String?> getSetting(String key) async {
    final db = await database;
    final rows = await db.query('app_settings', where: 'key = ?', whereArgs: [key]);
    if (rows.isEmpty) return null;
    return rows.first['value'] as String;
  }

  Future<void> setSetting(String key, String value) async {
    final db = await database;
    await db.insert(
      'app_settings',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}
