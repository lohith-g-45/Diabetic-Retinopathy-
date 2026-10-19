# Robustness - notes

What happens when things go wrong, what was changed to make it safe, and what was **not** verified on a phone.
Every row below has an automated test; none of it has been exercised on real hardware by this work.

## Errors never reach the screen as raw text
* `lib/utils/error_handling.dart`: the whole app runs in one guarded zone (`runZonedGuarded`);
  `FlutterError.onError` and `ErrorWidget.builder` are replaced. A widget that fails to build is drawn as a fixed
  "Something went wrong / This screen could not be shown" box; every error goes to the log helper (debug builds
  only; nothing in release). The start-up (Firebase, database) has its own "The app could not start / Try again"
  screen. Tests: `error_handling_test.dart`.
* `test/error_messages_audit_test.dart` scans the source of every screen and widget for code that would put an
  exception, a stack trace, a library message or `snapshot.error` on screen, requires every `catch` that uses the
  error to log it, and checks every fixed message the app can show (save/analysis/consent/sign-in/online/encryption/
  start-up texts, the consent text, the About text) for technical-looking content (`Exception`, paths, `package:`...).
  The checker itself is tested with real examples of bad text.
* Fixed while doing this: the login screen showed a raw Firebase code in its fallback message
  ("Authentication failed (some-code)") and called `setState` after `await` without checking the screen still
  existed. It now has plain messages including "no connection" and "too many attempts", and never shows the code.

## Failure table
| What goes wrong | What the doctor sees | Test |
|---|---|---|
| Camera permission refused | "Camera permission is required to take a photo." (+ "Settings" shortcut when refused permanently); picker never opened | `image_capture_screen_test.dart` |
| Gallery (no permission needed, see below) | works; never asks | same |
| Picker fails (no camera, crash, permission plugin error) | "Could not open the camera / the photo picker. Please try again." | same |
| Storage full / photo copy fails / database write fails while saving | "Could not save this visit. Nothing was stored. Please try again." (rows are one transaction, the copied photo is deleted, the picked photo is kept for a retry) | `visit_save_service_test.dart`, `image_capture_screen_test.dart` |
| Model cannot load / photo cannot be decoded | visit saved; "The visit was saved, but the photo could not be analysed..." and an "Analyse again" button | same, `visit_detail_reanalyse_test.dart` |
| Photo file missing when viewing | broken-image icon, rest of the screen works | existing tests |
| Database error loading the patient list / a patient's visits / a visit | plain message + **Try again**; works again once the problem is gone | `db_error_paths_test.dart` |
| One visit's photo/result cannot be read | that visit is still listed, without photo/result | same |
| Database error deleting a patient / a visit | "Could not delete ... Nothing was changed." | same |
| Database error saving a patient | "Could not save the patient. Nothing was stored." | `add_patient_consent_test.dart` |
| Sign-in fails (wrong password, no connection, ...) | plain message per case, never the code | `login_screen_test.dart` |
| Sign-out fails | "Could not sign out. Please try again." | `db_error_paths_test.dart` |
| Online grading: 401 / 400 / 413 / 5xx / timeout / no network / no key / consent | plain message per case (existing) | `online_grading_card_test.dart` |
| Sharing: refused key, no connection, server error | "Sync now" tells which; records stay queued | `settings_sync_test.dart`, `sync_service_test.dart` |
| Encrypted database cannot be unlocked | the app does not start; explanation + Try again | `encryption_ui_test.dart` |
| Anything uncaught | logged (debug), never shown; broken widgets get the plain box | `error_handling_test.dart` |

Not covered: a photograph so large that decoding it exhausts memory. The offline pipeline was run on a synthetic
49.9-megapixel JPEG without crashing (earlier work), but a larger one, or a phone with less free memory, may still
fail; in that case the failure is an out-of-memory condition inside the decoder, which the guarded zone cannot turn
into a message.

## Permissions (least privilege)
The merged manifest of a debug build (all plugins included) was inspected with `aapt2 dump permissions`:
`INTERNET`, `CAMERA`, `READ_MEDIA_IMAGES`, `READ_EXTERNAL_STORAGE` (max SDK 32), `ACCESS_NETWORK_STATE`,
`READ_GSERVICES`, the AndroidX `DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION`, **`WRITE_EXTERNAL_STORAGE`** and
**`READ_PHONE_STATE`**. The manifest merger report shows the last two were *implied* ("`org.tensorflow.lite.gpu.api`
has a targetSdkVersion < 4"): the bundled `litert-gpu-api` library declares no target SDK, so the build assumes a
legacy app and adds them. Nothing in the app uses either.

| Permission | Decision | Why |
|---|---|---|
| `INTERNET` | kept | online grading, sharing, sign-in |
| `CAMERA` | kept | the "Capture Photo" button. It could be dropped (image_picker can use the system camera app without it) but that was not tried on a phone, so it stays |
| `ACCESS_NETWORK_STATE`, `READ_GSERVICES`, `DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION` | left to the libraries | added by Firebase / Play services / AndroidX; not ours to remove |
| `WRITE_EXTERNAL_STORAGE`, `READ_PHONE_STATE` | **removed** (`tools:node="remove"`) | implied by an old library, unused |
| `READ_MEDIA_IMAGES`, `READ_EXTERNAL_STORAGE` | **removed**, and the gallery "Photos" permission request in the code is gone | see below |

**Gallery without a permission - what was verified:** reading `image_picker_android` 0.8.13+19 (the version in
use): the gallery button opens Android's photo picker (`ActivityResultContracts.PickVisualMedia`) or, where that is
unavailable, the system document picker (`Intent.ACTION_GET_CONTENT`). Both hand the app only the chosen photo and
need no storage permission; the only permission the plugin ever checks is `CAMERA`. **Not verified:** a real gallery
pick on the phone after the change. If it fails there, the app shows "Could not open the photo picker" and the
permission lines can be restored.

## Large text
All main screens were laid out at **150%** text on a 360x740 phone (and the list/patient/add/settings screens at
**200%**) with no overflow (`test/large_text_test.dart`: 15 tests). Real overflows it found and that were fixed:
the online-grading card header (text not allowed to wrap), the patient page (fixed cards plus a list could not fit:
the whole page now scrolls), and the "database locked" screen (now scrolls and stays centred when there is room).
The probability bars' label and percentage columns now grow with the text size.

## Empty and loading states
Patient list: spinner / "No patients yet. Tap + to add one." / "No patients match your search." / error with Try
again. Patient page: spinner / "No visits recorded yet." / error with Try again. Visit page: spinner / error with
Try again / "No diagnosis recorded for this visit." with "Analyse again". Settings, About, consent: static or
already had spinners.

## Dark / light
The app is **light mode only** (`AppTheme.light`; there is no dark theme). The About screen says so. The dark colours
in the uncertain-result banner remain in the code for a possible future dark theme but are not used or claimed.
