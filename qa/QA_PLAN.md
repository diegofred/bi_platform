# QA_PLAN — BI Platform MVP (demo-readiness validation)

Goal: validate **every section of the MVP end to end, from a human user's perspective**, so the
demo can be run without false positives — no dead buttons, no "it said started but nothing
happened", no silent failures. Every flow below defines an **observable effect** that must be
verified on screen (and, where marked, in the database), not just an HTTP 200.

---

## 1. System Summary & Stack

- **Stack:** Ruby 3.4 / Rails 8.1, PostgreSQL (metadata + raw/staging/analytics schemas), Redis +
  Sidekiq (async jobs), Hotwire (Turbo + Turbo Frames + Turbo Streams) + Stimulus, Tailwind,
  Apache ECharts (vendored), Pundit policies (roles: `owner > admin > analyst > viewer`).
- **Multi-tenancy:** tenant resolved from a signed `organization_id` cookie re-checked against
  active memberships on every request; tenant-scoped lookups return 404 for other orgs' records.
- **Auth:** cookie sessions (`resource :session`), registration, password reset by token,
  rate-limited login/registration/reset.
- **Async surfaces (demo traps):** test connection, schema discovery, CSV/XLSX upload+ingest,
  sync jobs, dataset materialization, large CSV export — all redirect immediately with a
  "started" notice; the real outcome lands later on the record/page.

### Run the app locally

```sh
pg_isready && redis-cli ping          # both must be ready
bundle install
bin/rails db:create db:prepare
bin/rails db:seed                     # dev owner account (dev/test only)
bin/rails tailwindcss:build
bin/rails server                      # terminal 1 → http://localhost:3000
bundle exec sidekiq                   # terminal 2 — REQUIRED for every async flow
curl localhost:3000/up                # {"status":"ok","postgresql":"ok","redis":"ok"}
```

Dev login: `owner@bi.local` / `dev-password-1` (org `Dev Organization`, role `owner`).

---

## 2. Recommended Strategy

| Layer | Tool | Why |
|---|---|---|
| E2E-UI (primary) | **Playwright MCP** (agent-browser) against `localhost:3000` | Real clicks, Turbo confirm dialogs, toasts, Turbo Frames, file upload, drag & drop, reload/back-button; screenshots as demo evidence. |
| API / negative | `curl` (with/without session cookie) | JSON formats of every resource, unauthenticated 302s, cross-tenant 404s, validation errors. |
| Persistence / audit | `bin/rails console` + `psql` | Verify records, counters, `audit_events`, analytics tables after UI actions. |
| Regression safety net | `bundle exec rspec` | Existing suite; run before and after the manual sweep to know the baseline is green. |
| Background jobs | Watch the Sidekiq terminal log | Confirm jobs actually process (a "started" notice with no Sidekiq activity = false positive). |

**Execution order:** run the flows in demo order (auth → source → ingestion → dataset → report →
dashboard → members/roles), because each flow builds the data the next one needs.

**Rule for every flow:** a green notice is never accepted as proof. Each flow lists the
*observable effect* that must actually appear (status badge change, row count, chart, toast, DB
row). Anything that only flashes a message and changes nothing is a finding.

---

## 3. Preconditions & Test Data

- Services up: PostgreSQL, Redis, web (`:3000`), Sidekiq (watch its log during async flows).
- `bin/rails db:seed` → owner account (above). Fresh DB (`bin/rails db:drop; bin/rails db:create db:prepare; bin/rails db:seed`) for the full first-run sweep.
- **Second org + users for isolation/role tests** (rails console):
  - Org B `Other Org`; users: `admin@bi.local` (admin in Dev Org), `analyst@bi.local` (analyst),
    `viewer@bi.local` (viewer), `outsider@bi.local` (member of Other Org only).
- **Demo data:**
  - PostgreSQL source: a local database (e.g. `bi_demo`) with 2 tables (e.g. `orders` with a
    timestamp column + numeric amount, `customers`), a few hundred rows.
  - REST API source: any reachable JSON endpoint (local mock or public API) for the guided form.
  - `sample.csv` (valid), `broken.csv` (bad rows / wrong types), `not-a-csv.txt` (wrong extension),
    `sample.xlsx` — for upload flows.
- Browser: fresh profile, JS on; one no-JS pass (JS disabled) for the progressive-enhancement
  spot-checks marked ⛌.

---

## 4. Flow Matrix (Checklist)

### A. Health, auth & onboarding

- **FLOW-001 [High] – Health endpoint**
  - **Screen / Route:** `GET /up`
  - **Precondition:** app + Postgres + Redis running.
  - **Steps:** 1. `curl localhost:3000/up`.
  - **Expected:** 200, `{"status":"ok","postgresql":"ok","redis":"ok"}`.
  - **Negative/edge:** stop Redis → status must not be "ok" (health is honest).
  - **Suggested test type:** `API`

- **FLOW-002 [High] – Sign in (valid + invalid)**
  - **Screen / Route:** `/session/new`
  - **Steps:** 1. Submit `owner@bi.local` / `dev-password-1`. 2. Sign out, submit wrong password.
  - **Expected:** valid → redirected to Overview with sidebar + user email in the shell; invalid →
    stays on login with "Try another email address or password." (no session cookie).
  - **Negative/edge:** empty fields (HTML5 required blocks); 11 rapid failed logins → rate-limit
    "Try again later."; password >72 chars.
  - **Suggested test type:** `E2E-UI` + `API`

- **FLOW-003 [High] – Registration**
  - **Screen / Route:** `/registration/new`
  - **Steps:** 1. Create account with new email + password + confirmation.
  - **Expected:** signed in automatically, lands on Overview (or the return URL).
  - **Negative/edge:** mismatched confirmation → inline error, 422; existing email → error;
    password <8 chars; 6 registrations in 3 min → rate-limit alert.
  - **Suggested test type:** `E2E-UI`

- **FLOW-004 [Medium] – Password reset**
  - **Screen / Route:** `/passwords/new` → mailer link → `/passwords/edit/:token`
  - **Steps:** 1. Request reset for seeded user. 2. Open the link from the dev letter
    (`bin/rails console`: `ActionMailer::Base.deliveries.last` or letter opener log). 3. Set a new
    password. 4. Sign in with it.
  - **Expected:** "Password has been reset."; old password rejected; **all previous sessions
    killed** (other browser tabs get logged out).
  - **Negative/edge:** unknown email → same neutral notice (no user enumeration); tampered/expired
    token → "link is invalid or has expired."; mismatched confirmation → "Passwords did not match."
  - **Suggested test type:** `E2E-UI` + `Integration`

- **FLOW-005 [High] – Sign out & back-button**
  - **Screen / Route:** sidebar "Sign out" (and mobile nav)
  - **Steps:** 1. Sign out. 2. Press browser **Back**. 3. Try `/reports` directly.
  - **Expected:** back does **not** resurrect the session (no cached authenticated page acting on
    the old cookie); protected URLs redirect to `/session/new`.
  - **Suggested test type:** `E2E-UI`

- **FLOW-006 [Medium] – Create organization (new user path)**
  - **Screen / Route:** `/organizations/new`
  - **Steps:** 1. As a brand-new user with no membership, create an organization.
  - **Expected:** membership created (owner), tenant cookie written, Overview shows the new org
    name in the header.
  - **Negative/edge:** empty name → validation error; verify a user with zero memberships doesn't
    hit a 500 anywhere (fail-closed `scoped` returns empty, not a crash).
  - **Suggested test type:** `E2E-UI`

### B. Shell & navigation (dead-button sweep targets)

- **FLOW-007 [High] – Overview cards & role-gated links**
  - **Screen / Route:** `/` (home)
  - **Steps:** 1. As owner: click each card link (Data sources, Datasets, Reports, Dashboards,
    Members). 2. Repeat as `viewer@bi.local`.
  - **Expected:** owner sees all five cards and each link lands on its index; viewer sees only the
    cards their policy allows and **no card renders as a visible but dead element**.
  - **Negative/edge:** viewer navigating directly to `/memberships` gets denied (server-side, not
    just hidden link).
  - **Suggested test type:** `E2E-UI`

- **FLOW-008 [High] – Sidebar / mobile nav / active highlighting**
  - **Screen / Route:** application shell (all pages)
  - **Steps:** 1. Walk every nav link; check the active section highlights. 2. Resize to mobile →
    hamburger menu opens, links navigate, menu closes. 3. Click the "BI Platform" logo.
  - **Expected:** every link navigates; active state matches the current section; logo returns to
    Overview.
  - **Negative/edge:** deep link into a sub-page (e.g. a dataset show) → sidebar still renders with
    correct active state; browser Back after nav.
  - **Suggested test type:** `E2E-UI` + `Visual`

- **FLOW-009 [High] – DEAD-BUTTON SWEEP (demo-critical)**
  - **Screen / Route:** every page
  - **Steps:** 1. On each screen, enumerate every clickable element (buttons, links, selects,
    popovers, dialog openers, drag handles, file inputs). 2. Click each one and require an
    **observable effect within ~2s**: navigation, in-place Turbo update, toast, dialog/popover
    open, state badge change, or a visible validation error. 3. Record any element that does
    nothing, logs a console error, or only re-renders identical content.
  - **Expected:** zero inert controls. Pay special attention to:
    - "View configuration" dialog + its ✕ close + Escape (data source show).
    - "N columns" popover + light-dismiss (tables index).
    - Tooltips on close buttons.
    - "Show fields" in the report builder when no dataset is selected (must show the "Select a
      dataset" hint, not nothing).
    - "Add widget" with no report chosen (must show the alert "Choose a report…", not silence).
    - "Preview rows" / "Validate" on a dataset that was never materialized (must show a safe
      message, not a blank panel).
    - "Run report" / "Export CSV" as viewer (buttons must not render at all — a rendered button
      that 403s on click is a demo false positive).
  - **Negative/edge:** check browser console for JS errors on every page (Stimulus controller
    failures leave buttons dead while looking normal).
  - **Suggested test type:** `E2E-UI` (manual sweep + console monitoring)

### C. Data sources & ingestion

- **FLOW-010 [High] – Create data source (database adapter)**
  - **Screen / Route:** `/data_sources/new`
  - **Steps:** 1. Fill name, adapter `postgres`, configuration JSON
    (`{"database":"bi_demo","host":"localhost",...}`), credentials JSON. 2. Save.
  - **Expected:** redirect to source show, notice "created", card shows status + adapter.
  - **Negative/edge:** invalid JSON in either textarea → re-render with "must be valid JSON."
    (422); blank name → field error, focus moves to first errored field; duplicate name if the
    model forbids it.
  - **Suggested test type:** `E2E-UI` + `API`

- **FLOW-011 [High] – Create data source (REST guided form)**
  - **Screen / Route:** `/data_sources/new` (adapter `rest_api`)
  - **Steps:** 1. Pick REST adapter → guided fieldset appears (server-side render). 2. Fill base
    URL, path, pagination, page size, auth type + API key. 3. Save. 4. Edit again.
  - **Expected:** saved; on re-edit the guided fields show stored config but the **API key field is
    empty** (write-only, placeholder "Leave blank to keep the stored key"); "View configuration"
    dialog shows config but **never the secret**.
  - **Negative/edge:** blank credentials on update must keep the stored secret (verify a test
    connection still succeeds after a no-credential edit); advanced JSON overrides guided fields.
  - **Suggested test type:** `E2E-UI` + `Integration` (DB: credentials ciphertext unchanged)

- **FLOW-012 [High] – Test connection (async — verify the outcome, not the notice)**
  - **Screen / Route:** data source show → "Test connection"
  - **Steps:** 1. Click on a valid source. 2. Wait (Sidekiq log + page). 3. Reload. 4. Repeat on a
    source with a bad host/password.
  - **Expected:** valid → after the job runs, "Last tested" timestamp set, outcome success, status
    badge healthy; invalid → outcome/error text displayed in red, status reflects failure. The
    immediate notice is only "Connection test started."
  - **Negative/edge:** click twice quickly → two jobs, page still consistent; Sidekiq down →
    outcome never changes (flag as demo blocker).
  - **Suggested test type:** `E2E-UI` + `Integration`

- **FLOW-013 [High] – Discover schema (async)**
  - **Screen / Route:** data source show → "Discover schema"
  - **Steps:** 1. Click. 2. Wait for job. 3. Reload; check "Discovered tables" card and "Last
    discovery".
  - **Expected:** tables listed with column counts; "Browse tables" link appears.
  - **Negative/edge:** unreachable source → `last_discovery_error` shown on show page AND on the
    tables index (red banner); re-discovery after schema change updates counts.
  - **Suggested test type:** `E2E-UI`

- **FLOW-014 [High] – Tables index: display name, selection, save**
  - **Screen / Route:** `/data_sources/:id/data_tables`
  - **Steps:** 1. Edit a display name, tick "Selected", press Save. 2. Reload. 3. Open the "N
    columns" popover.
  - **Expected:** display name + selection persist after reload; "Selected" badge updates on the
    source page too; popover lists columns with types and closes on Escape/outside click.
  - **Negative/edge:** save with empty display name (if invalid → inline error under the row);
    viewer role → read-only cells, no Save buttons.
  - **Suggested test type:** `E2E-UI`

- **FLOW-015 [High] – Sync configuration**
  - **Screen / Route:** `/data_sources/:id/data_tables/:table_id/sync_configuration/edit`
  - **Steps:** 1. Choose `full_refresh`, save. 2. Choose `incremental` + cursor column + primary
    key column(s), save. 3. Reload both times.
  - **Expected:** strategy shown on tables index updates; cursor/PK persist.
  - **Negative/edge:** incremental **without** cursor column → validation error (stable message);
    cursor column not in the table → rejected; PK column deselected for an incremental table →
    rejected if the model requires it.
  - **Suggested test type:** `E2E-UI` + `API`

- **FLOW-016 [High] – CSV upload & ingest (async)**
  - **Screen / Route:** data source show (csv adapter) → "Upload and ingest"
  - **Steps:** 1. Upload valid `sample.csv`. 2. Wait for the job; open Sync history. 3. Reload the
    source page.
  - **Expected:** "Current file" shows the filename; a sync job appears with counters
    read/written/rejected; tables appear after discovery/ingest.
  - **Negative/edge:** `broken.csv` → job records rejected rows / error summary visible in history
    (not silent); `not-a-csv.txt` → rejected client- or server-side with a clear message;
    **double-click "Upload and ingest"** → no duplicate/corrupt batches (two jobs acceptable,
    data consistent); empty file.
  - **Suggested test type:** `E2E-UI` + `Integration`

- **FLOW-017 [Medium] – XLSX upload**
  - Same as FLOW-016 with `sample.xlsx` on an xlsx adapter; wrong-extension file rejected.
  - **Suggested test type:** `E2E-UI`

- **FLOW-018 [High] – Sync now (selected tables) + per-table Sync**
  - **Screen / Route:** data source show "Sync now (selected tables)"; tables index per-row "Sync"
  - **Steps:** 1. Select 2 tables, sync from the source page. 2. Sync a single table from its row.
  - **Expected:** jobs appear in Sync history scoped to the chosen tables; counters grow;
    `last_synced_at` updates.
  - **Negative/edge:** **sync with zero tables selected** → must show a clear message/alert, not a
    silent no-op job (classic demo false positive); sync while a sync is running (concurrency
    behavior defined or guarded); incremental sync twice → second run reads 0 new rows but
    succeeds.
  - **Suggested test type:** `E2E-UI` + `Integration` (analytics table row counts in psql)

- **FLOW-019 [High] – Sync history & auto-refresh**
  - **Screen / Route:** `/data_sources/:id/sync_jobs`
  - **Steps:** 1. Start a sync, watch the history page without reloading (auto-refresh every 3s
    while a job is non-terminal). 2. After completion, confirm refresh stops. 3. Reload manually.
  - **Expected:** status transitions appear live (queued → running → succeeded/failed), duration
    and counters fill in; no refresh loop after all terminal.
  - **Negative/edge:** failed job shows a safe error summary (no SQL/stack trace leaked); batch
    sub-rows show per-table counters.
  - **Suggested test type:** `E2E-UI`

### D. Datasets (modeling)

- **FLOW-020 [High] – Create dataset over ingested tables**
  - **Screen / Route:** `/datasets/new`
  - **Steps:** 1. Name, description, materialization strategy, refresh interval, tick 1–2 source
    tables. 2. Save.
  - **Expected:** redirect to dataset show; Summary card (status, strategy, version 1) and
    Definition card list the source tables.
  - **Negative/edge:** no tables selected → validation error; no tables discovered at all → the
    form shows "No tables discovered yet" hint; refresh interval 0/negative blocked by `min: 1`.
  - **Suggested test type:** `E2E-UI`

- **FLOW-021 [High] – Dataset section tabs (Turbo Frames + deep links)**
  - **Screen / Route:** dataset show → tabs Dimensions / Metrics / Relationships / Preview /
    Validation
  - **Steps:** 1. Click each tab; content loads lazily in its frame. 2. Deep-link
    `/datasets/:id?section=preview` in a new tab. 3. Browser Back after switching tabs. 4. Reload.
  - **Expected:** active tab styling + `aria-current` follow; deep link opens the right section;
    Back returns to the previous section (history advanced, not broken); reload keeps the section.
  - **Negative/edge:** click tabs rapidly → no frame mixups; frame error state (if a section fails)
    shows the frame_error message, not a broken frame.
  - **Suggested test type:** `E2E-UI`

- **FLOW-022 [High] – Dimensions add/remove**
  - **Screen / Route:** dataset show → Dimensions section
  - **Steps:** 1. Add dimension (name, field from the schema-column select, type). 2. Add an
    invalid one (field not in the table). 3. Remove one (confirm dialog → accept; then another →
    cancel).
  - **Expected:** row appears in the table; invalid one is rejected with a message; Remove asks
    "cannot be undone", accept deletes the row, cancel keeps it.
  - **Negative/edge:** duplicate name; empty name (required); field select empty when no schema
    columns (free-text input path).
  - **Suggested test type:** `E2E-UI`

- **FLOW-023 [High] – Metrics add/remove**
  - Same pattern as FLOW-022 on the Metrics section (aggregation + field). Verify only **active**
    metrics appear later in the report builder field picker.
  - **Negative/edge:** metric over a non-numeric field → rejected or warned per model rules.
  - **Suggested test type:** `E2E-UI`

- **FLOW-024 [Medium] – Relationships add/remove**
  - **Screen / Route:** dataset show → Relationships
  - **Steps:** 1. Add a relationship to a second dataset (cardinality, source key, target key).
    2. Remove it. 3. Check the "incoming" list from the other dataset's page.
  - **Expected:** outgoing row with keys `source → target`; incoming rows show on the related
    dataset with no Remove button; removal confirm works.
  - **Negative/edge:** related dataset = itself (excluded from the select); keys that don't exist
    → caught by Validate (FLOW-026).
  - **Suggested test type:** `E2E-UI`

- **FLOW-025 [High] – Dataset preview**
  - **Screen / Route:** dataset show → Preview → "Preview rows"
  - **Steps:** 1. Click Preview rows. 2. Observe. 3. Reload (does the sample persist or reset?).
  - **Expected:** sample rows table (up to the limit) from the materialized table, or a **safe,
    explicit message** if the dataset is not materialized yet ("status: …" shown) — never a blank
    panel.
  - **Negative/edge:** materialized table empty → "has no rows" message; viewer role → no button.
  - **Suggested test type:** `E2E-UI`

- **FLOW-026 [High] – Dataset validation**
  - **Screen / Route:** dataset show → Validation → "Validate"
  - **Steps:** 1. Validate a good model → success message. 2. Break it (rename a field / delete a
    column from the source) → Validate again.
  - **Expected:** valid → green "model is valid"; invalid → per-item error list (dimension/metric/
    relationship with reasons).
  - **Suggested test type:** `E2E-UI`

- **FLOW-027 [Medium] – Dataset edit / delete**
  - **Steps:** 1. Edit name/strategy, save, verify show page. 2. Delete a dataset that reports
    depend on (confirm dialog).
  - **Expected:** edits persist; deletion removes it from the index; dependent reports show a safe
    unavailable/invalid state (not a 500) — check Reports index and any dashboard widget.
  - **Suggested test type:** `E2E-UI`

### E. Reports (builder, run, export)

- **FLOW-028 [High] – Report builder: full happy path**
  - **Screen / Route:** `/reports/new`
  - **Steps:** 1. Name + description. 2. Pick dataset → "Show fields" (or JS auto-swap) → tick
    dimensions + metrics. 3. "Add filter" → choose field/operator/value; add a second filter, then
    remove one. 4. "Add sort" → field + direction. 5. Row limit. 6. "Preview" → check the preview
    table + row count + duration. 7. Pick visualization type + options (title, legend, axis
    titles — only applicable rows rendered). 8. Save.
  - **Expected:** preview shows real rows from the materialized dataset; save redirects to report
    show; Query definition card mirrors exactly what was staged (dimensions, metrics, filters,
    sort, limit).
  - **Negative/edge:** preview with no dataset → "Select a dataset to preview."; filter with empty
    value on `equals` → validation error on save; `in` operator with comma list; numeric field
    with text value → clear engine error; switching dataset clears previously picked fields (AC:
    no cross-dataset definitions); save with zero dimensions AND zero metrics → rejected with a
    stable message.
  - **Suggested test type:** `E2E-UI`

- **FLOW-029 [High] – Report run (Turbo Stream) + chart render**
  - **Screen / Route:** report show → "Run report"
  - **Steps:** 1. Click Run. 2. Observe in-place update + toast. 3. Reload. 4. Run each
    visualization type at least once (table, bar, line, area, pie, donut) on a suitable dataset.
  - **Expected:** results surface replaced in place with row count + duration + chart (ECharts
    canvas/SVG visible) or data table; toast confirms; after reload the chart re-renders (no
    blank box).
  - **Negative/edge:** run after the dataset changed → "stored query definition is no longer
    valid…" (safe message, 422 state); dataset not materialized → conflict message; viewer role →
    no Run/Export buttons rendered; check console for chart JS errors on every type.
  - **Suggested test type:** `E2E-UI` + `Visual`

- **FLOW-030 [High] – CSV export (inline)**
  - **Screen / Route:** report show → "Export CSV"
  - **Steps:** 1. Click on a small report. 2. Open the downloaded file.
  - **Expected:** a `.csv` attachment downloads with the query's columns/rows; header injection
    safe (filename derived from report name/id).
  - **Negative/edge:** export as viewer → button not rendered; direct `POST /reports/:id/export`
    as viewer via curl → 403.
  - **Suggested test type:** `E2E-UI` + `API`

- **FLOW-031 [Medium] – CSV export (large, two-click flow)**
  - **Precondition:** a report returning more than the inline cap (default 5,000 rows).
  - **Steps:** 1. Click Export CSV → notice "…being generated — use Export CSV again in a moment".
    2. Wait for Sidekiq to finish. 3. Click Export CSV again.
  - **Expected:** second click downloads the capped file; the temp file is deleted after download
    (verify `ExportReportJob.export_path` gone); audit event recorded.
  - **Negative/edge:** clicking the second time **too early** → another enqueue + notice (not a
    corrupt download); this two-step UX must be understood by the demo presenter — flag it in the
    demo script.
  - **Suggested test type:** `E2E-UI` + `Integration`

- **FLOW-032 [Medium] – Report edit / delete**
  - **Steps:** 1. Open edit → builder pre-filled from the stored definition → change a filter →
    save → verify show page. 2. Delete a report used as a dashboard widget.
  - **Expected:** edit persists; delete removes from index; the dashboard widget degrades to its
    safe "unavailable" state (see FLOW-036).
  - **Suggested test type:** `E2E-UI`

- **FLOW-033 [Low] – No-JS builder spot-check ⛌**
  - Disable JS; repeat FLOW-028 steps 2–6 using the round-trip buttons only.
  - **Expected:** every builder button still works (staged state survives round trips).
  - **Suggested test type:** `E2E-UI`

### F. Dashboards

- **FLOW-034 [High] – Dashboard create + add widgets**
  - **Screen / Route:** `/dashboards/new` → builder
  - **Steps:** 1. Create with name + visibility. 2. In the builder, choose a report → "Add widget"
    (repeat with 2–3 reports). 3. Save.
  - **Expected:** widget rows appear with position/width/height; read mode renders each widget's
    chart/table in the grid.
  - **Negative/edge:** "Add widget" with no report chosen → alert "Choose a report to add as a
    widget." (not silence); "New dashboard" button visibility on an empty index (header hides it
    when there are no dashboards, empty-state shows it — confirm both paths work).
  - **Suggested test type:** `E2E-UI`

- **FLOW-035 [High] – Widget reorder, resize, remove**
  - **Screen / Route:** dashboard builder
  - **Steps:** 1. "Move up"/"Move down" on a widget. 2. Drag a row onto another (drag & drop). 3.
    Drag the "Resize" handle. 4. Set width/height numerically. 5. Tick "Remove" on a widget and
    save. 6. Save and reopen the builder.
  - **Expected:** order changes persist after save + reload; resize persists (layout derived
    server-side); removed widget disappears from read mode.
  - **Negative/edge:** move up on the first widget / move down on the last → no-op without error;
    width beyond the grid → layout validation error re-renders the builder with a stable message
    (and nothing half-saved); drag & drop with JS on, verify the no-JS buttons still match the
    result.
  - **Suggested test type:** `E2E-UI`

- **FLOW-036 [High] – Global filters (build + read mode)**
  - **Screen / Route:** dashboard builder "Global filters" → dashboard read mode
  - **Steps:** 1. Add filter (label, operator, data type) and map it to a dimension of widget A
    only; save. 2. On read mode, type a value and press "Apply filters". 3. Change the input
    (auto-submit on change). 4. "Clear". 5. Submit an invalid value for the declared type.
  - **Expected:** widget A filtered (row count/chart changes), widget B unaffected; auto-submit
    works; Clear resets; invalid value → per-filter error text under the input, widgets show the
    safe "applied filters are not valid for this widget" state — dashboard never 500s.
  - **Negative/edge:** filter mapped to nothing (all widgets unmapped) → applying changes nothing
    (acceptable but must not error); remove filter in builder; same-named fields in different
    datasets are not auto-mapped.
  - **Suggested test type:** `E2E-UI`

- **FLOW-037 [High] – Dashboard read mode resilience**
  - **Steps:** 1. Delete a report used by a widget (or make its dataset invalid) → open the
    dashboard. 2. Reload. 3. Check each widget state.
  - **Expected:** broken widget renders its own safe state ("unavailable"/"invalid"/error
    message); healthy widgets still render; the page never white-screens.
  - **Suggested test type:** `E2E-UI`

- **FLOW-038 [Medium] – Dashboard duplicate / edit / delete**
  - **Steps:** 1. "Duplicate" → lands on the copy with widgets + layout + filters intact. 2. Edit
    name/visibility. 3. Delete (confirm).
  - **Expected:** copy is independent (editing the copy doesn't change the original); delete
    removes from index.
  - **Suggested test type:** `E2E-UI`

### G. Members, roles & tenant isolation

- **FLOW-039 [High] – Add member (existing & invited user)**
  - **Screen / Route:** `/memberships`
  - **Steps:** 1. Add an existing user's email with role analyst → Turbo Stream appends the row +
    toast. 2. Add an unknown email → user is created and membership shows status "invited". 3.
    Reload.
  - **Expected:** both rows persist; invited status badge; owner role not offered unless the
    current user may grant it.
  - **Negative/edge:** duplicate membership (same user twice) → alert with the validation message;
    invalid email format; empty email (required).
  - **Suggested test type:** `E2E-UI`

- **FLOW-040 [High] – Change role / remove member (protections)**
  - **Steps:** 1. Change a member viewer→analyst (row replaced in place + toast). 2. Try to change
    the **last owner's** role / remove the last owner. 3. Remove a normal member (confirm →
    accept; another → cancel).
  - **Expected:** role change persists; last-owner demotion/removal **rejected** with a clear
    message; removal deletes the row.
  - **Negative/edge:** admin attempting to grant owner (UI hides it; direct POST via curl → 403).
  - **Suggested test type:** `E2E-UI` + `API`

- **FLOW-041 [High] – Role gating across the whole app**
  - **Steps:** Sign in as each role and walk the main pages: viewer, analyst, admin.
  - **Expected (matrix to verify):**
    - viewer: read-only everywhere; no New/Edit/Delete/Run/Export/Sync/Upload/Add-member controls
      rendered; direct URL/API access denied (403/redirect), never a 500.
    - analyst: can build/run reports and (per policy) manage datasets/reports; no member or source
      deletion.
    - admin: everything except owner-grant/last-owner operations.
  - **Negative/edge:** for every hidden button, hit its endpoint directly with curl as that role →
    denied server-side (T-03: hiding is cosmetic, the server decides).
  - **Suggested test type:** `E2E-UI` + `API`

- **FLOW-042 [High] – Tenant isolation (cross-org)**
  - **Steps:** 1. As `outsider@bi.local` (Other Org), guess Dev Org record URLs:
    `/data_sources/<dev-id>`, `/reports/<dev-id>`, `/dashboards/<dev-id>`, `/datasets/<dev-id>`,
    `/memberships/<dev-membership-id>` (edit/delete too). 2. As a Dev Org member, POST
    `/tenant_context` with `organization_id` of Other Org.
  - **Expected:** all cross-org lookups → 404 (not 403, not data); tenant switch → 403 unless
    active membership; the signed cookie cannot be forged (tamper → falls back to first
    membership).
  - **Suggested test type:** `API` + `E2E-UI`

- **FLOW-043 [Medium] – Tenant context switch (multi-org user)**
  - **Steps:** Give the owner a membership in Other Org; POST `/tenant_context` (org B) → verify
    Overview header shows org B and all indexes show only org B records; switch back.
  - **Expected:** every list re-scopes; no org A data leaks into org B pages.
  - **Suggested test type:** `E2E-UI` + `API`

### H. Session, persistence & browser behavior

- **FLOW-044 [High] – Persistence across reload**
  - **Steps:** After creating a source → table selection → dataset → dimension → report →
    dashboard widget: reload each page (F5) and confirm everything is still there.
  - **Expected:** nothing was "saved only in the page"; every created artifact survives reload.
  - **Suggested test type:** `E2E-UI`

- **FLOW-045 [Medium] – Back/forward & Turbo**
  - **Steps:** Navigate index → show → edit → Back → Back → Forward; also Back out of a Turbo
    Frame tab (dataset sections) and after a form submit (follow the PRG pattern).
  - **Expected:** no stale/duplicated content, no "form resubmission?" prompts on normal nav,
    frames restore correctly.
  - **Negative/edge:** submit a form then Back → browser may warn on POST replay (acceptable);
    confirm no double-create.
  - **Suggested test type:** `E2E-UI`

- **FLOW-046 [High] – Double-submit protection**
  - **Steps:** On each primary submit (sign in, create source, upload CSV, add member, save
    report/dashboard, Run report), double-click rapidly.
  - **Expected:** no duplicates where the domain forbids them (members, sources with unique
    names); at worst two jobs for async ops with consistent history; no 500s.
  - **Suggested test type:** `E2E-UI`

- **FLOW-047 [Medium] – Unauthenticated access**
  - **Steps:** Signed out, `curl -i` each main path (`/`, `/data_sources`, `/datasets`,
    `/reports`, `/dashboards`, `/memberships`, `/tenant_context`, JSON formats).
  - **Expected:** 302 to `/session/new` (HTML) or 401/302 (JSON); no data leaked; return URL
    honored after sign-in.
  - **Suggested test type:** `API`

- **FLOW-048 [Medium] – JSON API surface**
  - **Steps:** With the session cookie, `curl` the `.json` formats of index/show for data_sources,
    datasets, reports, dashboards, and `POST /datasets/:id/queries` (Q-06) with a valid and an
    invalid definition.
  - **Expected:** query output only (no credentials/SQL internals); invalid definition → safe
    error JSON with code + message; tenant scoping respected in JSON too.
  - **Suggested test type:** `API`

- **FLOW-049 [Low] – Error pages & degraded health**
  - **Steps:** Request a nonexistent record (`/reports/999999`); optionally stop Redis and hit
    `/up` and an async action.
  - **Expected:** Rails 404 page (not a stack trace); `/up` reports degraded; async actions fail
    gracefully (jobs stay queued — flag as known limitation for the demo).
  - **Suggested test type:** `API`

---

## 5. Demo False-Positive Sweep (pre-demo checklist)

Run this 15-minute pass immediately before the demo, on the demo dataset, in a clean browser
profile:

1. **Every button clicked once** on the demo path (Overview → Sources → Tables → Dataset → Report
   → Dashboard → Members): each must produce its observable effect (§4 rule). No console errors.
2. **Async trio verified live:** Test connection, Discover schema, Sync — Sidekiq terminal shows
   the job processing AND the page reflects the outcome. If Sidekiq is down, do not demo async
   features.
3. **Empty-state traps:** "Sync now" with nothing selected; "Add widget" with no report; "Preview
   rows" before materialization; "Show fields" with no dataset; "Export CSV" on a >5k-row report
   (two-click flow — either pre-generate the file or avoid it in the demo).
4. **Role view:** whatever account presents the demo, confirm no visible control 403s on click.
5. **Reload persistence:** create one of each artifact, reload, confirm present.
6. **Confirm dialogs:** trigger one delete-confirm and press Cancel — nothing deleted; press OK on
   a disposable record — deleted with notice.
7. **Toasts:** at least one Turbo Stream toast observed (add member / run report); toasts dismiss
   on their own.
8. **Charts:** every visualization used in the demo renders after a hard reload (ECharts asset
   present: `vendor/javascript/echarts.min.js`).
9. **Tailwind built** (`bin/rails tailwindcss:build`) — an unstyled demo is the most common
   "everything looks broken" false positive.
10. **Seed data sane:** `bin/rails db:seed` idempotent; demo org/user/source/dataset/report/
    dashboard all present and healthy before doors open.

**Finding severity for the demo:** any control that renders but does nothing observable, any
"started" notice with no outcome, any 403-on-click, any console error on the demo path → demo
blocker; fix or cut that feature from the script.
