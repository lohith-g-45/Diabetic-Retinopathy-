# Renaming the application id (package name)

**Status: DONE (2026-10-19 / 20), with one step deliberately deferred.**
The application id was `com.example.dr_screening_app` (a placeholder prefix that Google Play does not accept) and is now **`io.github.lohithg45.drscreening`**
(merged to `main`, `1c15c4b`). In the repository: Gradle `namespace` and `applicationId`, the `MainActivity.kt` package and folder,
`android/app/google-services.json` (downloaded from the Firebase console for the new Android app), the Android block of `lib/firebase_options.dart`
(the app id; the API key and sender id were identical for both apps), and the tests that quote the id.

What has been seen since (all **user-reported** unless marked):
* Sign-in works under the new id, in the debug build and in the release build signed with the owner's own keystore.
* The release signer certificate SHA-1 is `5c2bb81469682fb21d98c63762aedd96f4142c7a` (**measured** with `apksigner`) and it is **registered in Firebase**.
* The new id is a **separate app with an empty database**. The old app (`com.example.dr_screening_app`) and its data are still on the phone. That data **cannot be
  moved**: the database key lives in the old app's Android Keystore and is bound to that app. The old app also still holds its unencrypted pre-encryption
  copy until it is uninstalled.

**Deferred - still open:** the Google Cloud API key used by Firebase is currently **unrestricted** (section 2). If you restrict it later, you must add **every**
package + SHA-1 pair that signs in, or those builds stop working: (1) the old debug build (`com.example.dr_screening_app` + the debug key's SHA-1), (2) the new debug build
(`io.github.lohithg45.drscreening` + the debug key's SHA-1) and (3) the new release build (`io.github.lohithg45.drscreening` + `5c2bb81469682fb21d98c63762aedd96f4142c7a`).
The id can **never be changed again** once the app is on Google Play.

## 0. What the phone will do (read before you start)
Android treats the new id as a **different app**. Installing it does **not** update the old one:
* the new app starts with an **empty database and no photographs**;
* the old app (with all its patients) stays installed beside it until you uninstall it, which **deletes its data**;
* the encryption key of the old app cannot be read by the new one, and patient records are not moved by anything automatic.

So before you retire the old app: back up its database and photos with the commands in [release_notes.md](release_notes.md) section 4
(that needs the old app to be a debug build), and decide whether the records have to be carried over (there is no tool for that; if
the phone only holds test data, simply start fresh). Do not uninstall the old app until you are sure.

## 1. Firebase console (do this FIRST, otherwise sign-in breaks)
1. Open the Firebase project `dr-screening-app-5f721` -> Project settings -> *Your apps*.
2. **Add app -> Android** with the **new** package name. (The package name of an existing registered app cannot be edited.)
3. Add the SHA-1 and SHA-256 fingerprints of every key you will build with: the **debug** key (`keytool -list -v -keystore
   "%USERPROFILE%\.android\debug.keystore" -alias androiddebugkey -storepass android -keypass android`) and your **release**
   keystore (`keytool -list -v -keystore <your.jks> -alias <alias>`). Email/password sign-in works without them; Google sign-in,
   phone auth and App Check would not.
4. Download the new **`google-services.json`** for that app.
5. In *Authentication* check that Email/Password is still enabled (it is project-wide).
6. Existing doctor accounts keep working: they belong to the project, not to the app.

## 2. Google Cloud console - API key restrictions (DEFERRED: the key is currently unrestricted)
Console -> *APIs & Services* -> *Credentials*. For the Android API key(s) that Firebase created (named like "Android key"):
* Application restriction = **Android apps**; add an entry for the **new package name** with the SHA-1 of the **debug** key, and another
  entry with the SHA-1 of the **release** key. Remove the old package entries once you have retired the old app.
* API restriction: only the APIs the app uses (Identity Toolkit API and Token Service API for e-mail sign-in; add Firebase Installations
  if prompted).
Do both entries (debug and release) or either build will fail to sign in.

## 3. Files in this repository that change
| File | Change |
|---|---|
| `android/app/build.gradle.kts` line 50 | `namespace = "<new id>"` |
| `android/app/build.gradle.kts` line 61 | `applicationId = "<new id>"` |
| `android/app/src/main/kotlin/com/example/dr_screening_app/MainActivity.kt` | line 1 `package <new id>`; **move** the file to `android/app/src/main/kotlin/<new/id/as/folders>/MainActivity.kt` and delete the empty old folders |
| `android/app/google-services.json` | replace with the file downloaded in step 1.4 (its `package_name` must equal the new id) |
| `lib/firebase_options.dart` | replace the `android` block (`appId`, and `apiKey`/`messagingSenderId` if they changed) - easiest is `dart pub global activate flutterfire_cli` then `flutterfire configure` and choose the new Android app |
| `AndroidManifest.xml` (`android/app/src/main/AndroidManifest.xml`) | normally nothing: the activity is written as `.MainActivity` and the id comes from the namespace. Check that no fully-qualified old id appears |
| `test/release_config_test.dart` lines 37-38 | the two `contains('... com.example.dr_screening_app ...')` assertions - update to the new id (this test exists to stop an accidental rename, so a rename must update it knowingly) |
| `test/sync_payload_test.dart` line 94 | only a sample path in a test string; update for tidiness |
| `integration_test/model_verification_test.dart` line 56 | a `/data/data/<id>/cache/...` path; update |
| `docs/release_notes.md`, `docs/FINAL_REPORT.md` and any note quoting `adb ... run-as com.example.dr_screening_app` or `am start -n .../.MainActivity` | update the id in the commands |

Search to be sure nothing is left: `git grep -n "com.example.dr_screening_app"`. Then `flutter clean`, `flutter pub get`, build, and run the
tests; `release_config_test.dart` must pass with the new id.

The Dart package name (`name: dr_screening_app` in `pubspec.yaml`, used in `import 'package:dr_screening_app/...'`) is **separate** from the
Android application id and does not need to change; renaming it would touch every import.

## 4. Things that depend on the id but live elsewhere
* **Signing key:** a new id means a new app identity anyway, so this is the natural moment to switch from the debug key to your own keystore
  ([release_notes.md](release_notes.md) section 2). Use the same keystore for every later update.
* **The grading/sync server** does not look at the package name; nothing to change there.
* **Google Play** (if ever): the id is permanent after the first upload.
* **App label** shown to users ("DR Screen") is set in the manifest and is independent of the id.

## 5. Order of operations (checklist)
1. Back up the phone's data (only if it matters).
2. Firebase: register the new app, add fingerprints, download `google-services.json`.
3. Google Cloud: add the new package + SHA-1 entries to the API key.
4. Edit the files in section 3 on a new git branch; `git grep` for leftovers.
5. `flutter analyze`, `flutter test --exclude-tags "experiment || golden"`.
6. Build and install the new app on the phone **beside** the old one; check sign-in, a patient, a photograph, a result.
7. Only when satisfied: uninstall the old app (deleting its data).
