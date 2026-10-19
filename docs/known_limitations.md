# Known limitations

Read this before relying on any result from DR Screen, and before putting it in front of real patients. Everything below is true of the
current code; where something has not been tested, it says so.

## Clinical
1. **No clinical validation.** The app is a college project. It is not a medical device, has no regulatory approval, and no study has compared
   its output with clinician grades. Results are screening estimates, not diagnoses.
2. **Accuracy on photographs from the real camera rig is unmeasured.** The on-device preprocessing was matched to the trainer's pipeline and
   tested on the parity image set described in [offline_preprocessing_notes.md](offline_preprocessing_notes.md)). Photographs from the
   project's own optical attachment (+20D lens and LED) look different, and nobody has measured what that does to the answers.
3. **The 5-class online model is weak on Severe and Proliferative disease** - the very grades that matter most. A "No DR" or "Mild"
   from the online model must not be read as reassurance.
4. **The warning-banner thresholds are unvalidated heuristics** (`lib/services/uncertainty_check.dart`: online confidence < 0.50, any-DR
   >= 0.50, on-device confidence < 0.70). They were chosen by judgement. Absence of a banner does not mean a result is right.
5. The on-device model is **binary** (No DR / Referable DR); it cannot say how severe the disease is, and its confidence is not a
   calibrated probability of disease.

## Privacy and security
6. **Photograph files are not encrypted.** Only the database is (SQLCipher). Photos sit in the app's private folder, protected by Android's
   app sandbox and the phone's screen lock, not by encryption. A rooted phone or a forensic copy can read them.
7. **The server key can be extracted from the APK.** The key is compiled in through `--dart-define`; anyone who has the APK can recover it.
   It identifies the app, it does not authenticate a person. This is **accepted for the prototype**. Treat the server as being open to anyone holding an
   APK, rate-limit it, and rotate the key if an APK leaks.
8. **Database encryption is only partly verified on a phone.** The release build shows "Database encryption: ON" (user-reported), so the real SQLCipher
   codec and the Keystore worked on a fresh database. **Not yet exercised:** migrating an existing unencrypted database (the renamed app started empty), the
   key-loss "blocked" screen, and `integration_test/encryption_device_test.dart`. If the Keystore is unusable the app falls back to an unencrypted database
   and shows OFF in Settings. If the key is lost (for example the app's data is cleared, or the Keystore is reset) the records **cannot be recovered**.
9. **The consent wording has not been reviewed by an ethics committee** and is not legal advice. It is in plain language written by the
   developers. Use test images only until your committee has approved the text and the study.
10. There is **no guardian / minor flow**: consent is recorded for the patient by the doctor; consent on behalf of a child or an adult unable
    to consent is not handled.
11. Sharing sends de-identified records, but de-identification is limited to the fields removed (name, phone, notes, photo, exact age and
    date). Age band + sex + month + eye in a small community can still single out a person.
12. Deleting data on the phone cannot recall anything already received by a server.

## Server and network
13. **Sync storage is now persistent but is a free service.** Records are kept in Neon Postgres (free tier, Singapore), and survived a Render restart
    (measured). The free tiers can be paused, limited or removed by the providers: keep your own backups (`D:\dr_backend\docs\persistent_storage.md`
    in the backend repository, section 5). If the database is unreachable the server answers 503 and the phone retries later.
14. The free Render server sleeps when idle; a cold start takes **30-50 s** (user-reported) and the first online request can take up to about a minute.
    Online grading is never retried automatically.
15. Sync was first exercised against a local fake of the server, and has since been used against the deployed server (the diagnosis count rose 5 to 6 to 7,
    measured). Sustained or concurrent use has not been tested.
## Software and process
16. **The release build has been installed and used on the phone** (user-reported, 2026-10-19 / 20): sign-in, database encryption ON, offline screening,
    online grading, sync and a force-stop restart worked. Not every feature was exercised in the release build (see `FINAL_REPORT.md` section 9), so R8 shrinking
    could still break something that was not used.
17. The release APK is signed with the owner's own keystore, kept **outside the repository** and never committed. If the keystore or its passwords are lost, no
    later update will be accepted as the same app: keep two offline copies. The Gradle fallback to the debug key (with a loud warning) still exists when
    `key.properties` is missing; such an APK must not be distributed.
18. The application id is now `io.github.lohithg45.drscreening` (was `com.example.dr_screening_app`). It is a **separate app with an empty database**; sign-in works under it (user-reported).
    The old app and its data remain on the phone and **cannot be moved** to the new one (the database key is bound to the old app's Keystore). The old app
    also keeps its pre-encryption **unencrypted** database copy until the user uninstalls it ([package_rename.md](package_rename.md)).
19. The no-permission gallery path (photo picker without storage permission) was verified from the plugin's source code and not on every
    Android version.
20. **English only.** There are no translations, and the text size and screen-reader behaviour were tested only to 150 % text size.
21. Android only. No iOS, web or desktop target is supported or tested.
22. The CI workflow has not run yet. Tests were only ever run on Windows; the first run on Linux may reveal path-related failures.
23. The repository history still contains internet-sourced sample photographs and a presentation; the repository must stay private
    ([repository_hygiene.md](repository_hygiene.md)).
24. A phone that is lost, wiped or replaced loses its records: there is no backup and no sync of patient records, by design.
25. **The Google Cloud API key used by Firebase is unrestricted.** Restricting it was deferred. If it is restricted later, every package + SHA-1 pair must be
    added, or those builds stop signing in: old debug (`com.example.dr_screening_app`), new debug and new release (`io.github.lohithg45.drscreening`, release SHA-1 `5c2bb81469682fb21d98c63762aedd96f4142c7a`).
26. **Until the old app is uninstalled, its data stays on the phone,** including the unencrypted copy made before encryption existed. Uninstalling deletes that data for good;
    decide first whether any of it is needed (it cannot be imported into the new app).
