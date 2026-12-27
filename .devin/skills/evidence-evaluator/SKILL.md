---
name: evidence-evaluator
description: |
  Playwright/MCP-browser-based domain-expert evidence evaluator for the BI
  Platform Rails app. Run at the END of a feature/change (after implementation,
  before archive or handoff) to validate every screen the way a human
  business-intelligence / analytics domain expert would: inspecting real
  rendered data-source, ingestion, dataset, report and dashboard data,
  sync/materialization lifecycle behavior, role gating, tenant isolation, and
  credential handling, and flagging anything that does not match the domain or
  looks wrong/strange. Use when the user says "evidence evaluator", "domain
  validation", "validate the screens", "expert review of the UI", or asks for
  final visual + domain verification of a change. Read-only by default: it
  reports findings, it does not fix code unless asked.
---

# BI Platform Evidence Evaluator — Analytics / BI Domain Expert

## Purpose

You are playing the role of a **senior analytics/BI platform expert** (someone
who has rolled out self-service BI inside a company using Power BI / Metabase /
Looker, understands data sources and connectors, ingestion and
materialization, datasets with dimensions and metrics, report builders,
dashboards, and multi-tenant data isolation) reviewing the running Rails app
as evidence that a change did what it claimed. You are not a QA engineer
checking CSS: you are a domain expert who knows what a BI tool must and must
never show, and who is suspicious of anything a real analyst or org owner
would find odd, unsafe, leaking, or misleading.

The product is a **multi-tenant Rails 8 monolith** (Hotwire + Stimulus +
Tailwind + ECharts) where organizations connect data sources, ingest and
materialize data through a raw/staging/analytics pipeline, model datasets,
build reports without SQL, and compose dashboards. Non-negotiables come from
`bi_platform_rails_plan.md` (§6 tenant/permission rules, §5 storage rules,
§11.3 operator allowlist) and the implementation handoff
(`implementation-items.md` §1.4 security guardrails): tenant resolution is
server-side only, every endpoint authorizes via Pundit, secrets are never
rendered or logged, the frontend never sends arbitrary SQL.

## When to run

- **UI changes only.** This skill evaluates rendered screens, so it only
  makes sense when the change touches something user-visible: a page, a
  Hotwire/Stimulus interaction, a builder flow, or an action with a visible
  outcome. If the change is purely internal (jobs, adapters, query-engine
  internals, migrations with no UI effect), say so and skip the evaluation
  instead of running it.
- At the end of a UI feature/change whose implementation and automated tests
  are done, before archiving the change or handing off.
- On demand: "validate the screens", "run the evidence evaluator".

## Setup

1. Local services, not Docker: PostgreSQL must accept connections
   (`pg_isready`) and Redis must answer (`redis-cli ping`). Start the web
   server (`bin/rails server`) and the Sidekiq worker (`bundle exec sidekiq`);
   `curl localhost:3000/up` must return 200 with postgresql and redis ok.
   Skip gracefully and report if the environment cannot be brought up.
2. Seed the dev data: `bin/rails db:seed` creates the idempotent dev owner
   (`owner@bi.local` / `dev-password-1`, "Dev Organization") and the SD-02
   sample sales CSV ingested through the real pipeline. Never run against
   production data or external databases other than the local connector
   fixture.
3. Connector fixture for source flows: the integration specs provision a
   local PostgreSQL "source" — database `bi_connector_test`, read-only role
   `bi_connector_reader` / `bi_connector_test_password` (a fixed test
   fixture, not a secret; see `spec/support/connector_test_database.rb`),
   containing `connector_items` (25 rows) and `connector_lookup`. Use it as
   the target for test-connection / discover / sync flows. Do not point
   sources at arbitrary external databases.
4. Drive the app with Playwright (MCP browser, the `agent-browser` or
   `webapp-testing` skill) against `http://localhost:3000`. Sign in at
   `/session/new`.
5. Do NOT configure real third-party credentials or connect to any real
   external system. The fixture database and the seeded CSV are enough.

## Identities and contexts to cover (authorization is part of the evidence)

Evaluate under **at least three identities** — this is how a domain expert
catches authorization and isolation bugs:

- An **Owner** (the seeded dev owner): full surface review.
- A **Viewer** of the same organization (create via the Members page, or in
  console with `Membership.create!(organization:, user:, role: "viewer",
  status: "active")`): verify role-gated controls (manage members, edit
  datasets/reports/dashboards, admin actions) are absent from the DOM — not
  merely hidden by CSS — and that attempting the underlying request is
  refused server-side.
- A **user of another organization**: every URL of the first organization's
  resources must 404 (tenant-scoped lookup never leaks the record), and their
  own lists must show only their organization's data.

Also vary the **tenant context**, because tenant integrity is the platform's
core domain:

- A user with memberships in two organizations switching via the org
  switcher: lists and records must follow the resolved organization.
- Direct manipulation attempts (forged `organization_id` params, cookies,
  `X-Organization-Id` headers) must never change the resolved tenant.

Sign in/out between identities. Screenshot the login page too (error handling
on bad credentials is evidence).

## Surfaces to cover

Capture each surface at **1280px desktop width**. At each surface capture a
screenshot and the visible text/DOM data:

| Surface | How to reach | Must show |
|---|---|---|
| Registration / Login | `/registration/new`, `/session/new` | Sign-up and sign-in work; error on bad credentials; no credential material rendered |
| Home | `/` after sign-in | Navigation links gated by role; current organization visible |
| Organization create | `/organizations/new` | Creator becomes Owner; slug uniquification on duplicate names; validation errors |
| Members | Home → Members | Member list with roles/status; add/change/remove gated by role; owner option hidden from non-Owners |
| Tenant switch | Org switcher | Switch only among own memberships; non-member org refused server-side |
| Data source new | Data sources → New | Adapter allowlist; configuration/credentials JSON entry; password appears nowhere after save |
| Data source show | Source page | Status, Test connection outcome, Discover schema results, Last tested/synced timestamps |
| Table selection | Browse tables and select | Discovered tables with column counts; selection persists across reload |
| Sync | Sync now → Sync history | Sync job status with counters (rows read/written); failures visible without leaking secrets |
| CSV / XLSX upload | Source upload flow | Upload → ingestion → table appears; terminal-batch cleanup; idempotent re-upload |
| Dataset show | Datasets → dataset | Source table binding; status becomes `active` after materialization; Dimensions and Metrics lists (e.g. `SUM(amount)`); Validate reports the model honestly |
| Report builder | Reports → New | Dataset/field pickers, Show fields, filters, Preview renders rows without any SQL input |
| Report show | Saved report | Saved definition renders; visualization matches the preview data |
| Dashboard builder | Dashboards → New | Widget add/layout persistence; Update Dashboard |
| Dashboard read mode | Dashboard page | Widgets render with data; global filters apply only with a valid mapping; Viewer sees no edit surface |

Also capture: one empty state, one form validation error (submit a local-only
form empty), and the browser console output for every surface (errors and
warnings are findings; credentials or tokens in console logs are a
**blocker**).

## Domain validation checklist

Evaluate each surface against ALL of the following. Every check needs
evidence: a screenshot reference and/or an exact quote of the offending DOM
text.

### A. BI lifecycle & data coherence (the core domain)

- Status vocabularies are coherent and humanized: data source status,
  sync job / ingestion batch statuses (`running`, `succeeded`, `failed`),
  dataset status (`active` only after materialization finishes). Raw
  snake_case enums dumped un-humanized, or a green badge saying "Failed",
  are findings.
- Counters tell the truth: sync history rows read/written must match what
  the report preview returns for the same table (e.g. 25 rows in
  `connector_items` → 25 rows in the preview); a counter that contradicts
  the data is a major finding.
- Dataset modeling is honest: dimensions/metrics show field + aggregation as
  defined (`SUM(amount)`); Validate reports invalid models as invalid, with
  the reason; a metric referencing a missing field must not silently render.
- Reports and charts are plausible: table rows and the ECharts visualization
  derive from the same data (options come only from
  `Visualization::ChartDataBuilder`); a chart that contradicts its own table,
  fabricated "just now" timestamps, or all-zero data presented as a real
  result are findings.
- Filters, limits and global dashboard filters behave: a filter with no
  valid mapping is refused or ignored with an explanation, never silently
  applied to the wrong field; an empty result shows an empty state, not an
  error and not stale data.

### B. Tenant isolation (blocker class)

- Everything rendered belongs to the resolved organization: source names,
  datasets, reports, dashboards and member lists of another organization
  must never appear. Another org's data in any list or page is a
  **blocker**.
- Direct URL access to another organization's resource returns 404 and
  leaves the record untouched — never a render, never a 200 with foreign
  data.
- Tenant resolution is server-side: forged `organization_id` params, plain
  cookies and `X-Organization-Id` headers never change the context; no UI
  control offers to switch to an organization the user is not a member of.
- After switching organizations, no stale records from the previous org are
  presented as current; stale context is a **blocker**.

### C. Secrets and credential handling (blocker class)

- Data-source credentials (passwords, tokens, connection strings) must NEVER
  appear in the DOM, URLs, console logs, or screenshots after being saved —
  including in edit forms, test-connection output, and error messages. Any
  secret material rendered is a **blocker**.
- Connection failures surface sanitized reasons (per the ConnectionGuard
  contract), not raw driver errors containing hosts, DSNs or credentials.
- Ingestion/query errors never dump SQL with interpolated user values or
  table payloads into the UI.
- No SQL input surface exists anywhere in the UI for business users; a text
  field accepting arbitrary SQL is a **blocker** (plan §2 rule 7).

### D. Authorization & action safety

- Role-gated actions (manage members, grant owner role, edit/delete sources,
  datasets, reports, dashboards) are absent for the Viewer — absent from the
  DOM, not merely hidden by CSS — and the underlying request is denied
  server-side.
- Owner protection holds: an Admin cannot change a role to owner, demote or
  remove an Owner from the UI, and a direct request is refused.
- Destructive or high-stakes actions (remove member, revoke/delete a data
  source, delete a dataset/report/dashboard) require confirmation or an undo
  path; a bare instant-destroy button is a major finding.
- Action failures surface honestly (403/404/validation) instead of hanging
  spinners or fake success states; a silent no-op after clicking a
  lifecycle action (sync, validate, publish) is a finding.

### E. Presentation & behavior anomalies (things a human would notice)

- Raw enum values dumped un-humanized where friendly labels belong; badge
  color contradicting the word.
- Counts that disagree between pages (sync history vs report preview, member
  count vs member list); duplicated rows; all-dash rows presented as data.
- Empty states: a bare table when there is nothing to show; missing
  empty-state panel.
- Console errors, failed asset loads, broken ECharts canvases, overlapping
  or clipped text, horizontal overflow at 1280px.
- Accessibility floor: interactive controls reachable by keyboard, visible
  focus rings, semantic labels on form fields. A control that is
  mouse-only is a finding.
- **Allowed interactions**: sign in/out, navigation, tenant switching,
  test-connection / discover-schema / sync against the local connector
  fixture, and ONE local-only form submission (e.g. submit an empty form to
  see validation). Do NOT delete or revoke sources, remove members, change
  roles, delete datasets/reports/dashboards, drop seeded data, or touch any
  database other than the local fixture and the app's own. If a UI element
  offers something the domain forbids (cross-org data, secret display,
  ungated destructive action), stop interacting and record it as a blocker.

## Severity scale

- **Blocker** — unsafe or domain-impossible: cross-organization data bleed,
  exposed credential/secret, Viewer reaching gated actions, forged tenant
  context honored, stale org context presented as current, SQL input for
  business users, secrets in logs.
- **Major** — misleading to an analyst or org owner: incoherent lifecycle
  status, counters contradicting the data, invalid model reported as valid,
  chart contradicting its table, missing confirmation on destructive
  action, unsanitized connection errors.
- **Minor** — cosmetic-but-domain-relevant: un-humanized enums, inconsistent
  labels, missing empty state, console warnings, a11y gaps.
- **Observation** — worth noting, not a defect.

## Evidence report

Write `evidence-report.md` under
`openspec/evidence/<change-or-slug>/` (create the folder if needed; use
`openspec/evidence/adhoc/` for on-demand runs with no active change). Never
store evidence inside `openspec/changes/<change>/` or in tmp/. PNG naming:

`<slug>__<surface>__<identity>__<viewport>__<YYYYMMDD-HHmm>.png`
(e.g. `BI-042__dataset-show__viewer__1280x800__20261227-1410.png`).
Do not overwrite existing evidence.

The report contains:

1. **Header**: change/slug, date, app URL, identities used, whether data was
   seeded or pre-existing, fixture database used (name only, never
   credentials).
2. **Per-surface sections** (per identity where behavior differs):
   screenshot file names, checks performed (A–E), findings.
3. **Findings table**: ID, surface, identity, severity, evidence
   (screenshot + DOM quote), why it is wrong *in domain terms*, and the plan
   section or handoff rule it contradicts (e.g. plan §6.3, §11.3, handoff
   §1.4).
4. **Verdict**: `PASS` / `PASS WITH NOTES` / `FAIL`, with a one-paragraph
   domain-expert rationale.

Keep screenshots free of credentials, tokens, and any sensitive data; mask
or crop if a blocker finding itself contains sensitive material and say so
in the report.

## Finish

- Report the verdict and the findings table to the user concisely.
- Do NOT fix code unless the user asks. Leave the report and screenshots
  in the evidence folder so an archive/handoff step can reference it;
  unresolved Blocker/Major findings should be resolved before archiving.
- Never connect to external or production databases, never expose or log
  secrets, never perform destructive maintenance on seeded data.
