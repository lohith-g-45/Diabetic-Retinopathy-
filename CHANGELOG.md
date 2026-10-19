# Changelog

All notable changes to DR Screen. The app is a college project and has **no released version**; `pubspec.yaml` says
`1.0.0+1` only because Flutter requires a number. Nothing here has been clinically validated.

## Unreleased (branch `feature/software-complete`)

### Added
- **Patient consent** (database v3): versioned plain-language wording (v1, then v2), recorded under the doctor's account, withdrawable and
  re-recordable; online grading is blocked without it, in the service layer; consent card on the patient page.
- **Sharing of de-identified results** (database v4): optional, off by default; whitelisted payload with a random patient code, age bands and
  no photo; consent v2 required; outbox with retry/backoff and *Sync now*.
- **Database encryption** with SQLCipher: verified, crash-safe migration of the existing database, key in the Android Keystore, blocked screen
  instead of an empty database when the key is lost, visible status in Settings, optional removal of the old unencrypted copy.
- **Privacy tools**: *Delete all data on this phone* (typed confirmation), sweep of photo-picker leftovers from the cache, *About and disclaimer* screen.
- **Robustness**: global error handler, start-up failure screen, plain messages and *Try again* on every database error, plain sign-in messages.
- **Usability**: form validation and keyboards, patient search by name or phone, visits newest first, clear eye labels, "on-device" / "online"
  wording, confirmation before discarding an unsaved visit.
- **Release configuration**: R8 shrinking, signing from a git-ignored `key.properties` with a loud debug-key warning.
- **Documentation**: README, user guide, architecture, topic notes, known limitations, package-rename guide, final report; CI workflow.

### Verified on a phone (user-reported, 2026-10-19 / 20)
- Release APK (91.4 MB) signed with the owner's own keystore (kept outside the repository) installed as a new app: sign-in, "Server key: set in this build",
  "Database encryption: ON", offline screening in flight mode, online grading, sync and a force-stop restart all worked; the old app's data was still present.

### Changed
- Sync storage on the server (separate backend repository) moved from an ephemeral SQLite file to Postgres on Neon; persistence confirmed across a Render restart (measured).
- Application id renamed from `com.example.dr_screening_app` to `io.github.lohithg45.drscreening` (Firebase app, `google-services.json`, `firebase_options.dart`, `MainActivity` package, tests, docs). A phone with the old app gets a second, empty app.
- Online upload copy no longer carries EXIF metadata.
- Android permissions reduced to `INTERNET` and `CAMERA`.
- Debug logging redacts SQL, parameters and file paths.

### Removed
- The internet-sourced sample photographs are no longer tracked (folders `dr images`, `non dr images`, `test images`, `ppt images`; now git-ignored).
  They remain in older commits - keep the repository private.
- All `avoid_print` analyzer findings (tests now use `debugPrint`).

## Earlier work (merged to `main` before this branch)
- On-device binary model (`No DR` / `Referable DR`) with preprocessing matched to the trainer's pipeline.
- Optional online 5-class grading through the FastAPI server, with the uncertainty banner.
- Early fixes: image-copy handling, deletion of images with their records, and other p0 fixes.
