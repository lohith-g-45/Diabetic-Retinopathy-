# Progress

Autonomous run on branch `feature/software-complete` (cut from `feature/consent`, tip `14d3506`).
Each stage is committed separately. Status values: **done**, **skipped** (with reason), **needs user**,
**in progress**, **pending**.

| Stage | Title | Status | Notes |
|---|---|---|---|
| 2 | Privacy hardening | done | Cache sweep (start, after save, leaving capture screen); delete files proven; Delete all data (typed word); About screen; log audit test. See privacy_notes.md |
| 3 | Consent v2 and sync client | done | Consent text v2 (v1 kept, v1 consents valid for online grading only); DB v4 (sync_outbox, sync_pid); SyncService with backoff, whitelist, consent gating; Settings switch + status + Sync now; docs/sync_notes.md. Verified against a fake server only. |
| 4 | Encryption at rest (database file) | done | Feasible (built clean). Codec abstraction, Keystore key, copy-verify-rename migration, blocked screen, Settings status and delete-old-copy, wipe removes old copy. Tested with a STAND-IN; real SQLCipher untested until integration_test/encryption_device_test.dart is run on the phone. |
| 5 | Robustness | done | Global error handler + friendly screens; DB error paths with Try again; login messages; permissions stripped (Photos request removed, verified from plugin source only); large-text fixes (3 real overflows); robustness_notes.md |
| 6 | Usability | done | Search by name/phone, newest-first visits, clear eye labels, leave prompt, form validation/keyboards, terminology test. usability_notes.md |
| 7 | Release readiness | done | R8 shrink + keep rules, signing from key.properties with a loud (verified) debug-key fallback, ignore rules verified, release APK built (90.3 MB fat, ~33.5 MB arm64), release_notes.md with the keystore steps and the phone checklist. Release build never installed or run. |
| 8 | Repo hygiene, docs, CI | done | 33 sample photos untracked + ignored (history keeps them: documented), avoid_print fixed (analyze: no issues), README rewritten, user_guide, architecture, repository_hygiene, CHANGELOG, CI workflow. CI never run. |
| 9 | Package name | needs user | Not changed. docs/package_rename.md lists every file, Firebase and API-key steps, and the phone consequence. |
| 10 | Final regression and report | done | Default tests 620, golden 108, analyze clean, release APK built in a throwaway copy (90.3 MB, debug-signed, not run), secret scan clean except Firebase client key, known_limitations.md and FINAL_REPORT.md written. |
