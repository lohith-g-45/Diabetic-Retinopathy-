# DR Screen

An offline-first Android app (Flutter) that helps a doctor screen patients for **diabetic retinopathy (DR)**: keep
patient and visit records, take or pick a retina photograph, and get a result from a model that runs **on the phone**.
When a network is available the app can *optionally* ask a server for a more detailed 5-grade result.

> ## Not a medical device. Not clinically validated.
> DR Screen is a **college project**. It is **not** a medical device, has **not** been clinically validated, and has
> **not** been approved by any regulator or ethics committee. Its results are *screening estimates* that can be wrong.
> They must never replace an examination by a qualified clinician, and no treatment decision may be based on them.
> Use it only with test images, or with real patients only after your institution's ethics committee has approved it.
> See [docs/known_limitations.md](docs/known_limitations.md).

## The two tiers

| | Tier 1 - on the phone (always) | Tier 2 - online (optional, off by default) |
|---|---|---|
| Needs network | No | Yes |
| Result | `No DR` or `Referable DR` + confidence | 5 grades: No DR, Mild, Moderate, Severe, Proliferative (probabilities) |
| Model | `assets/models/dr_model.tflite` (TensorFlow Lite) | FastAPI server (separate project) |
| Photo leaves the phone | Never | Yes - a reduced JPEG copy, only with the patient's recorded consent |
| Switch | none | Settings -> *Online detailed grading* |

Everything works with **zero network**. Online features only add information; they never replace or delay the
on-device result, and a failure online never loses a visit.

A warning banner is shown when the two tiers disagree or a result is low-confidence. The thresholds behind it are
**unvalidated heuristics** (see `lib/services/uncertainty_check.dart`).

A second, separate option, *Share de-identified results with the study server*, can send anonymised result records
(no name, no phone, no photo; age in 5-year bands) after the patient has consented to the current consent text. It is off by
default. Details: [docs/sync_notes.md](docs/sync_notes.md).

## Architecture in one picture

```
 Doctor
   |
 Flutter UI (lib/screens)  --  Firebase Auth (sign-in only)
   |
 Services (lib/services)
   |-- visit_save_service ------> DrInferenceService (TFLite, on device)
   |-- online_grading_service --> consent gate --> HTTPS --> grading server (optional)
   |-- sync_service ------------> consent gate --> outbox --> HTTPS --> study server (optional)
   |
 Database layer (lib/db)  --  SQLite, encrypted with SQLCipher when the phone's Keystore allows
   |
 Photos: app-private folder on the phone (not encrypted)
```

More detail: [docs/architecture.md](docs/architecture.md).

## Running it

Requirements: Flutter 3.44 / Dart 3.12, Android SDK, an Android phone or emulator.

```
flutter pub get
flutter run
```

Online grading and sharing need the server key. It is **never stored in the project**; pass it at run/build time from
your password manager:

```
flutter run --dart-define=DR_API_KEY=<the server key>
```

Optionally `--dart-define=DR_API_BASE=<url>` points the app at another server. Without a key the app builds and works, and
the online features say "not available in this build".

Sign-in uses the Firebase project configured in `lib/firebase_options.dart` and `android/app/google-services.json`. To run
against your own Firebase project, replace both (see [docs/package_rename.md](docs/package_rename.md)).

Release builds: [docs/release_notes.md](docs/release_notes.md). **Read its section 4 before installing on a phone that
already holds data.**

## Tests

```
flutter analyze
flutter test --exclude-tags "experiment || golden"
```

* The default run uses only code and temporary files; it needs no phone, no network and no data sets.
* Tests tagged `golden` compare the image preprocessing with reference tensors that are kept **outside** the repository (they
  are derived from a data set that must not be committed). They are run on the author's PC only.
* Tests tagged `experiment` are one-off measurements.
* `integration_test/` needs a phone. **Always** run it with `--no-uninstall`, otherwise Flutter removes the app and its
  database from the phone afterwards:
  `flutter test integration_test/<file> -d <device> --no-uninstall`.
* Continuous integration (`.github/workflows/ci.yml`) runs the analyzer and the default test run on every push.

## Project layout

```
lib/
  main.dart            start-up, error handling, routing
  config/              build-time settings (server URL, key from --dart-define)
  consent/             the consent wording and its versions
  db/                  SQLite helper, schema migrations, encryption, key store
  models/              Patient, Visit, ImageRecord, Diagnosis, SyncOutboxRow
  screens/             sign-in, patient list, patient, visit, capture, settings, about
  services/            inference, preprocessing, online grading, sync, consent gate, wipe
  utils/               validation, logging helper, error messages, date formatting
  widgets/             shared widgets
assets/models/         the on-device TensorFlow Lite model
test/                  unit and widget tests
integration_test/      tests that need a phone
docs/                  design notes, user guide, release notes, limitations
android/               Android project (signing and shrinking rules in app/)
```

## Documentation

| Document | For |
|---|---|
| [docs/user_guide.md](docs/user_guide.md) | doctors using the app |
| [docs/architecture.md](docs/architecture.md) | developers |
| [docs/known_limitations.md](docs/known_limitations.md) | everyone - read before relying on a result |
| [docs/consent_notes.md](docs/consent_notes.md), [docs/privacy_notes.md](docs/privacy_notes.md) | ethics review |
| [docs/sync_notes.md](docs/sync_notes.md), [docs/online_grading_notes.md](docs/online_grading_notes.md) | the two network features |
| [docs/encryption_notes.md](docs/encryption_notes.md) | database encryption and its risks |
| [docs/release_notes.md](docs/release_notes.md), [docs/package_rename.md](docs/package_rename.md) | building, signing, renaming |
| [docs/DECISIONS.md](docs/DECISIONS.md), [docs/PROGRESS.md](docs/PROGRESS.md), [docs/FINAL_REPORT.md](docs/FINAL_REPORT.md) | how and why it was built |
| [CHANGELOG.md](CHANGELOG.md) | what changed |

## Repository hygiene (read this)

Full details: [docs/repository_hygiene.md](docs/repository_hygiene.md).

* **Keep this repository private.** Earlier commits contain sample retina photographs that were taken from the internet
  (folders `dr images`, `non dr images`, `test images`, `ppt images`) and the project review presentation. The photographs were
  removed from the current files and are git-ignored, but **removing a file does not remove it from older commits**; history
  was deliberately not rewritten. Anyone who can read the repository can still read them in old commits.
* Two early commits also carry a personal/college e-mail address in their author field.
* `DR_Screening_Phase2_Review.pptx` (about 0.8 MB, 11 slides) is still tracked. Its file properties name an author and an e-mail
  address; check them before the repository is ever shared.
* Never commit keys, keystores (`*.jks`, `key.properties`) or patient data. `.gitignore` covers the usual files, and the
  server key only ever enters through `--dart-define`.

## Limitations (short list)

No clinical validation; accuracy on photographs from the real camera rig is unmeasured; photo files are not encrypted; the
server key inside an APK can be extracted; the free server sleeps and may lose data; English only. The full list is in
[docs/known_limitations.md](docs/known_limitations.md).
