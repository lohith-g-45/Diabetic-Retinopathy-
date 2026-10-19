# Release notes - building and checking a release APK

> **Read section 4 before you install anything on the phone.** A release APK signed with a *different* key than the
> app that is already on the phone cannot update it, and the only way past that is to uninstall - which deletes every
> patient, photo and result stored in the app.

## 1. What is configured
* **R8 shrinking and obfuscation** of the Java/Kotlin code, and removal of unused resources, in the release build
  (`isMinifyEnabled`, `isShrinkResources`). Keep rules for TensorFlow Lite, SQLCipher, flutter_secure_storage and the
  plugins are in `android/app/proguard-rules.pro`. Flutter, Firebase and AndroidX bring their own rules.
* **Signing** reads `android/key.properties` (git-ignored, with `*.jks`, `*.keystore`, `*.p12`, `*.pfx`). If it is missing or
  incomplete, the release build is signed with the **debug** key and prints a boxed **WARNING** in the build output.
  Such an APK works but must not be distributed.
* The **application id is `io.github.lohithg45.drscreening`** (renamed from `com.example.dr_screening_app`, see
  `docs/package_rename.md`). A phone that has the old app treats this as a **different app with an empty database**.
* Dart-level obfuscation is **not** switched on by default (it makes crash traces unreadable unless you keep the symbol
  files). To use it: `--obfuscate --split-debug-info=build/symbols` and keep `build/symbols` safe.

## 2. Create your own keystore (once, on your PC)
> **Done (2026-10-19 / 20).** The owner created a release keystore **outside this repository**; it is referenced only through the git-ignored
> `android/key.properties`. Its contents and path were never read, printed or committed by the tooling. The release APK signed with it is 91.4 MB
> (user-reported) and its signer certificate SHA-1 is `5c2bb81469682fb21d98c63762aedd96f4142c7a` (measured with `apksigner`), registered in Firebase.
> **Backup is required:** keep two offline copies of the keystore file *and* its passwords (password manager + USB stick). Without them no later
> update will be accepted as the same app, and the signing key cannot be recreated. **Never commit** the keystore or `key.properties`
> (`.gitignore` blocks `*.jks`, `*.keystore`, `*.p12`, `*.pfx` and `key.properties`; check with `git check-ignore -v android/key.properties`).
> The steps below are kept for reference and for anyone who has to create a second keystore.

You choose the passwords. **Never paste them into a chat, a file in this repository, or a commit.** Keep two offline
copies of the keystore file and the passwords (a password manager and a USB stick): if you lose the keystore you can
never publish an update that Android accepts as the same app.

In PowerShell (use the `keytool.exe` of your JDK; `flutter doctor -v` shows where Java is):
```
keytool -genkeypair -v -keystore "$HOME\dr-screen-release.jks" -storetype JKS -keyalg RSA -keysize 2048 -validity 10000 -alias dr_screen
```
It asks for a keystore password, a key password and your details. Then create the file `android\key.properties`
(this exact file name, in the `android` folder) with four lines:
```
storePassword=<the keystore password you chose>
keyPassword=<the key password you chose>
keyAlias=dr_screen
storeFile=C:/Users/<you>/dr-screen-release.jks
```
Check that git ignores it (it must print a rule, not nothing):
```
git check-ignore -v android/key.properties
```

## 3. Build
```
flutter build apk --release --dart-define=DR_API_KEY=<the server key, from your password manager>
```
The server key is read only from `--dart-define`; it is not stored anywhere in the project. Without it the app builds and works,
but online grading and sharing say "not available in this build". The APK is
`build\app\outputs\flutter-apk\app-release.apk`. A debug-signed build prints the WARNING box; a properly signed one does not.

Check which key signed it (Android SDK build-tools):
```
apksigner verify --print-certs build\app\outputs\flutter-apk\app-release.apk
```
"CN=Android Debug" means the debug key; your own certificate means your keystore. To get the SHA-1 that the Firebase console and
the Google Cloud API-key restriction ask for: `keytool -list -v -keystore "$HOME\dr-screen-release.jks" -alias dr_screen`.

## 4. Before you install on the phone: do not lose the data
* The app on the phone today was installed from a **debug** build, so it is signed with the **debug key**.
* A release APK built **without** `key.properties` is signed with the same debug key: `adb install -r app-release.apk`
  **updates it in place and keeps the data**. Use this for the checks below.
* An APK signed with **your own keystore** is a different identity. `adb install -r` fails with
  `INSTALL_FAILED_UPDATE_INCOMPATIBLE`; the only way forward is `adb uninstall`, which **deletes the database and all photos**.
  Plan that switch together with the package rename, where the phone treats the new app as a separate, empty app anyway.
* **Never run `adb uninstall`, and never run `flutter test integration_test/...` without `--no-uninstall`** (Flutter removes the
  app afterwards otherwise).
* The database is not covered by Android backups (they are switched off on purpose). Back it up yourself **before** installing
  a release build, while the installed app is still the debug build (only a debuggable app allows `run-as`; after a release
  build is installed these commands stop working):
```
mkdir dr_backup
adb exec-out run-as com.example.dr_screening_app cat databases/dr_screening_app.db > dr_backup\dr_screening_app.db
adb exec-out run-as com.example.dr_screening_app cat databases/dr_screening_app_enc.db > dr_backup\dr_screening_app_enc.db
adb exec-out run-as com.example.dr_screening_app tar -c -C app_flutter retina_images > dr_backup\retina_images.tar
```
  (These three commands are for the app that is **already on the phone**, which was installed under the **old** id
  `com.example.dr_screening_app`. The renamed app (`io.github.lohithg45.drscreening`) is a separate app with its own empty data; after it is installed, use the new id in `run-as`.)
  Whichever of the first two files exists is your database (the second only after encryption has run). A failed command makes an
  empty file: check the sizes. If `tar` is missing on the phone, copy the photos one by one with `run-as ... cat`. Remember:
  `dr_screening_app.db` is **unencrypted patient data**; keep the backup somewhere safe and delete it when you no longer need
  it. An encrypted database backup cannot be opened without the key, which lives only in the phone's Keystore.

## 5. Release-mode speed and memory checklist (to do on the phone, not run by anyone yet)
Release builds print no logs (the log helper is silent), so use the phone's tools. Write the results in the table.

Setup: fully charged phone, other apps closed, the release APK installed with `adb install -r`, a patient with consent, two test
photos (about 12 MP and about 50 MP), online grading **off** for the offline numbers.

| # | What | How | Result |
|---|---|---|---|
| 1 | Device, Android version, free RAM | `adb shell getprop ro.product.model`, `adb shell getprop ro.build.version.release`, `adb shell cat /proc/meminfo \| findstr MemAvailable` | |
| 2 | Cold start to the first screen | force-stop the app, then `adb shell am start -W -n io.github.lohithg45.drscreening/.MainActivity`; read `TotalTime` (repeat 5 times) | |
| 3 | Memory at rest on the patient list | `adb shell dumpsys meminfo io.github.lohithg45.drscreening` -> `TOTAL PSS` | |
| 4 | On-device analysis time, 12 MP photo | screen-record the Save (`adb shell screenrecord --time-limit 20 /sdcard/save.mp4`, then `adb pull`), count frames or seconds from the tap on Save to the result dialog (5 photos) | |
| 5 | Same with the 50 MP photo | as above (the earlier debug-build figure was about 4 s) | |
| 6 | Peak memory during step 4/5 | in a loop while saving: `1..40 \| % { adb shell dumpsys meminfo io.github.lohithg45.drscreening \| Select-String "TOTAL PSS"; Start-Sleep -Milliseconds 500 }` and note the maximum | |
| 7 | Memory after the result (should come back down) | `dumpsys meminfo` 30 s later | |
| 8 | Online grading round trip (switch on, patient with consent) | time from Save to the online bars; note whether the server was asleep ("waking up" message) | |
| 9 | Encryption | Settings shows "Database encryption: ON" (or OFF with a reason) | |
| 10 | Everything still works in the release build | sign in, add a patient, take a photo, save, see the result, banner, consent, Settings, About, Delete patient | |
| 11 | R8 sanity | the analysis runs (TensorFlow Lite), the database opens (SQLCipher), sign-in works (Firebase), the encryption key survives a restart (secure storage) | |

Targets carried over from earlier work (not guarantees): the debug-build preprocessing averaged about 0.5-0.85 s per photo and
the synthetic 50 MP photo took 4.2 s; a release build should be faster. Report anything over 5 s for a 12 MP photo.

## 6. The release build that was made while preparing this (on the PC only; nothing was installed anywhere)
`flutter build apk --release` was run from a **throwaway copy** of the project (so the real project folder was not touched),
without a `key.properties` and without a server key. It **succeeded**.

* **Signed with the debug key** (`apksigner verify --print-certs` shows `CN=Android Debug`), as designed when `key.properties`
  is missing; the build prints the boxed WARNING on the error stream (checked by building again after making it louder: Flutter
  hides ordinary Gradle log lines).
* **Size: 94,683,890 bytes = 90.3 MB** for the "fat" APK that contains all three phone architectures. What is in it (compressed
  size inside the APK):

| Part | MB |
|---|---|
| native libraries, x86_64 (emulators/Chromebooks) | 33.2 |
| native libraries, arm64-v8a (this phone and most modern phones) | 29.4 |
| native libraries, armeabi-v7a (old 32-bit phones) | 23.4 |
| TensorFlow Lite model (`dr_model.tflite`) | 2.5 |
| Java/Kotlin code after R8 (`classes.dex`) | 1.2 (2.8 before compression) |
| Flutter assets, resources, signature files | 0.4 |

  Largest single files: `libflutter.so` (Flutter engine) 11.1 MB on arm64, `libapp.so` (the compiled Dart app) 6.8 MB,
  `libtensorflowlite_jni.so` 4.1 MB, `libsqlcipher.so` (database encryption) 5.0 MB. An **arm64-only install is about
  33.5 MB**; `flutter build apk --release --split-per-abi` produces one APK per architecture (use the arm64-v8a one for the
  phone), and an app bundle (`flutter build appbundle`) lets Google Play deliver only the right parts. SQLCipher adds about 5 MB per
  architecture compared with the unencrypted build.
* **R8 ran** (mapping, usage and seeds files were produced; the `usage.txt` of removed code is 1.6 MB) and reported **no
  missing classes** (no `missing_rules.txt`), so the keep rules in `proguard-rules.pro` were enough for the build.
* **What this does NOT prove:** the release APK was never installed or run. Obfuscation can break reflection-heavy libraries
  at run time (TensorFlow Lite, SQLCipher, Firebase, secure storage); rows 9-11 of the checklist above exist to catch that on
  the phone. If something fails there, the first thing to look at is `android/app/proguard-rules.pro`.
* **Not built: the path WITH a real keystore.** By rule no keystore was created, so the branch of `build.gradle.kts` that reads
  `android/key.properties` and signs with it has only been checked by reading and by `test/release_config_test.dart`. The first
  time you build with your own keystore, run `apksigner verify --print-certs` (section 3) and confirm it shows your certificate
  and that the WARNING box is gone.

## 7. Update (2026-10-19 / 20): the release build signed with the owner's keystore, run on the phone
Superseding section 6 (which was a debug-signed build that was never installed): a release APK (91.4 MB, user-reported) signed with the owner's own keystore was
installed and used on the phone. Because the application id *and* the signing key are both different from the old debug app, Android installed it as a **separate
new app** (not an update), with an empty database; the old app and its data remained untouched. User-reported results: sign-in, "Server key: set in this build",
"Database encryption: ON", offline screening in flight mode, online grading, sync (server count 6 to 7, measured) and survival of a force-stop restart all worked.
That is the R8 sanity check of section 5, rows 9-11, passed for those features. The speed and memory table (rows 1-8) has not been reported.
Full table: `docs/FINAL_REPORT.md` section 10.
