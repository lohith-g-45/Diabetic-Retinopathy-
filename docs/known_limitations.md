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
   It identifies the app, it does not authenticate a person. Treat the server as being open to anyone holding an APK, rate-limit it, and rotate
   the key if an APK leaks.
8. **Encryption of the database was only tested against a stand-in codec.** The real SQLCipher codec and the loss-of-key behaviour need the
   on-device test (`integration_test/encryption_device_test.dart`) on a phone; it has not been run. If the Keystore is unusable the app falls
   back to an unencrypted database and shows OFF in Settings. If the key is lost (for example the app's data is cleared, or the Keystore is reset) the records **cannot be recovered**.
9. **The consent wording has not been reviewed by an ethics committee** and is not legal advice. It is in plain language written by the
   developers. Use test images only until your committee has approved the text and the study.
10. There is **no guardian / minor flow**: consent is recorded for the patient by the doctor; consent on behalf of a child or an adult unable
    to consent is not handled.
11. Sharing sends de-identified records, but de-identification is limited to the fields removed (name, phone, notes, photo, exact age and
    date). Age band + sex + month + eye in a small community can still single out a person.
12. Deleting data on the phone cannot recall anything already received by a server.

## Server and network
13. **The free Render server's storage is ephemeral.** Records received by the sync endpoint can disappear when the server restarts or
    redeploys, unless a persistent database or disk is attached (none is set up; see [sync_notes.md](sync_notes.md)).
14. The free server sleeps after about 15 minutes idle; the first online request can take about a minute. Online grading is never retried
    automatically.
15. The sync behaviour was exercised only against a local fake modelled on the server's source; the deployed server was not tested by this
    work.

## Software and process
16. **The release build has never been installed or run.** It builds, but R8 shrinking can break reflection-heavy libraries (TensorFlow Lite,
    SQLCipher, Firebase) at run time; the phone checklist in [FINAL_REPORT.md](FINAL_REPORT.md) is the test.
17. The signing path that uses a real keystore was never built (no keystore may be created by the tooling). Until the owner creates one, release
    builds are signed with the debug key and must not be distributed.
18. The application id was changed from the placeholder `com.example.dr_screening_app` to `io.github.lohithg45.drscreening`, but this has only been built, never installed: a phone that has the old app gets a second, empty app ([package_rename.md](package_rename.md)).
19. The no-permission gallery path (photo picker without storage permission) was verified from the plugin's source code and not on every
    Android version.
20. **English only.** There are no translations, and the text size and screen-reader behaviour were tested only to 150 % text size.
21. Android only. No iOS, web or desktop target is supported or tested.
22. The CI workflow has not run yet. Tests were only ever run on Windows; the first run on Linux may reveal path-related failures.
23. The repository history still contains internet-sourced sample photographs and a presentation; the repository must stay private
    ([repository_hygiene.md](repository_hygiene.md)).
24. A phone that is lost, wiped or replaced loses its records: there is no backup and no sync of patient records, by design.
