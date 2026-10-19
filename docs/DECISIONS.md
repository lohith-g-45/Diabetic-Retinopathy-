# Decisions made without asking

The autonomous run (branch `feature/software-complete`) was told never to ask questions: where a choice
had to be made, the safest default was taken and is recorded here, newest at the bottom.

| # | Stage | Question | Choice | Why |
|---|---|---|---|---|
| 1 | 2 | Does the cache sweep also remove camera temp files (<uuid><digits>.jpg)? | Yes, only that exact pattern, plus scaled_* files and UUID-named folders, top level of the cache only | They are the same image_picker leftovers (read from the plugin source); leaving patient photos behind is the unsafe default |
| 2 | 2 | Does Delete all data sign the doctor out? | No, the doctor stays signed in | The account belongs to the doctor, not to a patient; signing out needs the internet to sign in again and could lock the doctor out in the field |
| 3 | 2 | Reset id counters on Delete all data? | No, sqlite_sequence is left alone | A new patient never reuses an old id, so stale in-memory state (online grading results keyed by image id) can never match a new image |
| 4 | 2 | How strict is the typed confirmation? | Exact word DELETE, case-sensitive, surrounding spaces ignored | A deliberate act is the purpose of the second step |
| 5 | 2 | Where do the About-screen model names and figures come from? | Offline name from DrInferenceService.modelVersion, online name from a new single constant OnlineConfig.expectedModelVersion, figures copied from docs/offline_preprocessing_notes.md and labelled APTOS-only | No second hardcoded copy of a model name; no accuracy figure is claimed for the online model because none was measured |
| 6 | 2 | Should file paths be logged? | No, the log helper replaces path = '...' with a placeholder | Paths are not needed to debug and could contain identifying folder names |
| 7 | 3 | Which server record type(s) does the app use? | Only 'diagnosis', one record per image result, with a flat payload; patient, visit and image types are never used | Smallest identifying surface: no patient record, no image record, no local ids; the server stores free JSON so one combined record is enough |
| 8 | 3 | Is the sentence 'The server does not keep your photograph' in consent v2? | Yes | Confirmed by reading D:\dr_backend\main.py (commit 7e0837e): no file or database write of an upload exists. The deployed service was not inspected; documented as a caveat |
| 9 | 3 | Back-fill: share results from before sharing/consent v2 existed? | No. Only results saved (or refreshed by an online result) after sharing is on and consent v2 is recorded are queued | Least sharing is the safe default; sharing history would send data the patient had not yet been told about |
| 10 | 3 | Age bands for very old patients | 5-year bands up to 85-89, then '90+' | Very old ages are rare enough to be identifying |
| 11 | 3 | What does 'failed' mean and how is it cleared? | failed = rejected by the server (422) or 10 failed attempts or a payload the whitelist refused; only 'Sync now' retries failed rows | Avoids hammering the server and makes problems visible in Settings |
| 12 | 3 | Does a v1 consent allow sharing? | No. v1 allows online grading only; sharing needs consent text v2 or later; nothing is converted automatically | As instructed: the v1 text did not mention sharing |
| 13 | 3 | Backoff schedule | 30 s doubling to a 6 h cap, 10 attempts, no jitter | Simple and testable with a fake clock; one phone needs no jitter |
| 14 | 3 | Notice when turning sharing on | Shown every time it is turned on (not just the first time) | Safer than remembering an earlier acknowledgement |
