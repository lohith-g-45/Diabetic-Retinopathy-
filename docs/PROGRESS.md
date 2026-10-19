# Progress

Autonomous run on branch `feature/software-complete` (cut from `feature/consent`, tip `14d3506`).
Each stage is committed separately. Status values: **done**, **skipped** (with reason), **needs user**,
**in progress**, **pending**.

| Stage | Title | Status | Notes |
|---|---|---|---|
| 2 | Privacy hardening | done | Cache sweep (start, after save, leaving capture screen); delete files proven; Delete all data (typed word); About screen; log audit test. See privacy_notes.md |
| 3 | Consent v2 and sync client | done | Consent text v2 (v1 kept, v1 consents valid for online grading only); DB v4 (sync_outbox, sync_pid); SyncService with backoff, whitelist, consent gating; Settings switch + status + Sync now; docs/sync_notes.md. Verified against a fake server only. |
| 4 | Encryption at rest (database file) | pending | |
| 5 | Robustness | pending | |
| 6 | Usability | pending | |
| 7 | Release readiness | pending | |
| 8 | Repo hygiene, docs, CI | pending | |
| 9 | Package name | pending | needs user |
| 10 | Final regression and report | pending | |
