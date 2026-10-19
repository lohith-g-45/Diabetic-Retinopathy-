import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where the database key lives. The key is 32 random bytes (64 hex characters), generated once on the
/// phone and kept in Android's Keystore-backed secure storage. It is never logged, never shown, never
/// written into the database folder and never sent anywhere.
abstract class DatabaseKeyStore {
  /// The stored key, or null if there is none. Throws if the secure storage itself cannot be used.
  Future<String?> read();

  /// Stores [key] (replacing nothing: callers only write when [read] returned null).
  Future<void> write(String key);

  /// Returns the stored key, creating and storing a new random one if there is none.
  Future<String> readOrCreate({Random? random}) async {
    final existing = await read();
    if (existing != null && existing.isNotEmpty) return existing;
    final key = generateDatabaseKey(random: random);
    await write(key);
    // read it back: if the storage silently failed to keep it, the database must not be encrypted with it
    final stored = await read();
    if (stored != key) throw StateError('secure storage did not keep the key');
    return key;
  }
}

/// 32 random bytes as 64 lowercase hex characters.
String generateDatabaseKey({Random? random}) {
  final r = random ?? Random.secure();
  return List<int>.generate(32, (_) => r.nextInt(256)).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// The real key store (Android Keystore through flutter_secure_storage).
class SecureDatabaseKeyStore extends DatabaseKeyStore {
  /// [entryName] exists so that the on-device test can use its own entry and never touch the real key.
  SecureDatabaseKeyStore({FlutterSecureStorage? storage, this.entryName = realEntryName})
      : _storage = storage ?? const FlutterSecureStorage();

  /// The entry holding the real database key.
  static const String realEntryName = 'dr_screening_database_key_v1';

  final String entryName;
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() => _storage.read(key: entryName);

  @override
  Future<void> write(String key) => _storage.write(key: entryName, value: key);

  /// Removes the entry. Only the on-device test calls this, for its own test entry.
  Future<void> deleteEntry() => _storage.delete(key: entryName);
}
