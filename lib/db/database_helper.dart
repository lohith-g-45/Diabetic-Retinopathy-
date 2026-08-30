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
      version: 1,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: _onCreate,
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE patients (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        age INTEGER NOT NULL,
        gender TEXT NOT NULL,
        phone TEXT NOT NULL,
        created_at TEXT NOT NULL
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
        FOREIGN KEY (image_id) REFERENCES images (id)
      )
    ''');
  }

  // ---- Patient ----

  Future<int> insertPatient(Patient patient) async {
    final db = await database;
    return db.insert('patients', patient.toMap()..remove('id'));
  }

  Future<void> updatePatient(Patient patient) async {
    final db = await database;
    await db.update(
      'patients',
      patient.toMap()..remove('id'),
      where: 'id = ?',
      whereArgs: [patient.id],
    );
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
}
