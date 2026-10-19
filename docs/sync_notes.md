# Sharing de-identified results with the study server - notes

Status: built and tested against a local fake of the server. **Never run against the real server** by this
work (no key was used). Sharing is **off by default**.

## What the server expects (read from `D:\dr_backend\main.py`, backend commit `7e0837e`, read-only)
* `POST /sync`, header `X-API-Key` (401 if wrong, 500 if the server has no key configured).
* Body: a JSON array. Each item: `{"record_type": ..., "record_id": ..., "payload": {...}}`.
  `record_type` must be one of `patient`, `visit`, `image`, `diagnosis`; `record_id` must be an **integer**
  (not a boolean); `payload` must be a JSON **object**. One bad item rejects the **whole batch** with 422 and
  nothing is stored.
* Table `synced_records` has `UNIQUE(record_type, record_id)`. A record that already exists is **updated**
  (`UPDATE ... payload, synced_at`), a new one is inserted. Answer: `{inserted, updated, total_received}`.
  So re-sending is safe (idempotent) as long as the same `record_id` is reused for the same record.
* No limit on the number of items per request, no per-user authentication, no delete endpoint.
* `GET /sync/status` returns counts per record type (also key-protected).
* The payload is stored as free JSON: the server does not look inside it.

### Does the server keep uploaded photographs?
**No, not in the code that was read.** `main.py` contains exactly one `open(...)`, which reads
`/proc/self/status` for memory logging. `/predict` reads the upload into memory, validates it, runs the model
and returns the probabilities; nothing is written to disk or to the database. This was confirmed by reading
the repository; **the version deployed on Render was not inspected**, and server logs of the host were not
looked at. The consent text v2 says "The server does not keep your photograph" on the strength of this code
reading; the ethics committee should have the operator confirm it for the deployed service.

## What the app sends
One record per image result: `record_type` `"diagnosis"`, a random 52-bit `record_id` (see below), and this payload:

| Field | Value | Not sent instead |
|---|---|---|
| `schema` | `1` | |
| `patient_pid` | 32 random hex characters created once per patient (not derived from name, phone or anything else) | name, phone, local patient id |
| `age_band` | `"50-54"` ... `"85-89"`, `"90+"` | exact age |
| `sex` | `M` / `F` / `O` / `U` | |
| `visit_month` | `"2026-10"` | exact date |
| `eye` | `L` / `R` | |
| `offline_result` | label, confidence, model version of the on-device result | |
| `online_result` | `null`, or grade + five probabilities + model version | |

**Never sent:** name, phone number, notes, the photograph, any file path, exact dates, the local patient / visit /
image / diagnosis ids, the doctor's uid, the consent fields. The `image`, `patient` and `visit` record types are
not used at all. A whitelist (`lib/services/sync_payload.dart`) defines the only allowed keys; it is enforced when
the payload is built **and again immediately before sending**, and `test/sync_payload_test.dart` /
`test/sync_service_test.dart` fail if any identifying key or value is added (including by editing the stored row).

Residual re-identification risk (be aware, not solved): the same `patient_pid` links all visits of one patient on
the server; age band + sex + eye + month in a small clinic may single someone out; the exact model probabilities are
sent. The pseudonym is not a secret from the phone's owner and the phone keeps the link to the patient.

### record_id
A random positive integer below 2^52, generated once when the record is first queued, stored in the outbox and
**never changed**; it is checked to be unused in the outbox before use. Re-sending (a retry, or a refresh when the
online result arrives) uses the same id, so the server updates instead of duplicating. Different phones use
different random ids, so they do not overwrite each other (local autoincrement ids would).

## When something is shared
All of these must hold:
1. The switch **"Share de-identified results with the study server"** in Settings is on (default **off**; turning
   it on shows what is and is not sent).
2. The build has the server key (`--dart-define=DR_API_KEY=...`, same as online grading).
3. The patient's consent is **given, not withdrawn, and recorded under consent text v2 or later**. A patient with a
   v1 consent can still use online grading but is **not** eligible for sharing until consent is recorded again
   (the Patient screen says so and offers "Record consent again"). Patients with no consent are not eligible.

A result is queued when the on-device result is saved and refreshed when the online result arrives. There is **no
back-fill**: results that existed before the switch was turned on, or before the patient gave a v2 consent, are not
queued (the less-sharing default; a deliberate choice, see `DECISIONS.md`).

## Outbox, retries, status
Table `sync_outbox` (schema v4, additive): record type, record id, local patient/image ids (never sent), payload,
`status` (`pending` / `synced` / `failed`), attempts, next attempt time, last error code (a fixed code like
`network`, `timeout`, `http_503`, `rejected`, `bad_payload`; never patient data), created and synced times.

* Batches of up to 20 records. Retry with exponential backoff: 30 s, 60 s, 120 s, ... capped at 6 hours; after 10
  failed attempts a record becomes `failed` and waits for the user. No jitter (a single phone does not need it).
* 401 (key refused): the run stops, nothing is used up. 422: the batch is split and sent one by one, so one bad
  record becomes `failed: rejected` and the rest go through. Network errors and timeouts keep the record pending.
* **Sync now** (Settings) gives failed records another chance and ignores waiting times. Settings shows the last
  successful sync, how many records are waiting and how many failed.
* **Consent is checked at three points:** when queueing, again right before sending (a row whose patient no longer
  qualifies is deleted, not sent), and withdrawing consent deletes that patient's unsent rows in the same database
  transaction. Rows already sent stay as history; **what the server already has cannot be recalled** (it has no
  delete endpoint).
* Deleting a patient or a visit, or "Delete all data on this phone", deletes the matching outbox rows.
* Sync never blocks screening: every entry point swallows its errors, runs in the background, and is skipped when
  sharing is off.

## Known limitations
* **The Render free-tier disk is ephemeral.** The server writes `sync_data.db` next to `main.py` on the instance's
  disk. On the free tier that disk is wiped when the service restarts or redeploys (it also sleeps when idle), so
  **synced data can be lost**. The phone marks a record `synced` when the server answers 200; it cannot know the
  data later vanished. Real persistence needs a database service and is a **separate backend task** (not done here,
  the backend was not changed).
* **The shared API key in the APK can be extracted.** Every installed copy carries the same key; anyone who gets the
  APK can read it and post to `/sync` or `/predict`. Acceptable for a supervised pilot, not for production; the real
  fix is per-user authentication checked by the server.
* No end-to-end encryption beyond HTTPS; the server operator can read what is stored.
* Untested against the real server; sync has only been exercised against a local fake that follows `main.py`.

## Persistence options (none set up)
These facts about free tiers change often: check each provider's current terms before choosing.

| Option | Pros | Cons |
|---|---|---|
| **A hosted Postgres** (for example Neon, Supabase, or Render's own Postgres) used by `main.py` instead of the local SQLite file | Survives restarts and redeploys; real backups on paid tiers; SQL for analysis | Needs backend changes (driver, connection string as a secret); free tiers may pause, expire or limit size/time |
| **A persistent disk on a paid Render instance** keeping the current SQLite file | Smallest backend change (just a mount path); same code | Monthly cost; single instance only; SQLite backups are on you |
| **Firestore (Firebase)**, which the app already uses for sign-in | No server to run for storage; free quota; ties into the Firebase project and could use per-user auth | A different data model and client/server code; the backend `/sync` would be replaced or proxy to it; rules need careful writing |
