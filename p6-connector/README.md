# Injaz ↔ Primavera P6 connector

A small Node.js program that runs on the company server (next to the self-hosted Supabase) and links Injaz with Primavera P6 directly. You don't need to upload .xer or Excel files any more.

**Status:** built and tested against simulated P6 systems only (a fake EPPM REST API, and a SQLite database with P6's table layout). It has **not** been run against a real P6 yet. Start with `check` and `--dry-run` on a copy of a project.

## Two paths (choose one with `"mode"` in config.json)

| | Path 1: `eppm` | Path 2: `db` |
|---|---|---|
| For | P6 EPPM (web, on a server) | P6 Professional (desktop) |
| Connects to | Oracle's P6 REST API `https://<p6-host>/p6ws/restapi` | The P6 database: SQL Server, Oracle, or the stand-alone SQLite file |
| Reads | project, WBS, activities, relationships, activity codes, planned cost | same tables as an .xer: PROJECT, PROJWBS, TASK, TASKPRED, TASKACTV, ACTVTYPE, ACTVCODE, TASKRSRC, RSRC, UMEASURE, PROJCOST, CALENDAR |
| Writes back | `PUT /activity` (supported by Oracle) | `UPDATE TASK` (**not supported by Oracle**: off by default, test copy only, then Schedule F9 in P6) |
| IT must give | API URL + a P6 user with access to the projects | DB host/port/name + a **read-only** DB user (and write rights only if write-back is approved) |

Both paths turn P6 data into the same tables an .xer file has. They then use the same mapping as the app's Import › Primavera P6 card (ported from `injaz.dc.html`). They also use the choices Planning saved there (`app_settings` key `p6map:<project code>`): which activity code or WBS level gives the discipline, zone, building and building type; value mapping; default discipline; "Not ours"; and weight basis (cost / units / duration). A live sync gives the same result as uploading the .xer.

## What it does

`pull` (P6 → Injaz), once per project in config.json:
- creates the project when it's new (the region is required, from config.json or set once in the app), and updates working days from the P6 calendar.
- upserts activities with stable ids (`X_<project>_<activity id>`, the same as the import): name, WBS, zone, building type, building, planned dates, qty/unit, weight, discipline, % type, and predecessors.
- leaves out milestones, LOE, WBS summary, the engineering / procurement / T&C phases, and activities marked "Not ours", the same as the app.
- **opening balance**: P6 actuals become one approved update (`source='opening'`) per activity that has no approved progress in Injaz yet. This happens only once per activity, and the DB trigger enforces it.
- does **not** delete anything. Activities that are in Injaz but not in P6 are listed in the run summary.

`push` (Injaz → P6):
- takes the latest **approved** update per activity that hasn't been sent yet (`p6_push_log`). It skips opening balances.
- sends the actual start, actual finish (at 100%), and progress by % type: Physical sends the %, Duration sends the remaining duration (the engineer's remaining days × 8 h), and Units sends dates only.
- **never lowers P6**. If P6 already shows more than Injaz, the activity is skipped and listed as a conflict, unless `push.overwriteHigher` is true.
- is written only when `push.enabled: true` **and** `P6_WRITE=yes` (plus `P6_DB_WRITE=yes` for the DB path). Otherwise it only shows what would be sent.

`sync` = pull, then push. Every run writes one row per project to `p6_sync_runs` (ok / error + summary).

Loop safety: after the first pull, P6 progress is never pulled again (Injaz is the source of progress). Approved updates are pushed only once.

## Security
- **No service-role key.** The connector signs in as a normal Injaz account with the Planning role (for example `p6.sync`, created by the admin in the Users tab). Every write goes through the existing RLS policies and workflow triggers, and appears under that account in the activity log.
- P6 credentials live only in `.env` on the server (`chmod 600`, never in git, never in chat).
- EPPM: a dedicated P6 user that can see only the projects that are synced. DB path: a read-only database login. Write rights are a separate, later IT decision.
- Runs inside the company network. Nothing goes through Vercel or the browser.

## Install (company server)
1. Run `db/36_p6_sync.sql` once in the SQL Editor (test DB first).
2. In Injaz (admin, Users tab), create the user `p6.sync` with the role Planning.
3. On the server, with Node.js 22.5 or newer:
   ```bash
   sudo mkdir -p /opt/injaz-p6 && sudo cp -r p6-connector/* /opt/injaz-p6/ && cd /opt/injaz-p6
   npm install --omit=dev        # installs mssql / oracledb only if you use the DB path
   cp .env.example .env && chmod 600 .env && nano .env
   cp config.example.json config.json && nano config.json
   node --no-warnings src/cli.js check
   node --no-warnings src/cli.js sync --dry-run --out first-run.json
   node --no-warnings src/cli.js pull
   ```
4. Hourly schedule: copy `deploy/injaz-p6.service` and `deploy/injaz-p6.timer` to `/etc/systemd/system/`, then run `systemctl enable --now injaz-p6.timer`. Docker also works (`Dockerfile`; mount `.env` and `config.json`).
5. Turn on write-back later. Test on a copy of the project first, then set `push.enabled: true` and `P6_WRITE=yes`.

## Checks before going live (on the real P6)
- EPPM: confirm the field names on your version with `check` and `--dry-run --out`. They follow Oracle's REST docs: `PhysicalPercentComplete`, `PlannedDuration` in hours, and `Filter=ProjectObjectId = n`. Confirm whether % is 0–100 or 0–1 (`EPPM_PCT_SCALE`) and which login style your version uses (session cookie via `/login`).
- EPPM doesn't read calendars. Set `EPPM_WORK_DAYS`, or set working days in the app.
- DB path: confirm the schema (`dbo` / `admuser`) and that deleted rows carry `delete_session_id` (set `P6_DB_SOFT_DELETE=no` if not). Stand-alone SQLite should be read only while P6 is closed.

## Tests
`npm test` runs 7 tests against a fake EPPM API, a P6-layout SQLite database, and an in-memory Injaz. They cover the mapping, opening balance, dry run, required region, the role check, push rules (only new, never lower, never twice), duration-type remaining days, and the DB write-back.

## Try it first on a stand-alone P6 (read only, on your own PC)
`peek` reads P6 only. It doesn't sign in to Injaz and writes nothing to P6.
1. Close P6. Copy its database file (P6 18+ stand-alone = a SQLite `.db` file; the login screen › Database › "…" shows its path) to a test folder.
2. Install Node.js 22.5 or newer (the LTS from nodejs.org), then download this branch as a ZIP and unzip it.
3. In `p6-connector`, run:
   ```
   node --no-warnings src/cli.js peek --file "C:\P6-test\copy.db"
   node --no-warnings src/cli.js peek --file "C:\P6-test\copy.db" --project <code>
   ```
4. Open `peek-<code>.csv` in Excel. It shows each activity with its guessed discipline, building, dates, weight, P6 %, and the activities left out or with errors. Compare it with P6.

Older stand-alone installs (P6 ≤ 17) use Oracle XE or SQL Server Express instead of SQLite. For those, use `P6_DB_KIND` and the related settings in `.env` instead of `--file`.
