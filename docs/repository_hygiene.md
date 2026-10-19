# Repository hygiene

## Keep the repository private
The GitHub repository `lohith-g-45/Diabetic-Retinopathy-` is **private and must stay private** until the items below are dealt with.

## 1. Sample photographs (removed from the files, still in history)
Four folders of retina photographs taken from the internet (WhatsApp-forwarded files) were tracked:

| Folder | Files |
|---|---|
| `dr images` | 7 |
| `non dr images` | 6 |
| `test images` | 11 |
| `ppt images` | 9 |

**What was done:** the 33 files were removed from git's index (`git rm --cached`) and the folders were added to `.gitignore`. The files are
**still on the author's disk** (nothing was deleted) but git no longer tracks or offers them. No code or test used them.

**What was NOT done:** history was **not rewritten**. Every older commit that contained them still does, so anyone who can read the repository
can still extract them. The photographs' licence/consent status is unknown; treat them as not redistributable.

If the repository ever has to be shared, the usual route is to create a **fresh repository from the current files** (or rewrite history with
`git filter-repo` after a backup) - both are the owner's decision and neither was attempted.

## 2. `DR_Screening_Phase2_Review.pptx` (reported, not removed)
* Size: 820,252 bytes (0.78 MB); 11 slides; 12 embedded images (PNG/JPEG, largest 0.36 MB), so it contains pictures as well as text.
* Content: the Phase-2 project review deck - contents page, problem statement and objectives, a description of the app's image pipeline,
  related work (a cited IEEE Access 2025 paper), and hardware/documentation plans (+20D lens and LED attachment).
* Its file properties (author and last-modified-by) are filled in and include an e-mail address. Remove the properties
  (File -> Info -> Inspect Document in PowerPoint) before the file leaves your hands.
* It is still tracked. Decide whether it belongs in the repository at all; the same history caveat applies to it.

## 3. Other things in history you should know about
* Two early commits (`c9c9a52`, `6d7d554`) carry a college e-mail address in the author field. All later commits use the GitHub
  no-reply address.
* `android/app/google-services.json` and `lib/firebase_options.dart` are tracked. They hold the Firebase *client* configuration (project
  id, app id, a client API key). That is normal for Firebase, but the Google Cloud API key should be restricted to the app's package name
  and signing SHA-1 - see [package_rename.md](package_rename.md).
* `android/build/reports/problems/problems-report.html` is a Gradle report that was committed once and changes with every build; it was left
  untouched. Consider removing it from tracking.
* The only file over 1 MB is `assets/models/dr_model.tflite` (2.6 MB), which the app needs.

## 4. Rules now in force
`.gitignore` blocks keystores and `key.properties`, build output and the four photo folders. The server key is only ever passed with
`--dart-define`. Tests never use patient data; reference tensors for the golden tests stay outside the repository.
