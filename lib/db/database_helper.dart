import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

import '../models/diagnosis.dart';
import '../models/image_record.dart';
import '../models/patient.dart';
import '../models/sync_outbox_row.dart';
import '../models/visit.dart';
import 'database_codec.dart';
import 'encryption_migrator.dart' show DatabasePlan, EncryptionStatus;

class DatabaseHelper {
  DatabaseHelper._internal();
  static final DatabaseHelper instance = DatabaseHelper._internal();

  static Database? _database;

  // Overrides the on-disk path used by _initDatabase. Tests point this at a
  // disposable temp file instead of the app's real database file.
  static String? testDbPath;

  // How the real database is opened: which file, which codec, which key (set once at start-up by
  // EncryptionService). Null means "the original unencrypted file", which is also what every unit test uses.
  static DatabasePlan? _plan;

  static void usePlan(DatabasePlan? plan) => _plan = plan;

  /// The plan in use (null = the original unencrypted file). For Settings and tests.
  static DatabasePlan? get activePlan => _plan;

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
    final plan = testDbPath == null ? _plan : null; // a test path always wins
    if (plan != null && plan.status == EncryptionStatus.blocked) {
      // never open (and so never create) anything while the encrypted database cannot be unlocked
      throw StateError('The patient database is locked.');
    }
    final path = testDbPath ?? plan?.path ?? join(await getDatabasesPath(), 'dr_screening_app.db');
    final codec = plan?.codec ?? const PlainSqfliteCodec();

    return codec.open(
      path,
      key: plan?.key,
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
  ///  4 - patients gain sync_pid (a random pseudonymous id, created on first use);
  ///      new sync_outbox table (de-identified records waiting for the study server)
  static const int schemaVersion = 4;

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
    if (oldVersion < 4) {
      // Additive only: existing patients keep every value; sync_pid starts out NULL.
      await db.execute('ALTER TABLE patients ADD COLUMN sync_pid TEXT');
      await _createOutboxTable(db);
    }
  }

  Future<void> _createOutboxTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_outbox (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        record_type TEXT NOT NULL,
        record_id INTEGER NOT NULL,
        patient_id INTEGER NOT NULL,
        image_id INTEGER NOT NULL,
        payload TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'synced', 'failed')),
        attempts INTEGER NOT NULL DEFAULT 0,
        next_attempt_at TEXT,
        last_error TEXT,
        created_at TEXT NOT NULL,
        synced_at TEXT,
        UNIQUE (record_type, record_id),
        UNIQUE (record_type, image_id)
      )
    ''');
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
        consent_withdrawn_at TEXT,
        sync_pid TEXT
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
    await _createOutboxTable(db);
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
    return db.transaction((txn) async {
      final updated = await txn.update(
        'patients',
        {'consent_given': 0, 'consent_withdrawn_at': at},
        where: 'id = ?',
        whereArgs: [patientId],
      );
      // Anything not yet sent for this patient must never be sent now.
      await txn.delete(
        'sync_outbox',
        where: 'patient_id = ? AND status != ?',
        whereArgs: [patientId, OutboxStatus.synced],
      );
      return updated;
    });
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
      await txn.delete('sync_outbox', where: 'patient_id = ?', whereArgs: [patientId]);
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

  /// Patients whose name OR phone number contains [query] (case-insensitive for plain letters). Phone numbers
  /// are also matched ignoring spaces, dashes, dots and brackets, so "98765 43210" finds "+91-98765-43210".
  /// An empty query returns everybody. `%` and `_` typed by the user are matched literally.
  Future<List<Patient>> searchPatients(String query) async {
    final q = query.trim();
    if (q.isEmpty) return getAllPatients();
    final db = await database;
    String escape(String s) => s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');
    final like = '%${escape(q)}%';
    final digits = q.replaceAll(RegExp(r'[^0-9]'), '');
    final where = StringBuffer(r"name LIKE ? ESCAPE '\' OR phone LIKE ? ESCAPE '\'");
    final args = <Object>[like, like];
    if (digits.length >= 3) {
      where.write(r" OR replace(replace(replace(replace(replace(phone, ' ', ''), '-', ''), '(', ''), ')', ''), '.', '') LIKE ? ESCAPE '\'");
      args.add('%$digits%');
    }
    final maps = await db.query('patients', where: where.toString(), whereArgs: args, orderBy: 'id');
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

  /// A patient's visits. [newestFirst] sorts by visit date (then by id) descending, as the patient screen shows
  /// them; the default is oldest first (by id).
  Future<List<Visit>> getVisitsForPatient(int patientId, {bool newestFirst = false}) async {
    final db = await database;
    final maps = await db.query(
      'visits',
      where: 'patient_id = ?',
      whereArgs: [patientId],
      orderBy: newestFirst ? 'visit_date DESC, id DESC' : 'id',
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
      await txn.delete('sync_outbox', where: 'image_id = ?', whereArgs: [imageId]);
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

  // ---- Sync: pseudonym and outbox ----

  /// Replaced by tests to make ids predictable. Production uses a secure random source.
  @visibleForTesting
  static Random idRandom = Random.secure();

  /// A random positive integer below 2^52 (the server's record_id).
  static int newRandomRecordId() {
    while (true) {
      final id = (idRandom.nextInt(1 << 20) << 32) | idRandom.nextInt(1 << 32);
      if (id > 0) return id;
    }
  }

  /// The patient's pseudonymous id for sharing: 32 random hex characters, created the
  /// first time it is needed and never changed. Not derived from the name, phone or any
  /// other field. Null if the patient does not exist.
  Future<String?> ensureSyncPid(int patientId) async {
    final db = await database;
    return db.transaction((txn) async {
      final rows = await txn.query('patients', columns: ['sync_pid'], where: 'id = ?', whereArgs: [patientId]);
      if (rows.isEmpty) return null;
      final existing = rows.first['sync_pid'] as String?;
      if (existing != null && existing.isNotEmpty) return existing;
      final bytes = List<int>.generate(16, (_) => idRandom.nextInt(256));
      final pid = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      await txn.update('patients', {'sync_pid': pid}, where: 'id = ?', whereArgs: [patientId]);
      return pid;
    });
  }

  /// Creates the outbox row for [imageId] or, if there already is one, refreshes its
  /// payload and puts it back to pending (so a later change, for example the online
  /// result arriving, is sent again under the SAME record_id). Returns the row.
  Future<OutboxRow> upsertOutbox({
    required String recordType,
    required int patientId,
    required int imageId,
    required String payloadJson,
    required String now,
  }) async {
    final db = await database;
    return db.transaction((txn) async {
      final existing = await txn.query(
        'sync_outbox',
        where: 'record_type = ? AND image_id = ?',
        whereArgs: [recordType, imageId],
      );
      if (existing.isNotEmpty) {
        final id = existing.first['id'] as int;
        await txn.update(
          'sync_outbox',
          {
            'payload': payloadJson,
            'status': OutboxStatus.pending,
            'attempts': 0,
            'next_attempt_at': null,
            'last_error': null,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
        return OutboxRow.fromMap((await txn.query('sync_outbox', where: 'id = ?', whereArgs: [id])).first);
      }
      // a record_id nobody has used in this table before
      int recordId;
      do {
        recordId = newRandomRecordId();
      } while ((await txn.query('sync_outbox', columns: ['id'], where: 'record_type = ? AND record_id = ?', whereArgs: [recordType, recordId])).isNotEmpty);
      final id = await txn.insert('sync_outbox', {
        'record_type': recordType,
        'record_id': recordId,
        'patient_id': patientId,
        'image_id': imageId,
        'payload': payloadJson,
        'status': OutboxStatus.pending,
        'attempts': 0,
        'created_at': now,
      });
      return OutboxRow.fromMap((await txn.query('sync_outbox', where: 'id = ?', whereArgs: [id])).first);
    });
  }

  /// Pending rows that may be tried now (no retry time, or the time has come), oldest first.
  Future<List<OutboxRow>> dueOutbox({required String now, int limit = 20}) async {
    final db = await database;
    final rows = await db.query(
      'sync_outbox',
      where: 'status = ? AND (next_attempt_at IS NULL OR next_attempt_at <= ?)',
      whereArgs: [OutboxStatus.pending, now],
      orderBy: 'id',
      limit: limit,
    );
    return rows.map(OutboxRow.fromMap).toList();
  }

  Future<List<OutboxRow>> allOutbox() async {
    final db = await database;
    return (await db.query('sync_outbox', orderBy: 'id')).map(OutboxRow.fromMap).toList();
  }

  Future<void> markOutboxSynced(List<int> ids, {required String now}) async {
    if (ids.isEmpty) return;
    final db = await database;
    await db.update(
      'sync_outbox',
      {'status': OutboxStatus.synced, 'synced_at': now, 'last_error': null, 'next_attempt_at': null},
      where: 'id IN (${List.filled(ids.length, '?').join(',')})',
      whereArgs: ids,
    );
  }

  /// One more failed attempt: stays pending until [maxAttempts], then becomes failed.
  Future<void> markOutboxAttemptFailed(
    List<int> ids, {
    required String errorCode,
    required String nextAttemptAt,
    required int maxAttempts,
  }) async {
    if (ids.isEmpty) return;
    final db = await database;
    await db.transaction((txn) async {
      for (final id in ids) {
        final row = (await txn.query('sync_outbox', columns: ['attempts'], where: 'id = ?', whereArgs: [id])).firstOrNull;
        if (row == null) continue;
        final attempts = (row['attempts'] as int) + 1;
        final giveUp = attempts >= maxAttempts;
        await txn.update(
          'sync_outbox',
          {
            'attempts': attempts,
            'last_error': errorCode,
            'status': giveUp ? OutboxStatus.failed : OutboxStatus.pending,
            'next_attempt_at': giveUp ? null : nextAttemptAt,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    });
  }

  /// The server will never accept this record: failed, no retry until the user asks.
  Future<void> markOutboxFailed(int id, {required String errorCode}) async {
    final db = await database;
    await db.update(
      'sync_outbox',
      {'status': OutboxStatus.failed, 'last_error': errorCode, 'next_attempt_at': null},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// "Sync now": failed rows get another chance, and waiting rows are due immediately.
  Future<void> retryOutboxNow() async {
    final db = await database;
    await db.update(
      'sync_outbox',
      {'status': OutboxStatus.pending, 'attempts': 0, 'next_attempt_at': null},
      where: 'status != ?',
      whereArgs: [OutboxStatus.synced],
    );
  }

  Future<void> deleteOutboxRow(int id) async {
    final db = await database;
    await db.delete('sync_outbox', where: 'id = ?', whereArgs: [id]);
  }

  /// {pending, synced, failed} -> count.
  Future<Map<String, int>> outboxCounts() async {
    final db = await database;
    final rows = await db.rawQuery('SELECT status, COUNT(*) AS c FROM sync_outbox GROUP BY status');
    final counts = {OutboxStatus.pending: 0, OutboxStatus.synced: 0, OutboxStatus.failed: 0};
    for (final r in rows) {
      counts[r['status'] as String] = r['c'] as int;
    }
    return counts;
  }

  /// Everything a payload is built from, for one image: patient, visit, image, diagnosis.
  /// Null if any link is missing.
  Future<Map<String, Object?>?> syncSourceForImage(int imageId) async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT p.id AS patient_id, p.age AS age, p.gender AS gender, p.consent_given AS consent_given, '
      'p.consent_version AS consent_version, p.consent_withdrawn_at AS consent_withdrawn_at, '
      'v.visit_date AS visit_date, v.eye_side AS eye_side, '
      'd.prediction AS prediction, d.confidence AS confidence, d.model_version AS model_version, '
      'd.detailed_grade AS detailed_grade, d.class_probabilities AS class_probabilities, '
      'd.online_model_version AS online_model_version '
      'FROM images i '
      'JOIN visits v ON v.id = i.visit_id '
      'JOIN patients p ON p.id = v.patient_id '
      'JOIN diagnoses d ON d.image_id = i.id '
      'WHERE i.id = ?',
      [imageId],
    );
    return rows.isEmpty ? null : rows.first;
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
