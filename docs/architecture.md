# Architecture

For developers. The doctor-facing description is [user_guide.md](user_guide.md); the reasons behind each choice are in
[DECISIONS.md](DECISIONS.md) and in the topic notes linked below.

## 1. Principles
1. **Offline first.** Every clinical function (patients, visits, photos, on-device result, history) works with no network. Network
   features are additions and may fail without losing anything.
2. **Consent in the service layer.** Nothing leaves the phone unless a consent check in `lib/services` allows it; the UI cannot bypass it.
3. **Plain failure messages.** Raw exception text never reaches the screen or the logs.
4. **Additive database changes only.** Each schema change is a migration with a test; nothing wipes data.
5. **No secrets in the repository.** The server key enters only through `--dart-define=DR_API_KEY`.

## 2. Layers

```
screens (lib/screens, lib/widgets)      what the doctor sees; no business rules
   |
services (lib/services)                 visit saving, inference, online grading, sync, consent, wipe, cache sweep
   |
db (lib/db) + models (lib/models)       SQLite via DatabaseHelper; codec / key store / migrator for encryption
   |
platform                                SQLCipher, Android Keystore (flutter_secure_storage), TFLite, Firebase Auth, image_picker
```

| Area | Files | Role |
|---|---|---|
| Start-up | `main.dart`, `utils/error_handling.dart`, `utils/app_log.dart` | Firebase init, guarded zone, encryption start-up, error screen; debug-only redacted log helper |
| Sign-in | `services/auth_service.dart`, `screens/login_screen.dart` | Firebase email/password; the only use of Firebase |
| Records | `models/*`, `db/database_helper.dart`, `utils/patient_validation.dart` | Patient, Visit, ImageRecord, Diagnosis |
| On-device result | `services/dr_preprocessing.dart`, `dr_inference_service.dart`, `opencv_compat.dart` | Crop black border, resize 224x224, CLAHE on LAB lightness, /255, TFLite sigmoid > 0.5 = `Referable DR` |
| Saving a visit | `services/visit_save_service.dart` | Copies the photo into app storage, runs inference, writes visit + image + diagnosis in one go |
| Online grading | `online_grading_service.dart`, `online_grading_client.dart`, `upload_copy_builder.dart`, `widgets/online_grading_card.dart` | Reduced JPEG copy (long side 2048, quality 95), multipart POST `/predict`, 5 probabilities |
| Warning banner | `services/uncertainty_check.dart` | Pure function over stored results; unvalidated thresholds |
| Consent | `consent/consent_text.dart`, `services/consent_gate.dart`, `consent_service.dart`, `screens/consent_screen.dart` | Versioned wording, `consentAllows(purpose, ...)`, record / withdraw |
| Sharing | `services/sync_payload.dart`, `sync_client.dart`, `sync_service.dart`, `models/sync_outbox_row.dart` | Whitelisted de-identified payload, outbox with retry/backoff |
| Encryption | `db/database_codec.dart`, `database_key_store.dart`, `encryption_migrator.dart`, `encryption_service.dart`, `screens/database_problem_screen.dart` | SQLCipher migration with verification, blocked state on key loss |
| Data removal | `services/data_wipe_service.dart`, `cache_sweeper.dart` | Delete-all, leftover picker-cache sweep |

## 3. Database
SQLite file in the app's private database folder (`dr_screening_app.db`, or `dr_screening_app_enc.db` once encrypted).

| Version | Change (all additive) |
|---|---|
| 1 | `patients`, `visits`, `images`, `diagnoses` |
| 2 | online-grading columns on `diagnoses`; `app_settings` |
| 3 | consent columns on `patients` (who, when, text version, withdrawn at) |
| 4 | `patients.sync_pid`; `sync_outbox` (unique per record, status pending/synced/failed) |

Deleting a patient removes its visits, images, diagnoses and outbox rows in one transaction, then the photo files (best effort).
Tests: `sync_migration_test.dart`, `consent` and `db_*` tests build a database of the previous version, migrate it, compare, and also
test a fresh install. Details: [encryption_notes.md](encryption_notes.md), [consent_notes.md](consent_notes.md), [sync_notes.md](sync_notes.md).

### Encryption at start-up
1. Read or create a 256-bit key in Keystore-backed secure storage.
2. If an unencrypted database exists and no encrypted one: export to a `.tmp` file, verify (integrity check, unreadable without
   the key, identical table list, row counts and content hash), rename, keep a `.pre_encryption.bak`.
3. If an encrypted database exists but the key is missing or wrong: **blocked** screen - never an empty new database.
4. If the Keystore cannot be used at all: continue unencrypted and say so visibly in Settings.

## 4. Network
| Feature | Endpoint | Sent | When |
|---|---|---|---|
| Online grading | `POST /predict` (multipart, `X-API-Key`) | reduced JPEG copy | after the offline result is saved; consent v1+ and switch on |
| Sharing | `POST /sync` (JSON array, `x-api-key`) | `diagnosis` records: random patient code, age band, sex, visit month, eye, both results | outbox, consent v2+ and switch on |

Failures never block saving. Online grading is never retried automatically; sharing retries with backoff (30 s doubling to 6 h,
10 attempts, then *failed* until **Sync now**). Server contracts: [online_grading_notes.md](online_grading_notes.md), [sync_notes.md](sync_notes.md).

## 5. Error handling and logging
`runZonedGuarded` + `FlutterError.onError` + a replacement `ErrorWidget` keep a crash from showing a red screen. User messages come from a
fixed set (`error_handling.dart`). `AppLog` prints only in debug builds, only the first line of an error, with SQL and file paths redacted.
Two audit tests (`error_messages_audit_test.dart`, `log_audit_test.dart`) scan the source for violations. See [robustness_notes.md](robustness_notes.md).

## 6. Android
Permissions are limited to `INTERNET` and `CAMERA` (others are removed from the merged manifest, and a test checks it). Android backup is off.
Release builds use R8 shrinking and sign from `android/key.properties` (git-ignored) or, with a warning, the debug key. See [release_notes.md](release_notes.md).

## 7. Tests
| Kind | Where | Runs |
|---|---|---|
| Unit and widget | `test/` | `flutter test --exclude-tags "experiment || golden"` (no phone, no network) |
| Golden preprocessing | `test/` tag `golden` | needs reference tensors outside the repo (`D:\test_goldens` on the author's PC) |
| Experiments | tag `experiment` | one-off measurements |
| On a phone | `integration_test/` | `--no-uninstall` always |

Database tests use `sqflite_common_ffi` with a temporary file. The real SQLCipher codec cannot run in a plain `flutter test`; it is covered
only by `integration_test/encryption_device_test.dart`, which has to be run on a phone.

## 8. Related repositories
`D:\dr_backend` (FastAPI grading and sync server, deployed on Render) is a separate project and is not part of this repository.
