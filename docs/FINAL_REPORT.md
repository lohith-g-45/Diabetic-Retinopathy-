# Final report - autonomous run, stages 1-10

Branch `feature/software-complete` (cut from `feature/consent`, which was cut from `main` at `017c618`). **Nothing was pushed, merged,
force-pushed or rewritten.** The phone was never touched (no adb, no install, no `flutter run`). No key, password or keystore was
read, written or created.

> The app is a college project: **not a medical device, not clinically validated.** See [known_limitations.md](known_limitations.md).

## 1. Status of each stage

| Stage | What | Status | Notes / reason |
|---|---|---|---|
| 1 | Patient consent (schema v3) | **done** | Run earlier on `feature/consent` (6 commits). [consent_notes.md](consent_notes.md) |
| 2 | Privacy hardening | **done** | Picker-cache sweep, Delete-all-data, About screen, log redaction + audit test. [privacy_notes.md](privacy_notes.md) |
| 3 | Consent v2 + de-identified sharing (schema v4) | **done** | Verified against a **local fake server** only; deployed server not tested. [sync_notes.md](sync_notes.md) |
| 4 | Database encryption (SQLCipher) | **done, partly verified on a phone** | Logic fully tested with a stand-in codec. The release build on the phone shows "Database encryption: ON" (user-reported), so the real SQLCipher + Keystore ran on a fresh database. **Not yet exercised:** migrating an existing unencrypted database (the renamed app started empty), the key-loss screen, and `integration_test/encryption_device_test.dart`. [encryption_notes.md](encryption_notes.md) |
| 5 | Robustness | **done** | Error handler, plain messages, Try again, permissions reduced to INTERNET + CAMERA, 3 real large-text overflows fixed. [robustness_notes.md](robustness_notes.md) |
| 6 | Usability | **done** | Validation, search, ordering, labels, leave-prompt. [usability_notes.md](usability_notes.md) |
| 7 | Release readiness | **done, verified on a phone** | R8 + signing config. Release APK (91.4 MB) signed with the owner's own keystore (kept outside the repository) was installed and used on the phone; the listed checks passed (user-reported, section 10). [release_notes.md](release_notes.md) |
| 8 | Repo hygiene, docs, CI | **done** | Photos untracked (history keeps them), analyzer clean, README/guide/architecture/changelog/CI. **CI has never run.** [repository_hygiene.md](repository_hygiene.md) |
| 9 | Package rename | **done** | Id is now `io.github.lohithg45.drscreening` (merged to `main`, `1c15c4b`); sign-in works under it (user-reported); release SHA-1 registered in Firebase. **Deferred:** restricting the Google Cloud API key. [package_rename.md](package_rename.md) |
| 10 | Final regression and this report | **done** | Section 2 |
| - | Persistent `/sync` storage (backend repo, `feature/persistent-storage`, merged `2fafb8a`) | **done, verified on Render + Neon** | Postgres on Neon; persistence survived a Render restart (measured, section 10). `D:\dr_backend\docs\persistent_storage.md` |

Nothing was skipped for failing tests.

## 2. Stage 10 results

| Check | Result |
|---|---|
| `flutter test --exclude-tags "experiment \|\| golden"` | **620 passed**, 0 failed |
| `flutter test --tags golden` (reference tensors in `D:\test_goldens`, outside the repo) | **108 passed**, 0 failed |
| `flutter analyze` | **No issues found** (0 errors, 0 warnings, 0 infos) |
| `flutter build apk --release` (throwaway copy `D:\tmp\...`, deleted afterwards) | **succeeded**, 94,683,890 bytes (90.3 MB fat APK), signed with the **debug** key, boxed WARNING printed; R8 ran and reported no missing classes. Not installed anywhere. |
| Secret scan of the whole tree (tracked + untracked, non-ignored) | No server key, keystore, password or token. Two matches, both the existing Firebase **client** key: `android/app/google-services.json:18`, `lib/firebase_options.dart:56` (tracked since before this run; restrict it - see [package_rename.md](package_rename.md) section 2) |
| Files added that are images, tensors, binaries or > 1 MB | none |

### Test counts, before and after

| | `main` at `017c618` (before) | this branch (after) |
|---|---|---|
| default run (`--exclude-tags "experiment \|\| golden"`) | 185 | **620** |
| golden run | 108 | 108 |
| analyzer findings | 11 infos (`avoid_print`) | **0** |

(The `experiment` tests are one-off measurements and are not part of either figure. The three unrelated local files named in the run
rules were left untouched.)

## 3. Database migrations (all additive; each has a test)

| Schema | Change | Upgrade test (old sample DB -> migrate -> compare) | Fresh-install test |
|---|---|---|---|
| v2 (earlier work) | online-grading columns, `app_settings` | `test/online_migration_test.dart` (v1 DB) | same file, "fresh install and upgraded end with the same schema" |
| v3 (Stage 1) | consent columns on `patients` | `test/consent_migration_test.dart` (v2 DB, with and without rows) | same file |
| v4 (Stage 3) | `patients.sync_pid`, `sync_outbox` | `test/sync_migration_test.dart` (v3 DB, with and without rows) | same file |

Not a schema change but a file-level migration: the unencrypted -> encrypted copy in `lib/db/encryption_migrator.dart`
(`test/encryption_migrator_test.dart`, 20 tests: verify-before-rename, interrupted runs, wrong/lost key, backup kept, nothing ever wiped).
Nothing in the code wipes app data or uninstalls the app, except the user-triggered, typed-confirmation **Delete all data** in Settings.

## 4. Files

**Removed from tracking (33):** all photographs in `dr images/`, `non dr images/`, `test images/`, `ppt images/` (still on disk, ignored, and still in older commits).

**Added (see `git diff --diff-filter=A --name-only 017c618..HEAD`):**
* App code: `lib/consent/consent_text.dart`; `lib/db/` `database_codec`, `database_fingerprint`, `database_key_store`, `encryption_migrator`, `encryption_service`;
  `lib/models/sync_outbox_row.dart`; `lib/screens/` `about_screen`, `consent_screen`, `database_problem_screen`; `lib/services/` `cache_sweeper`, `consent_gate`,
  `consent_service`, `data_wipe_service`, `sync_client`, `sync_payload`, `sync_service`; `lib/utils/` `error_handling`, `eye_label`, `patient_validation`;
  `lib/widgets/` `consent_text_view`, `error_retry_view`.
* Android: `android/app/proguard-rules.pro`.
* Tests (31 new files in `test/`, `test/support/fake_sync_server.dart`, `test/support/stand_in_codec.dart`) and `integration_test/encryption_device_test.dart` (**not run**).
* Docs: `README.md` (rewritten), `CHANGELOG.md`, `docs/` `DECISIONS`, `PROGRESS`, `FINAL_REPORT`, `architecture`, `user_guide`, `known_limitations`, `repository_hygiene`,
  `package_rename`, `release_notes`, `consent_notes`, `privacy_notes`, `sync_notes`, `encryption_notes`, `robustness_notes`, `usability_notes`.
* `.github/workflows/ci.yml`.

**Changed:** `.gitignore`, `pubspec.yaml`/`pubspec.lock` (sqflite_sqlcipher, flutter_secure_storage, crypto), `android/app/build.gradle.kts`,
`AndroidManifest.xml`, `lib/main.dart`, `lib/db/database_helper.dart`, `lib/models/patient.dart`, the screens and services listed by
`git diff --diff-filter=M --name-only 017c618..HEAD`, `integration_test/model_verification_test.dart` and `test/db_test.dart` (`debugPrint`).

**Deliberately not touched:** `android/build/reports/problems/problems-report.html`, `integration_test/preprocessing_parity_test.dart`,
`test/upload_copy_experiment_test.dart`, `DR_Screening_Phase2_Review.pptx` (reported only), the applicationId, `D:\dr_backend`.

## 5. Commits on this branch (all authored `Lohith G <229578579+lohith-g-45@users.noreply.github.com>`)

| Commit | Author | Subject |
|---|---|---|
| `4c6e96b` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Remove EXIF from the online upload copy |
| `7e9b9dd` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Keep SQL statements and parameters out of the debug log |
| `ccfa0de` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add consent rules, consent text and database schema v3 |
| `5dadd65` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Block online grading without patient consent in the service layer |
| `01e1692` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add the consent step, the patient consent card and the blocked online card |
| `14d3506` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Document patient consent |
| `1cc297c` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Start the progress and decisions logs |
| `9c8e8d7` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Sweep image_picker leftovers out of the cache |
| `f2e0d38` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add the About screen and Delete all data to Settings |
| `9e02368` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Redact file paths in the log helper and audit every log call |
| `e9d60dd` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Document the privacy measures |
| `a50f5ab` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add consent text v2 and make sharing need consent v2 or later |
| `e46364e` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add database schema v4 with the sync outbox and a random patient pseudonym |
| `9807d0d` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add the de-identified payload whitelist and the sync client |
| `2104a41` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add the sync service with consent gating, retry and backoff |
| `710e78e` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add the sharing switch, status and Sync now to Settings |
| `bd01bf1` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Document sharing and consent text v2 |
| `d74882c` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add the SQLCipher and secure storage packages |
| `a2771c4` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add the database codec, key store and content fingerprint |
| `b4847b4` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add the verified, crash-safe migration to an encrypted database |
| `b6e7404` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Show the encryption state in Settings and delete the old copy on request |
| `5e6f872` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add the on-device SQLCipher integration test |
| `2fee1eb` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Document database encryption |
| `a538ab6` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add a global error handler and plain start-up and error screens |
| `c3b7bb6` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Handle database errors on every screen with a message and Try again |
| `903c1cb` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Show plain sign-in messages and never the Firebase error code |
| `c33cc3a` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Drop the unused storage and phone permissions and the gallery Photos request |
| `fe07971` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Fix the overflows found at 150 percent text and add large-text tests |
| `0efa062` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Document robustness, permissions and large text |
| `d9a41cc` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Search patients by name or phone and list visits newest first with clear eye labels |
| `90675f4` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Validate the patient form and use the right keyboards |
| `2b27f6a` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Ask before leaving a new visit with unsaved work |
| `d212e7a` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Use on-device and online consistently |
| `3c0307c` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Document the usability changes |
| `d8e19dd` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Ignore keystores and key.properties everywhere in the repository |
| `b35dd97` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Sign release builds from key.properties and shrink them with R8 |
| `a0521eb` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Document building, signing and checking a release APK |
| `bf23470` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Reword a test comment that looked like a password assignment |
| `4a7cfb2` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Stop tracking internet-sourced sample photos and ignore their folders |
| `eb9b14b` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Rewrite the README for the current two-tier app and its limits |
| `f1c44ca` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add the user guide, architecture, repository hygiene notes and changelog |
| `1a322ae` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Add a CI workflow that runs the analyzer and the default tests |
| `3924686` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Record the repository hygiene stage |
| `0c3c565` | Lohith G <229578579+lohith-g-45@users.noreply.github.com> | Document the steps to rename the application id |

(44 commits before this report; the commit that adds this report is not listed in its own table.)

Decisions taken without asking are in [DECISIONS.md](DECISIONS.md) (48 entries).

## 6. What YOU must do

1. **Back up the phone's database before installing anything** (command in section 8). Do not run `adb uninstall`; do not run
   `flutter test integration_test/...` without `--no-uninstall`.
2. **Run the rest of the phone verification checklist** (section 7). Section 10 lists which rows have been reported and which have not. Still
   most valuable: migrating an existing unencrypted database and the key-loss screen (rows 1-2; the renamed app started empty).
3. **Package rename** (Stage 9): **DONE** (2026-10-19/20), except the Google Cloud API-key restriction, which was deferred and is still open ([package_rename.md](package_rename.md) section 2).
4. **Create your own release keystore** and `android/key.properties`: **DONE** (2026-10-19/20), outside the repository ([release_notes.md](release_notes.md) section 2).
   Still yours: keep two offline copies of the keystore and its passwords; losing them means no future update is accepted as the same app.
5. **Server persistence:** **DONE** (Postgres on Neon, verified on Render, section 10). Still yours: your own backups of that database
   (`D:\dr_backend\docs\persistent_storage.md` section 5). The server API key can still be extracted from any APK (accepted for the prototype).
6. **Ethics:** have your committee review the consent text ([consent_notes.md](consent_notes.md)) and the study before any real patient is used.
7. **Repository:** keep it private. Decide what to do about the old photographs, the presentation file's author properties and the two early commits' e-mail
   address ([repository_hygiene.md](repository_hygiene.md)). The software branch and the rename are merged and pushed to `main`.
8. Push the branch to see the CI workflow run for the first time; it was written but never executed (it runs on Linux; tests were only run on Windows).

## 7. Phone verification checklist

Use a **debug-signed** build so the existing install is updated in place and keeps its data. Back up first (section 8).
Use test photographs only. Tick each row and note surprises.

| # | Step | Expected result |
|---|---|---|
| 1 | Run `flutter test integration_test/encryption_device_test.dart -d <device> --no-uninstall` | All tests pass; it uses its own cache folder and test key, never your database; the app is still installed afterwards |
| 2 | Install the debug build over the existing app (`flutter run` or `adb install -r`), open it | Opens; existing patients and visits are all still there; Settings shows **Database encryption: ON** (migration happened); a `.pre_encryption.bak` copy exists, Settings offers *Delete old unencrypted copy* |
| 3 | Force-stop and reopen; reboot the phone and reopen | Still ON, still all records (the key survived) |
| 4 | Install the **release** APK (built without a keystore, debug-signed) over it with `adb install -r` | Installs as an update (no INSTALL_FAILED error); data kept; app runs - sign-in, database, analysis all work (R8 sanity) |
| 5 | Sign in with a wrong password; with no network; create a new account | Plain message each time, never a Firebase code; a user who is already signed in stays signed in without a network |
| 6 | Add a patient with bad data (age 0, name "A", phone "12") | Each field says what to fix; nothing saved |
| 7 | Add a patient: consent box | Box starts **unticked**; saving without it works; with it the patient shows "Consent recorded" |
| 8 | Patient page -> Record consent / Withdraw consent (confirm) / Record consent again | Status text follows; withdrawal keeps data; re-recording works; old-wording note shown for a v1 consent |
| 9 | New visit: Capture Photo (grant camera) | Camera opens; photo shown; Save runs the analysis in a few seconds and shows No DR / Referable DR + confidence |
| 10 | New visit: Upload from Gallery **without** granting any storage permission | The system photo picker opens and the chosen image is used; no storage-permission prompt |
| 11 | Press Back with an unsaved photo | "Discard this visit?" asks; Keep editing keeps the photo; Discard leaves |
| 12 | Save a visit; check the phone's cache (Settings -> Storage, or `adb shell run-as` on a debug build) | No leftover picker copies after leaving the capture screen |
| 13 | Dashboard search by name, then by phone; open a patient with several visits | Matches found; visits newest first; eye shown as Right/Left, wording "on-device" / "online" |
| 14 | Visit with a borderline or disagreeing result (try a blurry photo) | Yellow banner explains why; clear photos show none |
| 15 | Settings -> Online detailed grading ON (needs a build with the server key; confirm dialog) with a **consented** patient | After saving, a 5-bar result appears (first call may take ~1 minute: "waking up" message); the on-device result was already saved |
| 16 | Same with a patient **without** consent | Card says consent is needed and offers the button; nothing is uploaded |
| 17 | Switch the phone to flight mode, save a visit | Saves and analyses on-device; online card says unavailable; nothing lost |
| 18 | Settings -> Share de-identified results ON (confirm), save visits for consent-v2 patients, press **Sync now** | Status shows pending then sent counts; the server receives only the whitelisted fields (no name/phone/photo) |
| 19 | Withdraw consent for a patient with unsent records | Their pending records disappear from the queue |
| 20 | Delete a visit; delete a patient | Confirm dialogs; record and photo gone; others unaffected |
| 21 | Settings -> About and disclaimer | Shows "not a medical device", model info, what has been measured |
| 22 | Settings -> Delete old unencrypted copy | Confirm; the `.pre_encryption.bak` copy disappears; the app still opens |
| 23 | Settings -> Delete all data (type `DELETE`) - **only on a test install** | Everything removed, app back to empty; sign-in kept |
| 24 | Set Android font size to the largest and display size to large; open every screen | No cut-off text or unreachable buttons |
| 25 | Check app permissions (Settings -> Apps -> DR Screen) | Only Camera (and Internet); no storage, phone or location |
| 26 | Release speed/memory table in [release_notes.md](release_notes.md) section 5 | Fill in the numbers; investigate any photo over 5 s |
| 27 | Reopen after killing the app mid-save | App opens; note whether a half-saved visit appears (the code does not promise that it cannot) |

## 8. Backing up the database BEFORE installing (debug build installed on the phone)

```
mkdir dr_backup
adb exec-out run-as com.example.dr_screening_app cat databases/dr_screening_app.db > dr_backup\dr_screening_app.db
adb exec-out run-as com.example.dr_screening_app cat databases/dr_screening_app_enc.db > dr_backup\dr_screening_app_enc.db
adb exec-out run-as com.example.dr_screening_app tar -c -C app_flutter retina_images > dr_backup\retina_images.tar
```

(Written before the rename: these commands are for the app **already on the phone**, installed under the old id `com.example.dr_screening_app`. The renamed app is `io.github.lohithg45.drscreening` and starts with empty data.)

A failed command leaves an empty file - check the sizes; whichever of the first two exists is your database (the encrypted one exists only after
Stage 4's migration has run). `dr_screening_app.db` holds **unencrypted patient data**: keep the backup safe and delete it when you no longer need it.
An encrypted backup cannot be opened without the key, which lives only in the phone's Keystore. (`run-as` only works on a debuggable build.)

## 9. Still unverified (as of 2026-10-20)
* **Encryption:** migration of an existing unencrypted database (the renamed app started empty), the key-loss "blocked" screen, and
  `integration_test/encryption_device_test.dart` on the phone (not reported as run).
* **Phone checklist rows not reported** (section 7): 6 (form validation), 7-8 (consent box, record / withdraw), 10 (gallery without permission), 11 (discard prompt),
  12 (picker cache), 13 (search and ordering), 14 (warning banner), 16 (online card without consent), 19 (withdrawal removes unsent records), 20 (delete visit / patient),
  21 (About), 22 (delete old unencrypted copy), 23 (delete all data), 24 (large text), 25 (permission list), 26 (speed and memory table), 27 (kill during save).
  Rows 5, 15, 17 and 18 are reported only for the success path.
* The no-permission gallery path on every Android version (checked from the plugin's source only).
* CI on Linux (not reported); clinical accuracy of anything; accuracy on photographs from the real camera rig.
* The Google Cloud API key for Firebase is **unrestricted** (deliberately deferred).
* Consent text: not reviewed by an ethics committee.

## 10. Final verified state (2026-10-19 / 20)
Labels: **measured** = taken from server output (Render logs, `/sync/status`) or from a tool (`apksigner`); **user-reported** = observed on the phone by the
user and reported to me; I did not see it myself and did not touch the phone.

### Server (backend repo `D:\dr_backend`, `main` = `2fafb8a`)
| Fact | Source |
|---|---|
| Hosted on Render (free plan) with the sync data in **Neon Postgres**, project region **Singapore** | configuration, as reported |
| `/sync/status` shows `"storage": "postgres"` | measured |
| `diagnosis` count **5**, **unchanged after a Render restart** (persistence verified) | measured |
| Count **6** after the first sync from the renamed app, **7** after the release-build sync | measured |
| `predict_mem` peak on Render **255.9 MB** (five samples, 238.2 to 255.9 MB; free-plan limit 512 MB) | measured (Render logs) |
| Render free-tier cold start 30-50 s | user-reported |

### Rename and signing
| Fact | Source |
|---|---|
| Application id is now `io.github.lohithg45.drscreening` (merged to `main`, `1c15c4b`) | repository |
| Sign-in works under the new id | user-reported |
| The new id is a **separate app with an empty database**. The old `com.example.dr_screening_app` app and its data remain on the phone. Its data **cannot be moved**: the database key is bound to the old app's Keystore | by design; remaining on the phone is user-reported |
| Release keystore created by the owner **outside the repository**, referenced only through the git-ignored `android/key.properties` (its contents were never read or printed here) | user-reported |
| Release APK size **91.4 MB** | user-reported |
| `apksigner` signer certificate SHA-1 `5c2bb81469682fb21d98c63762aedd96f4142c7a` | measured |
| That release SHA-1 is registered in Firebase | user-reported |

### Release build on the phone (rows of the section 7 checklist)
| Checklist row | What was checked | Result | Source |
|---|---|---|---|
| 4 | Release APK installed and run. Note: because the id and the signing key both differ, this was a **separate new app, not an update** of the old one | worked | user-reported |
| 5 | Sign-in (success path only) | worked | user-reported |
| - | Settings shows "Server key: set in this build" | yes | user-reported |
| 2 (partly) | Settings shows "Database encryption: ON" | yes | user-reported |
| 17 | Offline screening in flight mode | worked | user-reported |
| 15 | Online grading | worked | user-reported |
| 18 | Sync; the server count went 6 to 7 | worked | user-reported + measured |
| 3 (partly) | Survival of a force-stop restart (a phone reboot was not reported) | worked | user-reported |
| - | The old app's data was still present | yes | user-reported |
| 4 (R8 sanity) | Sign-in (Firebase), database (SQLCipher), on-device model (TensorFlow Lite), secure storage all ran in the shrunk release build | no breakage seen | user-reported |

### Known limitations added or changed by this
See [known_limitations.md](known_limitations.md): unrestricted Google Cloud API key; the extractable server key (accepted); the old app and its pre-encryption
unencrypted copy remain on the phone until uninstalled; consent text not ethics-reviewed; real-rig accuracy unmeasured; photos not encrypted; Render cold start 30-50 s.
