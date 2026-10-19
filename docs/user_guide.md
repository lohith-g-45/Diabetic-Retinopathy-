# DR Screen - user guide for doctors

> **DR Screen is a college project. It is not a medical device and has not been clinically validated.** Its result is a
> screening *estimate*. It can miss disease and it can flag healthy eyes. It never replaces your own examination, and it must
> not decide who is treated or referred. Until your ethics committee has approved the study, use test images only.

## 1. Signing in
Open the app and sign in with your e-mail and password (a new account is created once with *New doctor? Sign Up*).
Signing in needs the internet only the first time; afterwards the app opens without a network. If a sign-in fails you see a short
message in plain words - nothing is lost.

## 2. The patient list
The first screen lists your patients. Type in the search box to find someone by name. Tap **+** to add a patient. Everything
you see is stored on this phone only.

## 3. Adding a patient
Fill in **name** (2-100 characters), **age** (1-120), **gender** and **phone** (7-15 digits). The form tells you what to fix.

**Consent.** The form shows the consent text. Tick the box only after you have read the text to the patient (or they have read it)
and they agreed. The box is never ticked for you. You can save a patient **without** consent: on-device screening does not need it;
only the online features do (section 7). You can record or withdraw consent later from the patient's page.

## 4. A visit: taking or choosing a photograph
Open a patient, then **New Visit**.
1. Choose the **eye** (right or left).
2. **Capture Photo** (camera) or **Upload from Gallery**. Use a sharp, well-lit photograph of the retina (fundus).
3. Add notes if you wish.
4. **Save**. The app analyses the photograph on the phone - about a few seconds - and shows the result.

If you press Back before saving, the app asks whether to discard the photo and notes.
If the photograph cannot be analysed (for example it is not a readable image), you are told and nothing half-saved is left.

## 5. Reading the result
* **No DR** or **Referable DR**, with a percentage. The percentage is how sure the model is *of the word shown*, not the
  chance that the patient has the disease. **Referable DR** means "worth a specialist's look", not a diagnosis.
* **Visit History** on the patient's page lists every visit, newest first; open one to see the photograph and result again.
* **Analyse again** repeats the analysis for a stored photograph.

### The yellow warning banner
A banner appears when the result should be looked at again: the on-device and online results disagree, the online result is
not confident, or the on-device confidence is low. The cut-offs for this banner are **rough rules chosen by the developers and
not validated**. A banner means "look again carefully", never "this is the diagnosis". **No banner does not mean the result
is right.**

## 6. Deleting
* **Delete Visit** and **Delete Patient** ask for confirmation and remove the records and the photographs from the phone.
* **Settings -> Delete all data on this phone** removes every patient, visit, photograph, result and setting; you must type
  `DELETE`. It cannot be undone and does not sign you out of your account.
* Data already sent to a server is not recalled by deleting it on the phone (section 8).

## 7. Online detailed grading (optional)
Off by default. **Settings -> Online detailed grading.** When on, after a visit is saved the app sends a reduced copy of the photograph
to the project server, which returns five probabilities (No DR, Mild, Moderate, Severe, Proliferative). Rules:
* Only for a patient whose **consent is recorded**. For others the card says consent is needed and offers a button to record it.
* Needs internet. The free server may need up to about a minute to wake up the first time. If it fails you can try again; the
  on-device result is already saved.
* The five-grade model is weaker on **Severe** and **Proliferative** disease than on the other grades.

## 8. Sharing de-identified results (optional)
Off by default. **Settings -> Share de-identified results with the study server.** It sends a small anonymous record per result
(random patient code, age band, sex, month of visit, eye, the two results) - **no name, phone, photograph or notes**. It needs consent
of the **current** wording. Records wait in a queue, retry by themselves when the network returns, and **Sync now** pushes them.
Withdrawing consent removes anything not yet sent. Anything already received by the server cannot be recalled from the phone.

## 9. Consent, record or withdraw
On the patient's page: **Record consent** / **Withdraw consent** (with a confirmation). Withdrawing keeps the patient's data on the phone
but stops online grading and sharing for that patient until consent is **recorded again**. Consent is recorded under your account.
A consent recorded under an older wording covers online grading but not sharing; the patient's page says so and offers **Record consent again**.

## 10. Settings and About
* **About and disclaimer** - what the app is and is not, the models, what has been measured.
* **Database encryption** status: ON means the records are encrypted with a key in the phone's secure hardware store. If it says OFF,
  the reason is shown; the app still works but the records are not encrypted. **Photographs are never encrypted** - keep the phone locked.
* After encryption is first switched on, an old unencrypted copy is kept as a safety net. When you are sure everything is intact, use
  **Delete old unencrypted copy** to remove it.

## 11. If something goes wrong
* **"The database is locked / could not be opened"** screen: do **not** uninstall the app or clear its data - that destroys the records.
  Close the app, restart the phone and try again; if it persists, contact the developer.
* The app never shows technical error text; you see a plain sentence and a **Try again** button where retrying makes sense.
* A lost or replaced phone loses its records: there is **no cloud backup** of patient records by design.

## 12. Good practice
Keep a screen lock on the phone. Do not photograph patients' faces. Keep the app updated. Tell the developer about any result that looked
clearly wrong - that is how the model is improved.
