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
