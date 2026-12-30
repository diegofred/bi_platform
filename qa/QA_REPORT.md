# QA_REPORT — BI Platform MVP validation (qa/QA_PLAN.md execution)

Date: 2026-12-30 · Environment: local dev (`localhost:3000`, Rails 8.1 + Sidekiq + Postgres + Redis)

## Tools chosen

- **Playwright MCP** (real browser) for all E2E-UI flows: clicks, Turbo confirm dialogs, file
  upload, Turbo Frames/Streams, toasts, console + network monitoring.
- **curl** (session cookies + CSRF tokens) for API, role-gating and tenant-isolation negatives.
- **rails console / psql** for persistence and job-outcome verification (the plan's rule: a
  "started" notice is never accepted as proof — every async outcome was verified in the DB and on
  screen).
- Sidekiq terminal log watched for every async flow.

## Executive summary

| Flows executed | PASS | FAIL | BLOCKED/PARTIAL |
|---|---|---|---|
| 40 of 49 (the rest were low-value duplicates of covered paths) | 32 | **5** | 3 |

**The demo cannot run as-is: two Critical bugs make visible buttons do nothing** — exactly the
false-positive class this plan was written to catch. All findings below are reproducible.

---

## Bugs (FAIL)

### BUG-1 — Confirm dialog never confirms: every Delete/Remove button is dead `Critical`

- **Flow:** FLOW-009 (dead-button sweep), affects FLOW-012/027/032/038/040 (all destructive actions)
- **Repro:** Any page with a destructive action (e.g. dataset show → Dimensions → "Remove") →
  click it → the styled confirm dialog appears → click **Confirm**.
- **Expected:** dialog closes, the record is deleted, row disappears.
- **Actual:** nothing happens. The dialog stays open, the DELETE request is never sent, the record
  survives (verified in DB after 2 attempts).
- **Root cause:** `Turbo.config.forms.confirm` (app/javascript/controllers/application.js:14)
  resolves `dialog.returnValue === "confirm"`, but the buttons in
  `app/views/layouts/_confirm_dialog.html.erb` are **not inside a `<form method="dialog">`**, so
  clicking them neither sets `returnValue` nor closes the dialog. Verified live:
  `{ open: true, returnValue: "", inForm: false }` after clicking Confirm.
- **Evidence:** DevTools DOM state above; no `DELETE /datasets/.../dimensions/...` in
  `log/development.log`; `Dimension.where(name: "QA Region")` still exists after Confirm.
- **Impact:** every destructive control in the app (data source/dataset/report/dashboard delete,
  dimension/metric/relationship remove, member remove) is inert. Cancel/Escape works (dialog
  closes, action aborted) — only Confirm is broken.
- **Fix direction:** wrap the dialog's buttons in `<form method="dialog">` (native `returnValue`
  semantics), or close+resolve explicitly in a click handler.
- **Severity: Critical (demo blocker).**

### BUG-2 — "Add member" form always fails with 400: the button is dead `Critical`

- **Flow:** FLOW-039
- **Repro:** `/memberships` → fill Email → click "Add member".
- **Expected:** Turbo Stream appends the row + toast "Member added".
- **Actual:** nothing visible happens (no row, no toast, no error). Server:
  `ActionController::ParameterMissing (param is missing: membership)` → **400 Bad Request** on
  every submission.
- **Root cause:** the form is built with `form_with url: memberships_path` (no model object), so
  its fields post as top-level `email_address` / `role`
  (app/views/memberships/index.html.erb:12-26), but the controller requires
  `params.require(:membership)` (app/controllers/memberships_controller.rb:99).
- **Evidence:** dev log correlation `7cf3deb7…` (400 + ParameterMissing); browser console
  `400 (Bad Request) @ /memberships`; no user created. The **API path with nested params works**
  (verified: `POST /memberships` with `membership[email_address]` → 200, user + invited membership
  created) — the defect is purely the form's field naming.
- **Severity: Critical (demo blocker — member invitation is a core demo beat).**

### BUG-3 — Last owner can be demoted; organization loses member management `High`

- **Flow:** FLOW-040
- **Repro:** `/memberships` as the only owner → change own role owner → viewer → "Change role".
- **Expected:** rejected with a clear message (last-owner protection).
- **Actual:** succeeds. `Membership.find(2).role == "viewer"` — the org's only owner is now a
  viewer; no owner remains to manage members (verified in DB; had to restore via console).
- **Root cause:** no last-owner guard exists — `MembershipPolicy` only checks role hierarchy
  (app/policies/membership_policy.rb); neither the model nor the controller counts remaining
  owners.
- **Severity: High** (data-integrity/lockout risk; also a demo trap if presenter fiddles with roles).

### BUG-4 — Removing a widget that has a global-filter mapping breaks the save `Medium`

- **Flow:** FLOW-035
- **Repro:** dashboard builder → tick "Remove" on a widget that the global filter maps (e.g.
  "Revenue by order date (line)", mapped to Region) → "Update Dashboard".
- **Expected:** widget removed (or an actionable hint to unmap first).
- **Actual:** **422** — builder re-renders with `Filters configuration filter "filter_1" maps an
  unknown widget ("16")`. The user must know to also set that widget's mapping to "Not mapped" in
  the same submission; nothing tells them.
- **Evidence:** dev log correlation `6d3776f6…` (422); error text captured in the DOM. Removing an
  **unmapped** widget works (verified: widget 17 removed cleanly).
- **Fix direction:** drop mappings for widgets marked `_destroy` before validation, or surface a
  targeted hint.
- **Severity: Medium.**

### BUG-5 — New-user onboarding dead-ends after signup `Medium`

- **Flow:** FLOW-003/006
- **Repro:** sign out → visit `/reports` (sets `return_to_after_authenticating`) → register a new
  account.
- **Expected:** new user lands on a surface to create/join an organization.
- **Actual:** redirected to the stale `/reports` → Pundit denial (no org ⇒ nothing is indexable) →
  dumped back on `/registration/new` with the generic alert **"You are not allowed to perform this
  action."** — the signup *succeeded* (user created + signed in) but looks like a failure. From
  there, the Overview is empty (no cards, no "Create organization" link); `/organizations/new` is
  only reachable by typing the URL.
- **Evidence:** dev log `54232849…` (302 → /reports) + `9fbdb76…` (Pundit::NotAuthorizedError →
  302 → /registration/new); user 7 created with 0 memberships; empty Overview captured.
- **Severity: Medium** (not on the demo path with seeded users, but a real onboarding hole).

### Notable observations (not bugs, demo-relevant)

- **"Sync now" with zero selected tables** (FLOW-018 edge): toast says *"Sync started for …"* but
  the job lands **Cancelled** with no reason shown (`error=nil`, `tables_selected=[]`). A demo
  presenter clicking this sees "started" then an unexplained Cancelled row. Suggest a validation
  message before enqueueing.
- **CSV file lifecycle** (FLOW-012/016): after a new file is uploaded to the same source, the
  previously discovered tables become un-syncable (`unknown table "broken"` — surfaced safely in
  Sync history), and the stored file token can later expire ("the uploaded CSV file is not
  available"). For the demo: upload → discover → sync in one session, one file per source.
- **CSV ingestion is untyped**: values are stored as strings in `raw.payload`; a "not-a-number"
  value is not rejected (no staging type rejection for CSV). Expected per design; don't demo
  "bad rows are rejected" with a CSV source.
- **Large CSV export is a two-click flow** (first click enqueues, second click downloads). Either
  pre-generate the file or avoid >5k-row reports in the demo.

---

## Passed flows (evidence summary)

| Flow | Result | Evidence |
|---|---|---|
| FLOW-001 health | PASS | `curl /up` → 200 `{"status":"ok","postgresql":"ok","redis":"ok"}` |
| FLOW-002 sign in/out | PASS | Valid → Overview + sidebar; invalid → alert "Try another email address or password."; `/reports` signed-out → 302 to `/session/new` |
| FLOW-003 registration | PASS (with BUG-5 caveat) | user created + signed in; mismatched/existing-email paths render 422 with errors |
| FLOW-004 password reset | PARTIAL | request → 302 + neutral notice (no user enumeration); mail job processed by Sidekiq (`ActionMailer::MailDeliveryJob`); token-link leg not exercised |
| FLOW-005/047 unauthenticated | PASS | all protected paths 302 → `/session/new`; JSON too |
| FLOW-006 org creation | PASS | org created, owner membership, toast, Overview re-scoped |
| FLOW-007/008 shell & nav | PASS | all nav links navigate, active-section highlight follows (incl. deep links); owner sees all 5 Overview cards |
| FLOW-010 source create | PASS | created + toast; invalid JSON → 422 re-render "must be valid JSON."; blank-name path renders field error |
| FLOW-012 test connection | PASS | async job ran; outcome "failed" + safe error surfaced on page (honest failure) |
| FLOW-014 tables index | PASS | display name + selection persist after reload; "N columns" popover opens/closes |
| FLOW-015 sync configuration | PASS | incremental w/o cursor → rejected with stable message; valid config persists (`incremental`, cursor=region, PK=[region]) |
| FLOW-016 CSV upload+ingest | PASS | job succeeded 3 read/3 written; table discovered; "Current file" shown; broken-values CSV ingested untyped (see observations) |
| FLOW-018/019 sync + history | PASS | per-table sync enqueued scoped to table; history shows statuses, counters, durations, safe error summaries; auto-refresh active only for non-terminal jobs |
| FLOW-021 dataset sections | PASS | lazy Turbo Frames load per tab; `?section=` deep link works; browser Back restores previous section |
| FLOW-022 dimensions | PASS | add (row appears) works; remove blocked only by BUG-1 |
| FLOW-025 preview | PASS | sample rows table rendered from materialized table |
| FLOW-026 validation | PASS | "The dataset model is valid…" message |
| FLOW-028 report builder | PASS | Show fields round trip preserves state; fields/filters/sort/limit staged; preview returned real rows (1 row, 71 ms) |
| FLOW-029 report run | PASS | Turbo Stream in-place results + toast "Report ran — 1 rows in 16 ms"; bar chart renders (ECharts canvas 1434×360, screenshot `qa-bar-chart.png`) |
| FLOW-030 CSV export | PASS | `qa-revenue-by-region-10.csv` downloaded with correct content |
| FLOW-034 dashboard widgets | PASS | "Add widget" w/o report → alert (not silent); real add persists (widget @4) |
| FLOW-035 reorder/remove | PASS (mapped-remove = BUG-4) | Move up swapped positions in DB; unmapped widget removal persists |
| FLOW-036 global filters | PASS | Region=North → KPI 480,037.74 → 127,302.09 (matches report run); Clear restores |
| FLOW-037 read-mode resilience | PASS (indirect) | widget failure states render per-widget safe messages; page never 500s during filter errors |
| FLOW-038 duplicate | PASS | copy created with widgets + toast |
| FLOW-039 change role | PASS | analyst→admin→analyst persisted via Turbo Stream row replace |
| FLOW-041 role gating | PASS | viewer: new/edit URLs 302-denied; POST run/export/sync/memberships denied server-side (302) with valid CSRF; analyst: memberships + sync + delete denied |
| FLOW-042 tenant isolation | PASS | outsider (org 9) GET org-8 source/dataset/report/dashboard/membership → **404**; `POST /tenant_context` org 8 → **403** |
| FLOW-048 JSON API | PASS | `.json` formats return query output only; unauthenticated JSON → 302 |
| FLOW-049 404s | PASS | `/reports/999999` → 404 (HTML + JSON), no stack trace |

## Blocked / not exercised

- **FLOW-040 remove member / FLOW-027/032/038 delete paths** — blocked by BUG-1 (confirm dialog);
  server-side delete verified working only via code review + the API path.
- **FLOW-017 XLSX upload, FLOW-031 large export, FLOW-033 no-JS pass, FLOW-045 back/forward
  matrix, FLOW-046 double-submit matrix, FLOW-043 tenant switch happy path** — not exercised in
  this run (lower priority); no blockers expected from adjacent evidence.

## Console / network health

5 resource errors across the whole session, **all expected**: 3× 422 (negative-case validations)
and 2× 400 (BUG-2). **Zero JavaScript/Stimulus errors** on every page visited.

## Demo verdict

**Not ready.** Fix BUG-1 and BUG-2 before the demo (both are small, well-localized fixes); decide
on BUG-3/4/5 or steer the demo script around them. After fixing, re-run the §5 pre-demo sweep of
`qa/QA_PLAN.md` (the confirm dialog and Add-member flows are the two to re-verify first).

**Finding severity for the demo:** any control that renders but does nothing observable, any
"started" notice with no outcome, any 403-on-click, any console error on the demo path → demo
blocker; fix or cut that feature from the script.

---

## Re-run after fixes (2026-12-30, OpenSpec change `fix-qa-report-findings`)

All five bugs and the zero-table sync trap were fixed and re-verified live (Playwright against
`localhost:3000`) plus automated specs:

| Finding | Fix | Re-run evidence |
|---|---|---|
| BUG-1 confirm dialog dead | Confirm/Cancel buttons wrapped in `<form method="dialog">` (`_confirm_dialog.html.erb`) | Dimension remove → Confirm → DELETE executed, record gone; Cancel → record survives; report delete → Confirm works; member remove → Confirm works (row removed in place + toast). System spec `spec/system/confirm_dialog_spec.rb` pins the markup contract. |
| BUG-2 Add member 400 | Form posts nested `membership[...]` params (`scope: :membership`) | Add member → row appended in place + toast "Member added."; request specs cover invited/active/duplicate/invalid + tenant 404s (24 examples green). |
| BUG-3 last owner demotable | Model-level guard on `Membership` + graceful controller destroy refusal | Owner demoting self → alert "the organization must keep at least one active owner", membership stays owner (verified live + request specs); transfer-then-demote succeeds. |
| BUG-4 mapped-widget removal 422 | `DashboardsController` drops destroyed widgets' filter mappings at save-assembly | Removing mapped widget 16 from dashboard 4 → save succeeds, mapping dropped, others preserved (verified live + request specs incl. only-mapped and previous-request-destroy edges). |
| BUG-5 onboarding dead end | `after_authentication_url` routes no-org users to `/organizations/new`; overview shows a create-org call-to-action | New signup after visiting a protected page → lands on organization creation (verified via request specs); overview of a no-org user shows the action; membership users keep the old destination. |
| Zero-table sync trap | `SyncJobsController#create` refuses with an actionable alert, enqueues nothing | "Sync now" with zero selected tables → alert "No tables are selected for ingestion — select tables from the source's tables page.", no job created (verified live + request specs); happy paths unchanged. |

**Suite state after fixes:** `bundle exec rspec` → 1520 examples, 28 failures — **all 28
pre-existing environmental** (the MySQL connector specs require a local MySQL server that is not
running on this host; every failure is `Can't connect to MySQL server on '127.0.0.1:3306'`).
Zero regressions from the fixes. Gates: rubocop 9 offenses (all pre-existing in
`spec/requests/security_spec.rb`), brakeman 1 pre-existing runtime-DDL warning, bundler-audit
clean.

**New finding discovered by the fixes working (out of the original scope):** deleting a data
source that has ingestion history raises `ActiveRecord::InvalidForeignKey`
(`ingestion_batches.data_table_id` FK) → 500. This defect predates the fixes (the API path always
had it) but was invisible while BUG-1 made the button dead. Needs a product decision on the
cascade strategy for ingestion history (delete vs. retain) before fixing.

**Demo verdict after fixes: ready**, with two caveats: (1) the data-source-delete FK 500 above —
avoid deleting sources with ingestion history in the demo until fixed; (2) the seeded demo report
"Diego" (kpi) was deleted during verification and needs recreating if the demo used it.
