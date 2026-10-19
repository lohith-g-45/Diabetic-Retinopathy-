# Encryption at rest (database file only) - notes

> **Status: built and unit-tested against a stand-in; NOT yet run with real SQLCipher on a phone.**
> Do not claim in a paper or to anyone that patient data is encrypted until (1) the on-device test
> `integration_test/encryption_device_test.dart` has passed on the phone and (2) Settings shows
> "Database encryption: ON" on that phone.

## What is protected, and what is not
**Protected (once the status in Settings says ON):** the patient database file `dr_screening_app_enc.db`
(patients, visits, image records, results, settings, the sync outbox) is encrypted at rest with SQLCipher
(AES-256, SQLCipher 4 defaults). Someone who copies the file off the phone cannot read it without the key.

**NOT protected:**
* **Photograph files** (`retina_images/`): ordinary JPEG/PNG files in the app's private folder. Encrypting
  them would mean encrypting each file with a key from the same Keystore and decrypting into memory to show
  or analyse them (and for the picker/preview flow); not built.
* **Memory (RAM)** while the app runs, the screen, screenshots and screen recordings.
* **A rooted or compromised phone**, a debuggable build, or malware running as the app: they can ask the app
  (or the Keystore) for the key.
* **The kept old unencrypted copy** (`dr_screening_app.db.pre_encryption.bak`) until the user deletes it from
  Settings. It is a full unencrypted copy of the database from before encryption. It is deleted by the explicit
  Settings action, and by "Delete all data on this phone"; **never automatically**.
* Anything already copied elsewhere before encryption was switched on (backups are off, but earlier copies are not
  tracked).

## Feasibility gate (the first thing done in this stage)
* Package: **`sqflite_sqlcipher` 3.4.1** (published 2026-08-04; needs Dart >= 3.9 and `sqflite_common ^2.5`,
  which this project has), with **`flutter_secure_storage` 11.2.0** for the key and `crypto` for hashing.
  Native library: `net.zetetic:sqlcipher-android 4.10.0` from Maven Central.
* Evidence: a debug APK built from a throwaway copy of the project with these packages added **built
  cleanly** (`flutter build apk --debug`, exit 0; copy deleted afterwards). Debug APK size 183.8 MB -> 204.1 MB
  (all three ABIs, uncompressed); `libsqlcipher.so` is 5.2 MB (arm64-v8a), 3.6 MB (armeabi-v7a), 5.7 MB (x86_64).
  A release build only ships the ABIs it is built for; measure the real release size in the release stage.
* Constraint discovered by reading the package source: `sqflite_sqlcipher` has its **own database factory that
  cannot be replaced**, so the existing desktop test setup (`sqflite_common_ffi`) cannot drive it. Hence the
  codec abstraction below, and why real SQLCipher is only exercised on the phone.

## Design
```
lib/db/database_codec.dart       DatabaseCodec: open / exportPlainToEncrypted / looksEncrypted / canOpen
                                 PlainSqfliteCodec (original behaviour, all unit tests)
                                 SqlCipherCodec (production, real SQLCipher, phone-only)
lib/db/database_key_store.dart   DatabaseKeyStore; SecureDatabaseKeyStore (Android Keystore-backed storage)
lib/db/database_fingerprint.dart version + per-table row count + SHA-256 content hash (order independent)
lib/db/encryption_migrator.dart  the migration and the key checks -> a DatabasePlan (file, codec, key, status)
lib/db/encryption_service.dart   start-up entry point, Settings text, "delete old copy"
lib/screens/database_problem_screen.dart   shown instead of the app when the database is locked
```
* **Key:** 32 random bytes (64 hex characters) generated once on the phone and stored in the Keystore-backed
  secure storage. Never logged, shown, written next to the database, or sent anywhere. If the storage reports
  success but does not return the key, it is treated as unusable.
* **Migration of an existing unencrypted database** (first start after the update), crash safe:
  1. a leftover `.tmp` from an earlier crash is deleted;
  2. an encrypted copy is written to `dr_screening_app_enc.db.tmp` with SQLCipher's `sqlcipher_export`
     (schema, data, `user_version`, and the AUTOINCREMENT counters, so a deleted id is never re-used);
  3. the copy is **verified** against the original: not readable without a key, `PRAGMA integrity_check` ok, same
     `user_version`, same tables, and for every table the same **row count and content hash**;
  4. only then `.tmp` is renamed to `dr_screening_app_enc.db` (atomic: any file with that name is complete);
  5. the original is renamed to `dr_screening_app.db.pre_encryption.bak` and **kept**.
  The original is never deleted or modified before step 4.
* **Fresh install:** the key is created and the database is created encrypted from the start; no unencrypted file
  ever exists.

### What happens when something goes wrong
| Situation | Result |
|---|---|
| Crash/power loss during the copy | Original untouched and used; the partial `.tmp` is deleted next start and the copy is redone |
| Crash between the two renames | Next start finds a verified encrypted file and the original: it finishes by moving the original aside |
| Copy fails verification (row missing, content differs, readable without key) | `.tmp` deleted, original stays in use, status "OFF (did not match the original)"; retried next start |
| Keystore unusable (fresh install or existing unencrypted DB) | App keeps working **unencrypted**, Settings says "OFF" and why; retried next start |
| Encrypted DB exists but the **key is missing** or **wrong** | The app does **not** start: a plain screen explains it and offers only "Try again". **No new key, no new empty database, nothing deleted.** There is deliberately no "start fresh" button |
| Keystore throws while an encrypted DB exists | Treated as key missing (blocked), same as above |
| An older kept copy already exists | The newer one gets its own name; a kept copy is never overwritten |

## Risks you must understand
* **Losing the key means losing the data.** If Android's Keystore entry disappears (some phones drop keys after a
  lock-screen change or a system reset, "Clear data" removes both, uninstall removes both) the encrypted database
  cannot be read by anyone, including you. Backups are switched off, so nothing can restore the key. This is why the
  old unencrypted copy is kept until you decide to delete it - **delete it only after you have checked that your data
  is all there**, and consider whether you want an unencrypted copy to exist at all.
* Encryption adds start-up work (key derivation on every open, plus the one-time copy). Not measured on a phone.
* The status shown in Settings is the truth about the phone; the code paths for the blocked/lost-key case are tested
  with a stand-in, not with real SQLCipher.

## What is tested, and what is not
* `test/encryption_migrator_test.dart` (20 tests) runs the **real migration code** (copy, verify, rename, rollback,
  interrupted copy, power loss between renames, stale `.tmp`, wrong key, lost key, Keystore failures, kept copy) against
  a **stand-in codec** (`test/support/stand_in_codec.dart`) built on desktop SQLite. The stand-in does **not** encrypt
  bytes; it keeps the same interface and rules (an "encrypted" file carries a key proof in its header, opening it
  without or with the wrong key fails). Raw before/after fingerprints are printed by the first migration test.
* `test/encryption_support_test.dart`, `test/encryption_ui_test.dart`: key generation, the fingerprint, the service,
  Settings text, the explicit "Delete old unencrypted copy" flow, the locked screen, and "Delete all data" removing the
  kept copy.
* **Not unit-tested:** `SqlCipherCodec` itself (real encryption, `sqlcipher_export`, header check). That is
  `integration_test/encryption_device_test.dart`, to be run on a phone **with `--no-uninstall`** (without it Flutter
  removes the app and its data afterwards). It uses its own folder and its own test key entry and never touches real
  patient data.
