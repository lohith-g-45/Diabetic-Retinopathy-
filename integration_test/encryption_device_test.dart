// Real SQLCipher on a real phone. NOT run by `flutter test` on a PC (it needs the Android native libraries).
//
// HOW TO RUN (on the phone, by the owner):
//   1. Back up the app's database first (see docs/release_notes.md / docs/FINAL_REPORT.md for the adb command).
//   2. flutter test integration_test/encryption_device_test.dart -d <device id> --no-uninstall
//      `--no-uninstall` is MANDATORY: without it Flutter removes the app and its data from the phone afterwards.
//
// SAFETY: this test never touches the real patient database or the real database key. It works in a
// fresh folder inside the app's cache, and keeps its test key under its own, randomly named entry in the secure
// storage, which it deletes at the end.
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:dr_screening_app/db/database_codec.dart';
import 'package:dr_screening_app/db/database_fingerprint.dart';
import 'package:dr_screening_app/db/database_key_store.dart';
import 'package:dr_screening_app/db/encryption_migrator.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late SecureDatabaseKeyStore keyStore;
  const plainCodec = PlainSqfliteCodec();
  const cipherCodec = SqlCipherCodec();

  setUp(() async {
    final cache = await getTemporaryDirectory();
    dir = await Directory(p.join(cache.path, 'enc_device_test_${Random.secure().nextInt(1 << 30)}')).create(recursive: true);
    keyStore = SecureDatabaseKeyStore(entryName: 'dr_integration_test_key_${Random.secure().nextInt(1 << 30)}');
  });

  tearDown(() async {
    try {
      await keyStore.deleteEntry();
    } catch (_) {}
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  EncryptionMigrator migrator() =>
      EncryptionMigrator(directory: dir.path, codec: cipherCodec, plainCodec: plainCodec, keyStore: keyStore);

  /// A small unencrypted database with an AUTOINCREMENT table whose counter is ahead of its highest id.
  Future<String> createPlainDatabase() async {
    final path = p.join(dir.path, 'dr_screening_app.db');
    final db = await plainCodec.open(
      path,
      version: 7,
      onCreate: (db, v) async {
        await db.execute('CREATE TABLE patients (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, age INTEGER)');
        await db.execute('CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
      },
    );
    for (var i = 1; i <= 25; i++) {
      await db.insert('patients', {'name': 'Patient $i', 'age': 30 + i});
    }
    await db.insert('app_settings', {'key': 'k', 'value': 'v'});
    await db.delete('patients', where: 'id > 20'); // the counter stays at 25
    await db.close();
    return path;
  }

  Future<DatabaseFingerprint> fingerprint(String path, {String? key}) async {
    final db = await (key == null ? plainCodec : cipherCodec).open(path, key: key, readOnly: true);
    try {
      return await DatabaseFingerprint.of(db);
    } finally {
      await db.close();
    }
  }

  testWidgets('migrates with real SQLCipher: identical content, not readable without the key, old copy kept', (tester) async {
    final plainPath = await createPlainDatabase();
    final original = await fingerprint(plainPath);

    final plan = await migrator().prepare();

    expect(plan.status, EncryptionStatus.encrypted);
    expect(plan.key, isNotNull);
    expect(await keyStore.read(), plan.key, reason: 'the key is in the Android Keystore-backed storage');
    expect(await hasSqliteHeader(plan.path), isFalse, reason: 'the file no longer starts with "SQLite format 3"');
    expect(await File(plainPath).exists(), isFalse);
    expect(plan.oldCopyExists, isTrue);

    final encrypted = await fingerprint(plan.path, key: plan.key);
    expect(encrypted.differencesFrom(original), isEmpty);
    expect(encrypted.userVersion, 7);

    expect(await cipherCodec.canOpen(plan.path), isFalse, reason: 'no key');
    expect(await cipherCodec.canOpen(plan.path, key: 'f' * 64), isFalse, reason: 'wrong key');
    expect(await cipherCodec.canOpen(plan.path, key: plan.key), isTrue);

    // the AUTOINCREMENT counter survived: a new row does not re-use a deleted id
    final db = await cipherCodec.open(plan.path, key: plan.key);
    final newId = await db.insert('patients', {'name': 'After', 'age': 1});
    await db.close();
    expect(newId, 26);
  });

  testWidgets('the next start opens the encrypted database and does not migrate again', (tester) async {
    await createPlainDatabase();
    final first = await migrator().prepare();
    final again = await migrator().prepare();
    expect(again.status, EncryptionStatus.encrypted);
    expect(again.key, first.key);
  });

  testWidgets('a lost key is reported, nothing is created or replaced', (tester) async {
    await createPlainDatabase();
    final plan = await migrator().prepare();
    final sizeBefore = await File(plan.path).length();
    await keyStore.deleteEntry();

    final blocked = await migrator().prepare();

    expect(blocked.status, EncryptionStatus.blocked);
    expect(blocked.reason, EncryptionReason.keyMissing);
    expect(await File(plan.path).length(), sizeBefore);
    expect(await keyStore.read(), isNull, reason: 'a new key was NOT generated over the existing database');
  });
}
