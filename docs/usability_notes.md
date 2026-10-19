# Usability - notes

Small, tested changes. Each has automated tests; none has been tried by a doctor.

| Change | Detail |
|---|---|
| **Search by name or phone** | The patient list searches the name and the phone number. Phone numbers also match by digits only, ignoring spaces, dashes, dots and brackets in the stored number ("98765 43210" finds "+91-98765-43210"); a digit search needs 3 or more digits so that "1" does not match every number as a number. `%` and `_` typed by the user are matched literally. Only the newest search may update the screen (typing fast cannot show old results). `DatabaseHelper.searchPatients`. |
| **Newest visit first** | The patient screen sorts visits by visit date (newest first), then by entry order. The database method keeps its old default (oldest first); the screen asks for `newestFirst: true`. |
| **Clear eye labels** | "Eye: Left (L)" / "Eye: Right (R)" on the patient screen and the visit screen title (`eyeLabel`). The database still stores `L` / `R`. |
| **Confirm before leaving an unsaved visit** | On the New Visit screen, the back button or gesture asks "Discard this visit?" (Keep editing / Discard) when a photo is picked or notes are typed. Not asked when nothing was entered, after a successful save, or while saving (back is blocked while saving). After a failed save the work still counts as unsaved. Discarding removes the picked photo's temporary copy. |
| **One vocabulary** | The result computed on the phone is the **on-device** result (on-device screening); the server's is the **online** result (online detailed grading). "Offline" is used only for the state of the connection. Changed: the banner lines ("The on-device and online results disagree." ...) and "Save without consent (on-device screening only)". `test/terminology_test.dart` scans all UI strings and fails if a result is called "offline". |
| **Patient form** | Name: 2 to 100 characters, word capitalisation, name keyboard. Age: digits only, at most 3, 1 to 120, number keyboard. Phone: phone keyboard, only digits and `+ - ( ) .` and spaces accepted, 7 to 15 digits (the international maximum), stored as typed. Messages say what to fix. (Pure functions in `lib/utils/patient_validation.dart`.) |

What these changes did **not** do: the age limit (1 to 120) rejects an age under 1 (a baby aged 0 cannot be entered)
and the phone rule rejects numbers with extension text; both are judgement calls, easy to change in
`patient_validation.dart`. Patients saved earlier with a phone number that no longer passes the rule keep it; the rule
only applies the next time that patient is edited.
