# CLAUDE.md — Injaz | إنجاز

Construction progress tracking SaaS owned by Blueprint (Ahmed). Site engineers update progress on activities imported from Primavera P6; planning and management get weighted progress, reports and dashboards. Each customer company is isolated (multi-company + subscriptions).

**History:** every dated feature note and decision up to 2026-12-12 is in `docs/HISTORY.md`. Grep it for a function or state name before changing that area. Add new dated notes there, not here; change this file only when a rule or the setup changes.

## Branches and environments
| What | Branch | Database (Supabase) | Site (Vercel) |
|---|---|---|---|
| **Injaz (production)** | `v2` | `kgqashsqpmacwxyolfjs` ("Injaz") | https://injaz.blueprintegypt.com (project `dmc-progress-c4k7`; old link injaz-v2.vercel.app still works) |
| Old DMC tracker | `main` (GitHub default branch) | `ainajecdyktkdhfzgsgd` | project `dmc-progress` |

- **`main` and its database are frozen.** Never change them, never merge v2 into main.
- Work on a `claude/…` branch, open a PR into `v2`, merge **only when Ahmed writes "ادمج"**. Vercel deploys v2 on merge.
- After a merge, restart the work branch from `origin/v2` (force-push is fine, it holds only merged history).
- PR #3 (P6 connector, `p6-connector/`) stays open and untouched until IT answers.

## Who you work with
- Ahmed: site/planning engineer, **not a programmer**. You decide and write all code.
- Reply in **Egyptian Arabic**, short and direct.
- **Never ask for passwords or secret keys.** If he pastes one (database password, `sb_secret_...`, `service_role`, VAPID private key), tell him to revoke/reset it immediately and do not use it. He adds Supabase secrets himself.
- Show him the plan (or a mock-up) before a big change; build only what he approves.

## Chat formatting (Arabic + English)
Mixed Arabic/English on one line flips and becomes unreadable.
1. One step = one line = one action. Numbered list.
2. Every line starts with Arabic, never with an English word.
3. English terms go at the END of the line after a colon, in backticks: اضغط على: `Save`
4. Never chain English words with arrows. Split into separate steps.
5. Values to type/copy (usernames, URLs, SQL, commands) go in their own code block.
6. Max one English term per line. Headings and bold labels in Arabic only.

## Files
- `injaz.dc.html` — the whole app (~1 MB, one file). Runtime `support.js` is generated: **never edit it**.
- `config.js` — Supabase URL + publishable key only (safe to publish). Never a secret key.
- `sw.js` — service worker (offline shell + push). **Bump `CACHE` (`dmc-shell-vNN`) on every app change.**
- `vercel.json` — clean URLs (`/login`, `/dashboard`, …, `/pricing`), CSP and security headers. Keep page paths one level deep (relative links like `vendor/…` rely on it).
- `pricing.html` — public pricing + trial request page (plain HTML).
- `vendor/` — supabase-js 2.45.4, html2pdf, qrcode-generator, xlsx-js-style (no CDNs except React from unpkg via support.js).
- `db/NN_*.sql` — database changes in order (00 = full schema of a new project, then 03 … 47). `db/tests/` = PGlite test harness.
- `supabase/functions/` — Edge Functions `push` (phone notifications), `mailer` (SMTP e-mails), `assistant` (Fateen AI, off in all plans for now).
- `.vercelignore` keeps repo-only files (this file, `docs/`, `db/`, `supabase/`, `.claude/`) off the website.

## `injaz.dc.html` format rules
- Design Component: template inside `<x-dc>…</x-dc>`, logic in `<script type="text/x-dc" data-dc-script>` as `class Component extends DCLogic { renderVals(){…} }`.
- Template holes are dotted lookups only: `{{ user.name }}`. No expressions; compute in `renderVals()`.
- `<sc-for list="{{ items }}" as="item">`, `<sc-if value="{{ flag }}">`. Always keep the `hint-*` attributes.
- **Inline styles only**, no CSS classes. Plain JS, no imports/TypeScript.
- Every text in both `I18N.en` and `I18N.ar` (Arabic = RTL, Egyptian wording). Numbers use Western digits.
- Icons: line icons from `ICO` via `ico(name, color)` → `<img data-ico>`; heading icons through the `hd` map. Avoid emoji as icons.
- Look: petrol teal `#0f3d3e` / `#145457`, coral accent `#ff7a59`; white text on coral uses `#c4472a`. Touch targets ≥ 44px.
- Syntax check after editing: extract the largest `<script>` block to a file and run `node --check` on it.

## Business rules (enforced in DB triggers + RLS; mirror them in the UI)
- Roles: `site` (by discipline `CIV` `ARC` `LND` `MEC` `ELE`), `cm`, `planner`, `pm`, `qc`, `admin`. Platform owner = admin of company `injaz` with 2FA (only that account opens the Platform tab).
- Workflow: `draft → submitted` (site) `→ endorsed` (CM, may adjust with a note) `→ approved` (Planning, button "تحقق"). CM returns to the engineer; Planning returns to the CM. **Only approved updates count. Approved rows are immutable.**
- Progress weighted by activity `weight`; portfolio by `contract_value`. Planned % frozen at the last weekly cut-off.
- Location: Region → Project → Zone → Building type → Building.
- Companies: every row has `company_id`; RESTRICTIVE policies keep each company to its own data; expired/suspended = read-only. Plan limits (users / projects / activities) and features (weekly report, P6, QC, assistant) are enforced in the DB.
- Accounts are created only by an admin (self sign-up blocked). Login = username: `name` → `name@dmc.local` (DME), `name@acme` → `name@acme.local`. New accounts get temporary passwords (10+ chars, upper, lower, digit, symbol).
- Demo data is always marked (`source='demo'`) and labelled.
- No live P6 link: import is by file (CSV / Excel / XER). Never claim a direct integration.

## How to make changes
- **Database:** add a new file `db/NN_<name>.sql` (never edit one already run). Use `create or replace` / `if not exists`. Test it with the PGlite harness (`db/tests/run.mjs`, prelude + schema + files in order + `testNN.sql`). The Supabase MCP's confirmation for `apply_migration` / deletes never reaches Ahmed, so give him the SQL to run in the SQL Editor (also copy it to `/mnt/project-files/sql/`), then verify with read-only queries.
- **Edge Functions:** deploy with the Supabase MCP to the Injaz project only. `push` and `mailer` run with verify_jwt off and check their own secret header.
- **App:** test in a browser with Playwright against a fake Supabase (the cloud container can't reach Supabase). Bump `sw.js`.
- **After every change:** commit with a clear message, open/update the PR into `v2`, add a dated note to `docs/HISTORY.md`, and tell Ahmed in Arabic what changed and what to test.
- Don't upload real project data without company approval. Never commit real XER files, real activity IDs or client identifiers.

## Open items to remind Ahmed about
- Bank transfer details for the payment box (`PAY_INFO`) are still missing.
- Move Supabase to the paid Pro plan when the first official paying customer signs up.
- DME shared-password test accounts stay until DME decides.
- When P6 work resumes: zones are not defined in his P6 schedule (choose one zone or set per building).
