# Privacy notes

What the app does (and does not do) to keep patient data on the phone. Nothing here is a
substitute for a data-protection assessment by the institution.

## Where patient data lives
* The SQLite database (patients, visits, images, diagnoses, settings, sync outbox) in the app's private storage.
  It is encrypted at rest with SQLCipher once the migration has run **and** Settings shows "Database encryption: ON"
  (built and unit-tested against a stand-in; not yet run on a phone - see `docs/encryption_notes.md`). Until then, or
  if Settings says OFF, it is an ordinary unencrypted file. After migrating, a copy of the old unencrypted database is
  kept until the user deletes it in Settings.
* Photographs: `<app documents>/retina_images/visit_<unique>.<ext>` (app-private storage, not encrypted).
* Upload copies for online grading are built **in memory** only; no file is written.
* image_picker's temporary copies in the app cache folder (see "Cache sweep").

## Backups
`android:allowBackup="false"` plus `fullBackupContent` and `dataExtractionRules` that exclude every
domain, for cloud backup and device-to-device transfer. The Android build accepts the files (the merged
manifest of a debug build shows `allowBackup=false`); an actual backup/restore on a device has not been tried.

## Cache sweep
image_picker leaves a copy of every picked photo in the cache folder (read from the plugin source,
image_picker_android 0.8.13+19): a folder named with a UUID, a `scaled_<name>` file, and for camera
captures a `<uuid><digits>.jpg` file. `CacheSweeper` deletes exactly those, at the top level of the cache
folder only, never following links, and nothing else. It runs at app start, after a successful save and
when the capture screen is left. A failed save keeps the picked photo so Save can be pressed again; it is
swept when the screen is left.

## Deleting data
* **Delete patient / delete visit:** removes the rows in one transaction, then every photo file those rows
  pointed at (a file that cannot be removed does not stop the deletion). Tested: no photo file is left.
* **Delete all data on this phone** (Settings): a warning, then the user must type `DELETE`. Deletes every
  row of every table (including settings and any later table such as a sync outbox), all photo files, the
  photo folder (including files no row pointed at), and the picker leftovers, then compacts the database
  file (`VACUUM`, best effort - **not** a forensic guarantee). The doctor **stays signed in** (the account
  belongs to the doctor, and signing out needs the internet to undo). Id counters are not reset, so a new
  patient never reuses an old id (this also keeps stale in-memory state from matching a new image).
  If a photo file cannot be removed the message says how many were left.

## Logging
`AppLog` (`lib/utils/app_log.dart`) is the only thing in `lib/` that prints, and only in debug builds.
It prints the operation name plus the first line of an error, cut before any SQL statement or parameters,
with file paths replaced by a placeholder. `test/log_audit_test.dart` fails if anything else in `lib/`
prints, if a log call builds its message from interpolated values, or if a log message names a patient
field. Callers must still never pass patient data; the test and the helper are a second line of defence.

## What is not covered
Screenshots and screen recordings, RAM, a rooted phone, photos the user copies out of the phone, the
operating system's own thumbnails or gallery copies of a picked photo, and the server (see
`docs/consent_notes.md` and `docs/sync_notes.md`).
