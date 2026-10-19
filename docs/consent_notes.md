# Patient consent - notes

> **This is NOT legal advice.** The consent wording (`lib/consent/consent_text.dart`,
> version `v2`; the earlier v1 wording is kept in the same file) was written by the developers, in plain language, to match what the
> app really does. It has **not** been reviewed by a lawyer, a data-protection
> officer or an ethics committee. **The institution's ethics committee must review
> and approve the wording, and the way consent is taken, before the app is used
> with real patients.** Whatever they change, change the text AND bump
> `kConsentVersion` (see "Changing the text").

## What the app does

### Recording consent
* **New patient** (Add Patient screen): the full consent text is shown in the form,
  followed by a confirmation box - *"The patient has been given this information and
  agrees."* The box is **never pre-ticked**. Two ways to save:
  * **Save patient with consent** - enabled only after the doctor ticks the box.
  * **Save without consent (on-device screening only)** - always available; the patient
    is saved with no consent, whatever the state of the box.
* **Existing patient** (Patient screen): a Consent card shows the status and offers
  **Record consent** (opens the consent text, an unticked box, and a Record button) or
  **Withdraw consent** (asks for confirmation first).
* The visit screen's online-grading card offers the same **Record consent** step when
  consent is missing.
* **Who recorded it:** the signed-in Firebase **uid** (not the e-mail address). Firebase
  keeps the signed-in user between app starts, so this also works offline. If nobody is
  signed in, recording consent is **refused** with a plain message and nothing is saved
  (an empty or placeholder value is never stored; the database layer refuses it too).

### What is stored (`patients` table, schema v3)
| Column | Meaning |
|---|---|
| `consent_given` | `1` = consent currently given, `0` otherwise. `NOT NULL DEFAULT 0` |
| `consent_at` | when consent was last recorded (ISO-8601) |
| `consent_version` | which text was shown (`v1` or `v2`; new consents are `v2`) |
| `consent_recorded_by` | uid of the signed-in doctor |
| `consent_withdrawn_at` | when consent was withdrawn; cleared when consent is recorded again |

Status shown to the doctor: **Given** (with date and text version), **Not recorded**, or
**Withdrawn** (with date). A withdrawal date always wins over `consent_given`, so an
inconsistent row is read as "withdrawn", the safe way round.

### What consent controls
| Action | Needs consent? |
|---|---|
| Taking a photo, on-device analysis, saving the visit | **No** - nothing leaves the phone |
| "Analyse again" (on-device) | **No** |
| Online detailed grading (photo sent to the server) | **Yes** |
| Sharing de-identified results with the study server | **Yes, and only with consent text v2 or later** (`consentAllows(ConsentPurpose.sync, ...)`); see `sync_notes.md` |

The gate is in the **service layer**, not only in the screens: `OnlineGradingService`
looks up image -> visit -> patient -> consent itself (`lib/services/online_grading_service.dart`).
It checks **three times**: when the work starts (so a withdrawal made while it was queued
is respected), again right before the photo is uploaded (building the upload copy can take
seconds), and again before the answer is saved. Any doubt blocks it: patient not found,
or a database error while reading consent (that case has its own message).

When consent is missing and the online switch is ON, nothing is uploaded and the online card
says **"Patient consent is needed for online grading"** with a **Record consent** button.
It never fails silently. A result that was already stored stays visible.

### Withdrawing
* Online grading stops for that patient **immediately**, and the date is recorded.
* **Nothing is deleted.** Visits, photos and results stay; removing them is the existing
  *Delete Patient* action.
* If the withdrawal happens while an upload is already in flight, the photo cannot be
  recalled, but the answer is discarded (not saved, not shown).
* Consent can be recorded again later; that creates a new date / text version / uid and
  clears the withdrawal date.

### Existing patients
Every patient that existed before this version has `consent_given = 0` ("not recorded").
**Online grading is therefore off for them until consent is recorded.** On-device
screening is unaffected. The database upgrade (v2 -> v3) is additive and keeps every row
(see `test/consent_migration_test.dart`).

### What leaves the phone with online grading (and what the consent text says)
Only an image: the app builds a smaller JPEG copy (long side at most 2048 px, quality 95)
and sends it with the app's API key. **No name, phone number, age or sex is sent.**
While preparing this stage a gap was found and fixed: the copy used to keep the original
photo's **EXIF block** (camera make/model, date and time, GPS position if the camera had
stored one). It is now removed (`UploadCopyBuilder.encodeCopy`, tested in
`test/upload_copy_builder_test.dart`). The server can of course still see the phone's
network address, as any web server can.

## What is NOT covered (be honest about these)
* **No proof of consent beyond the doctor's tick.** There is no signature, no witness, no
  recording of the patient's identity or of how the text was explained. The record says
  "this signed-in doctor confirmed the patient was shown version v1 and agreed, on this date".
* **Only the latest state is kept.** Re-recording replaces the earlier date/version/uid;
  a second withdrawal replaces the first. There is no consent history table.
* **No consent step for minors or for patients who cannot consent** (guardian / representative).
* **English only.** No translations, no read-aloud, no accessibility review of the wording.
* **Sharing has only been exercised against a local fake server**, never the real one (see `sync_notes.md`).
* **What the server does with a photo is outside this app.** The consent text says the photo is
  sent "to a server" and a grade comes back; it makes no promise about retention on the server,
  and this document cannot either. The ethics committee should ask the server operator.
  Withdrawal cannot recall a photo that was already sent.
* **Photographs are ordinary, unencrypted files** in the app's private storage. The patient **database** can be
  encrypted at rest (see `encryption_notes.md`; not yet verified on a phone). Android backups of the app are
  switched off.
* **The consent text promises only things the app does.** If the app changes, re-check every
  sentence of the text before shipping.
* **Not a data-protection impact assessment.** Retention periods, the right to access or erase
  data, breach handling and the lawful basis for processing are institution-level questions this
  app does not answer.

## Changing the text
1. Edit `lib/consent/consent_text.dart`.
2. **Change `kConsentVersion`** (for example `v2`). Every recorded consent stores the version it
   was given under; this is how a record shows which wording the patient saw.
3. Existing consents stay valid under the version they were recorded with; whether a new version
   requires re-consent is a decision for the ethics committee, not something the app enforces.
4. `test/consent_gate_test.dart` checks that the text still mentions each required topic
   (what is recorded, the photo staying on the phone, online grading sending it to a server, not
   a diagnosis, the right to refuse and to withdraw).

## Tests
* `consent_migration_test.dart` - v2 -> v3 with sample rows in every table (all old rows intact,
  old patients `consent_given = 0`), an empty v2 database, and a fresh install; fresh and upgraded
  `patients` tables are identical.
* `consent_gate_test.dart` - the pure rule table (every purpose x every status), the model, the text.
* `consent_service_test.dart` - record, uid refusal (null / empty / blank / Firebase not started),
  withdraw keeps all data, re-consent, an edit never changes consent.
* `online_grading_consent_test.dart` - at the service layer, against a fake server: no consent /
  withdrawn / patient gone / consent unreadable => zero requests; withdrawn while queued, while the
  copy is built, and while the upload is in flight; offline screening and "Analyse again" never blocked.
* `add_patient_consent_test.dart`, `patient_consent_ui_test.dart`, `online_card_consent_test.dart` -
  the new-patient flow (unticked by default, blocked until ticked, save without consent, missing uid),
  the Patient screen (record, withdraw with confirmation, re-consent, edit keeps consent) and the
  blocked online card on the real visit screen.

## Consent text versions
* **v1** - on-device screening, online detailed grading, withdrawal. Kept verbatim in
  `kConsentParagraphsV1` (not displayed).
* **v2** (current, used for every new consent) - v1 plus (a) *"The server does not keep your photograph."*
  (only added after reading the server code, `docs/sync_notes.md`; the deployed service was not inspected) and (b) one
  sentence saying that if the doctor turns on "share de-identified results" a copy of the result without name, phone
  number or photograph, with the age as a range and only the month of the visit, is sent to a study server.
* **v1 consents stay valid for online grading.** They do **not** cover sharing: a patient needs consent recorded under
  v2 or later (`consentAllows(ConsentPurpose.sync, status, consentVersion: ...)`). The Patient screen says so and
  offers "Record consent again" for such patients. Nothing is converted automatically.
