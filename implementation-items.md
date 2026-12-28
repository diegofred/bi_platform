# BI Platform MVP — Implementation Items (Planning Handoff)

**Source:** `bi_platform_rails_plan.md` v1.0 (22-Dec-2026)
**Template:** `generate-implementation-items.md` (devin-batch-runner prompt-templates)
**Target repository:** `/home/diego/labs/bi-platform` (greenfield — no code yet)
**Status of this document:** Proposal for review. No implementation has started.

---

## 1. Scope and guardrails

### 1.1 User-visible and system outcomes

- A multi-tenant, self-service BI platform on Rails 8.x + PostgreSQL where an organization can:
  connect data sources (PostgreSQL, MySQL, REST API, CSV, XLSX), ingest data into a
  consolidated analytics store, model datasets with dimensions/metrics/relationships,
  build reports visually (no SQL for business users), compose dashboards from reports,
  and view them under role-based permissions with strict tenant isolation.
- The primary acceptance path is the end-to-end flow of plan §28 (create org → connect
  PostgreSQL → discover → import → dataset → dimension+metric → report → dashboard →
  Viewer access → cross-org denial).

### 1.2 Explicit non-goals (MVP)

From plan §1.2, §11.5, §23 and §7.4:

- SQL Editor (post-MVP; §25.2 decision #6 required first).
- Public/shared dashboard links (`dashboard_shares` — Fase 2).
- PDF/XLSX export, scheduled reports, subscriptions, alerts (Fase 2).
- Streaming/real-time, CDC, distributed OLAP, DAX-like modeling language, ML.
- Webhooks ingestion, public API versioning, connector marketplace, connector SDK.
- Real-time collaboration, cell-level permissions, cross-source federated joins.
- ClickHouse/Snowflake/BigQuery or any second analytics engine.
- React; any SPA framework.

### 1.3 Preserved behavior and contracts

- Plan §8 connector contract (`test_connection`, `discover_schema`, `list_tables`,
  `describe_table`, `extract`, `capabilities`) — every connector must implement it.
- Plan §11.3 operator allowlist; §11.4 query security/limits; §10.3 aggregation set
  (`SUM`, `COUNT`, `COUNT_DISTINCT`, `AVG`, `MIN`, `MAX`).
- Plan §15 route conventions (authorization per endpoint, strong params, consistent
  JSON errors, pagination, no secrets in responses).
- Plan §27 Definition of Done applies to every item.

### 1.4 Constraints

- **Stack (pinned via lockfile, no major upgrades mid-MVP):** Ruby 3.3+, Rails 8.x,
  PostgreSQL, Redis, Sidekiq, Hotwire/Stimulus, Tailwind CSS, Apache ECharts, Devise
  (or Rails 8 built-in auth), Pundit, RSpec + FactoryBot, GitHub Actions.
- **Recorded deviation from plan §3/§22 (owner decision, 2026-12-23):** the MVP runs
  entirely locally without Docker. PostgreSQL and Redis run as local system services
  on the development host; integration tests (D-03, D-04, I-04, I-05, Q-04, H-07) run
  against those local instances instead of containerized ones. Docker/Compose may be
  reintroduced at deployment time (H-06) if the staging target requires it.
- **Dependencies to justify at introduction:** `pg`, `mysql2`, `roo` (or maintained
  alternative), `csv` (stdlib), `rack-attack`, `strong_migrations`, `brakeman`,
  `bundler-audit`.
- **Security guardrails (plan §6.3, §8.4, §20):** tenant resolved server-side only;
  organization scope on every operation; credentials encrypted at rest and never logged
  or returned; parameterized SQL with metadata-resolved identifiers; SSRF guards on
  outbound connections; read-only external DB users; timeouts and row/size limits;
  audit events for sensitive actions.
- **Data guardrails (plan §5.2):** typed analytics tables (no JSONB-only business
  model); every imported record traceable to source + ingestion batch; a failed partial
  batch must never replace a valid materialization.

### 1.5 Dependency and manifest decisions

- New gems are added only in the item that first needs them, via `bundle add`, with a
  one-line justification in the item's PR/commit.
- `roo` vs. alternative for XLSX is a decision recorded in I-07 (plan §3.2 allows either).

---

## 2. Current-state inventory

The repository is greenfield: it contains only `bi_platform_rails_plan.md`. There is no
git history, no build, no tests. **Baseline failures: none exist; the baseline is
established by F-01/F-02 and all later items are measured against it.**

| Area/file (planned) | Current responsibility | Coupling/pain | Callers or users | Existing tests | Change risk |
|---|---|---|---|---|---|
| Rails app skeleton, local services, CI | none — greenfield | n/a | all later items | none | Low (foundational, done first) |
| Identity/tenancy (org, membership, roles, policies) | none | every resource depends on it | all domain modules | none | High (expensive to fix later — plan §29) |
| Connectors + ingestion | none | touches external systems; security-sensitive | sync jobs, datasets | none | High (SSRF, secrets, partial failures) |
| Semantic layer (datasets, dims, metrics) | none | feeds Query Engine and Reports | query engine, reports | none | Medium |
| Query Engine | none | security-critical (SQL generation) | reports, dashboards | none | High (injection, limits) |
| Reports/dashboards UI | none | user-facing; ECharts integration | end users | none | Medium |
| Hardening/observability/release | none | cross-cutting | operations | none | Medium |

Prioritization rationale: tenancy and security foundations carry the highest
regression cost (plan §29 explicitly warns); connectors/ingestion carry the highest
external-failure risk; the Query Engine carries the highest injection risk. The build
order below follows dependency direction, not file size.

---

## 3–6. Candidate slices, acceptance criteria, validation, contracts

Format per item: responsibility / cohesion / ownership / files / prerequisites /
unknowns / status (§3), acceptance criteria (§4), validation (§5), contract
(§6). Shared conventions for all items:

- **Required tests:** RSpec specs co-located per Rails convention (`spec/models`,
  `spec/requests`, `spec/system`, `spec/jobs`, `spec/services`).
- **Evidence location:** green CI run on the item's branch + spec files merged.
- **Compatibility:** every item keeps `bin/rails db:migrate`, `bundle exec rspec`,
  and `bundle exec rubocop` green; schema changes only via migrations
  (`strong_migrations` from F-02 onward).
- **Stop conditions:** item stops when its acceptance criteria pass; no drive-by
  refactors, no files outside the allowed set.
- **Rollback condition:** if an item cannot meet its criteria without violating a
  guardrail (§1.4) or an exclusion (§1.2), stop and escalate as a decision.

---

### Epic 1 — Foundation (F)

#### F-01 — Rails application skeleton with local services and runtime

- **Responsibility:** Create the Rails 8.x API+views app (Ruby 3.3+), verify local
  PostgreSQL and Redis system services (installed on the host, not containerized —
  owner decision: run locally without Docker), Sidekiq worker process, health check
  endpoint, and a README covering local setup and execution.
- **Cohesion:** One deliverable: "the app runs locally and a trivial Sidekiq job
  executes." Everything else depends on it.
- **Resulting behavior:** With PostgreSQL and Redis running as local services, the app
  (web + Sidekiq worker) starts and connects to both (plan §22.2 topology, local
  processes instead of containers); `GET /up` returns 200; a smoke job enqueued via
  console is processed.
- **Files:** `Gemfile`, `config/`, `db/` (placeholder), `bin/`, `README.md`,
  `.gitignore`, `.ruby-version`.
- **Excluded:** all domain models, CI, auth.
- **Prerequisites:** none. **Dependents:** everything.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. PostgreSQL and Redis are running as local services (`pg_isready` and
     `redis-cli ping` succeed); README documents how to start them if stopped.
  2. `bin/rails server` boots with no manual steps beyond env/credentials setup
     documented in README; it connects to the local PostgreSQL and Redis.
  3. `GET /up` returns 200 and verifies DB + Redis connectivity.
  4. A smoke job (`app/jobs/smoke_job.rb`) enqueued in console logs "processed" from
     the Sidekiq worker within 10s.
  5. README contains numbered setup steps that match reality.
- **Validation:** `pg_isready` and `redis-cli ping` → success; start server and
  `curl localhost:3000/up` → 200; enqueue smoke job → worker log line appears.
- **Contract:** inputs = none; outputs = running app against local services; side
  effects = databases created in local PostgreSQL; cleanup = `bin/rails db:drop`
  documented; rollback = delete branch.

#### F-02 — Test, lint, security and CI baseline

- **Responsibility:** Configure RSpec + FactoryBot + DatabaseCleaner-equivalent (Rails
  transactional fixtures), RuboCop (rails/rspec cops), `strong_migrations`, `brakeman`,
  `bundler-audit`, and a GitHub Actions workflow running lint + tests + security scans
  on every PR.
- **Cohesion:** The quality gate all 49 other items are validated against.
- **Files:** `spec/`, `.rubocop.yml`, `.github/workflows/ci.yml`, `Gemfile`,
  `spec/rails_helper.rb`, `lib/tasks/`.
- **Prerequisites:** F-01. **Dependents:** everything.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. `bundle exec rspec` runs one trivial passing spec.
  2. `bundle exec rubocop` exits 0 on the codebase.
  3. `bundle exec brakeman` and `bundle exec bundler-audit` exit 0 (no known vulns).
  4. CI workflow runs all four on push/PR and is green.
- **Validation:** run the four commands locally → all exit 0; push to GitHub → CI green.
- **Contract:** outputs = green baseline; prohibited = disabling cops to pass; rollback
  = revert workflow file.

#### F-03 — Authentication (Devise or Rails 8 built-in)

- **Responsibility:** User registration, login, logout, password reset, session
  security (secure cookies, CSRF already default), `User` model.
- **Cohesion:** Identity exists before tenancy; T-01 links users to organizations.
- **Files:** `app/models/user.rb`, Devise/Built-in auth controllers+views,
  `spec/requests/auth*_spec.rb`, migrations.
- **Excluded:** memberships, roles, organizations (T-01).
- **Prerequisites:** F-01, F-02. **Dependents:** T-01, T-02, all controllers.
- **Unknowns:** Devise vs. Rails 8 built-in `has_secure_password` generator — decide at
  implementation start and record; plan §3 allows either. **Status:** ready (decision
  scoped, either satisfies criteria).
- **Acceptance criteria:**
  1. A visitor can register with email+password; password stored hashed (never
     plaintext in DB or logs).
  2. Login with valid credentials succeeds; invalid credentials fail with a generic
     message (no user enumeration).
  3. Logout invalidates the session.
  4. Unauthenticated access to a protected placeholder page redirects to login.
- **Validation:** request specs for register/login/logout/invalid; manual: register →
  logout → login.
- **Contract:** outputs = authenticated session; side effects = users table; rollback =
  migration down.

---

### Epic 2 — Identity and tenancy (T)

#### T-01 — Organization, Membership and roles

- **Responsibility:** `Organization` (name, slug, settings JSONB), `Membership`
  (unique `(organization_id, user_id)`, `role` enum owner/admin/analyst/viewer,
  `status`), org creation flow, role constants shared app-wide.
- **Cohesion:** One data model + one creation flow; roles are meaningless without
  memberships.
- **Files:** `app/models/organization.rb`, `membership.rb`, migrations,
  `spec/models/{organization,membership}_spec.rb`, minimal org create UI/controller.
- **Prerequisites:** F-03. **Dependents:** T-02, T-03, all domain resources.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Creating an organization makes the creator an Owner membership automatically.
  2. Duplicate `(organization_id, user_id)` is rejected at DB level (unique index) and
     model level.
  3. `role` accepts only the four defined values (DB check constraint or enum).
  4. Slug is unique and URL-safe.
- **Validation:** model specs incl. uniqueness and constraint violation; request spec
  for org creation asserting auto-Owner.
- **Contract:** side effects = organizations/memberships rows; rollback = migrations down.

#### T-02 — Tenant context (server-side resolution and scoping)

- **Responsibility:** `Current` attributes (current user, current organization) resolved
  from the authenticated session's memberships only — never from browser-sent
  `organization_id`; a controller concern that loads tenant context and a default scope
  pattern (`organization_id`) for tenant-owned models; explicit org id passed to jobs.
- **Cohesion:** The single mechanism every resource's isolation depends on; must exist
  before the first tenant-owned resource.
- **Files:** `app/models/current.rb`, `app/controllers/concerns/tenant_context.rb`,
  `spec/requests/tenant_context_spec.rb`.
- **Prerequisites:** T-01. **Dependents:** D-01, S-01, R-01, Q-04, all jobs.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Requests with a forged `organization_id` param/cookie/header never change
     `Current.organization`.
  2. A user with memberships in orgs A and B can switch context only via a
     server-validated membership, and the chosen org is reflected in `Current`.
  3. A helper `scoped(model)` returns records filtered by `Current.organization`.
  4. Jobs receive `organization_id` explicitly and re-resolve it server-side.
- **Validation:** request specs incl. forgery attempts (negative); unit spec for the
  concern; job spec asserting re-validation.
- **Contract:** prohibited = trusting any client-sent tenant identifier; rollback = revert concern.

#### T-03 — Pundit policies and member management

- **Responsibility:** Pundit integration, `ApplicationPolicy` with the role matrix of
  plan §6.2 (Owner: all; Admin: manage users/sources/resources; Analyst: model data and
  create reports; Viewer: read shared dashboards/reports), member invite/create UI +
  role change, policy application enforced in `ApplicationController`.
- **Cohesion:** One policy base + one management surface; per-resource policies extend
  this in their own epics.
- **Files:** `app/policies/application_policy.rb`, `app/controllers/memberships_controller.rb`,
  views, `spec/policies/application_policy_spec.rb`, `spec/requests/memberships_spec.rb`.
- **Prerequisites:** T-01, T-02. **Dependents:** every resource policy (D-01, S-01, R-01, R-05).
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Owner/Admin can add a member and change roles; Analyst and Viewer cannot
     (403/redirect, enforced server-side).
  2. A Viewer cannot access any write endpoint (negative request specs).
  3. UI hides/disables unauthorized actions, but every hidden action is also denied
     server-side (policy test proves it).
  4. Only Owner can transfer or remove an Owner membership.
- **Validation:** policy unit specs per role × action matrix; request specs for member
  management incl. negatives.
- **Contract:** outputs = role-gated operations; rollback = revert policies.

#### T-04 — Cross-tenant isolation negative test suite (foundation level)

- **Responsibility:** A reusable shared example / spec harness proving that two
  organizations with identically named resources cannot read, update, delete, or
  reference each other's records; applied to Organization/Membership now and reused by
  D/S/Q/R epics.
- **Cohesion:** One harness, one risk (plan §19.2 case 1–2); reused, not duplicated.
- **Files:** `spec/support/tenant_isolation.rb`, `spec/requests/tenant_isolation_spec.rb`.
- **Prerequisites:** T-03. **Dependents:** D-01, S-01, R-01, R-05 adoption.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. With org A and org B each owning a same-named resource, a member of A gets 404/403
     for B's resource on GET/PATCH/DELETE.
  2. Creating a record referencing another org's parent is rejected (model validation +
     DB constraint where applicable).
  3. The harness is a shared example callable by later resource specs.
- **Validation:** the specs above; run full suite green.
- **Contract:** outputs = reusable isolation harness; rollback = none needed (test-only).

---

### Epic 3 — Data source management (D)

#### D-01 — DataSource model, CRUD API/UI and credential encryption

- **Responsibility:** `DataSource` (organization_id, name, adapter_type, configuration
  JSONB, encrypted credentials, status, last_tested_at, last_synced_at), REST CRUD per
  §15, UI to register/edit/list/delete sources, encryption at rest via Rails encrypted
  attributes, secrets never in responses/logs/serialization.
- **Cohesion:** Model + CRUD + secret handling is one security boundary.
- **Files:** `app/models/data_source.rb`, `data_sources_controller.rb` (+views),
  migration, `spec/models/data_source_spec.rb`, `spec/requests/data_sources_spec.rb`,
  policy `data_source_policy.rb`.
- **Prerequisites:** T-02, T-03, T-04. **Dependents:** D-02..D-07, I-*.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. CRUD works per §15 routes with authorization per role (Admin+ manage; Viewer
     denied).
  2. Credentials ciphertext is stored encrypted; DB dump inspection shows no plaintext;
     JSON responses and logs contain no secrets (spec asserts absence).
  3. `adapter_type` restricted to the five MVP connectors (allowlist).
  4. Tenant isolation shared example (T-04) passes for DataSource.
  5. Deletion revokes the source (cascades documented; no orphan credentials).
- **Validation:** model + request specs; manual check of encrypted column in psql;
  brakeman green.
- **Contract:** inputs = source params; outputs = persisted encrypted source; prohibited
  = plaintext secrets anywhere; rollback = migration down.

#### D-02 — Connector contract and registry

- **Responsibility:** `Connectors::Base` with the six operations of §8.1/§8.2 and a
  `capabilities` hash (incremental_sync, schema_discovery, pagination, read_only); a
  registry resolving `adapter_type` → connector class; contract conformance shared
  example.
- **Cohesion:** The seam all connectors implement; no connector-specific code.
- **Files:** `app/services/connectors/base.rb`, `registry.rb`,
  `spec/services/connectors/base_spec.rb`, `spec/support/connector_contract.rb`.
- **Prerequisites:** D-01. **Dependents:** D-03..D-07, I-04..I-08.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Base raises `NotImplementedError` for unimplemented ops; `capabilities` returns the
     documented hash shape.
  2. Registry returns the right class per adapter_type and raises for unknown types.
  3. Shared example verifies each connector implements the full contract (used by D-03+).
- **Validation:** unit specs; connector contract shared example applied in D-03/D-04/I-06..I-08.
- **Contract:** outputs = contract + registry; prohibited = connector logic leaking
  outside `Connectors::`; rollback = revert files.

#### D-03 — PostgreSQL connector (test_connection, discovery, extract)

- **Responsibility:** `Connectors::Postgresql` implementing the contract against an
  external PostgreSQL: `test_connection`, `discover_schema`, `list_tables`,
  `describe_table`, `extract` (full + cursor-based), `capabilities`; read-only
  connection, TLS when available, statement timeout, row/size limits.
- **Cohesion:** One adapter, fully contract-conformant, testable against a local
  PostgreSQL instance.
- **Files:** `app/services/connectors/postgresql.rb`, `spec/services/connectors/postgresql_spec.rb`,
  local test-database config, Gemfile (`pg`).
- **Prerequisites:** D-02. **Dependents:** D-05, D-06, I-04, I-05.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Contract shared example passes against a real local PostgreSQL.
  2. `test_connection` succeeds with valid creds, fails with a safe error (no
     connection string/token in message or logs) for invalid creds/unreachable host.
  3. `describe_table` returns column names + types; `extract` respects `limit` and
     streams in batches (memory bounded).
  4. Connection is read-only: an attempted write via the connector fails.
  5. Statement timeout configured; a long query is cancelled.
- **Validation:** integration specs against local PG (per plan §19.1); negative
  credential spec asserting secret absence.
- **Contract:** inputs = DataSource configuration + credentials; outputs = schema
  metadata / record batches; side effects = none on source; rollback = revert files.

#### D-04 — MySQL connector

- **Responsibility:** `Connectors::Mysql` with the same contract conformance as D-03.
- **Cohesion:** Second adapter proving the contract generalizes; identical criteria.
- **Files:** `app/services/connectors/mysql.rb`, specs, Gemfile (`mysql2`), local
  MySQL test config.
- **Prerequisites:** D-03 (pattern established). **Dependents:** D-05, D-06, I-04.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:** same five criteria as D-03, against local MySQL.
- **Validation:** integration specs; contract shared example.
- **Contract:** as D-03.

#### D-05 — Test-connection and schema-discovery endpoints + jobs + UI status

- **Responsibility:** `POST /data_sources/:id/test_connection` and
  `POST /data_sources/:id/discover_schema` (§15), `TestDataSourceConnectionJob` and
  `DiscoverDataSourceSchemaJob` on Sidekiq, status/`last_tested_at` updates, safe error
  surfacing to the UI, DataTable rows created from discovery (D-06 consumes them).
- **Cohesion:** The async wiring of connector ops to API/UI; one flow each.
- **Files:** `app/jobs/{test_data_source_connection_job,discover_data_source_schema_job}.rb`,
  controller members, views, `spec/jobs/*`, `spec/requests/data_sources_spec.rb` additions.
- **Prerequisites:** D-03, D-04. **Dependents:** D-06, I-10.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. test_connection updates `last_tested_at`/status; UI shows success or an actionable
     error with no internal SQL/credentials.
  2. discover_schema creates/refreshes DataTable records with `columns_metadata`.
  3. Jobs re-validate tenant access server-side (T-02 rule) before running.
  4. Concurrent duplicate discovery for the same source is prevented or idempotent.
- **Validation:** job specs (with fake connector + real local PG), request specs,
  manual UI check.
- **Contract:** inputs = source id; outputs = status + DataTable rows; rollback = revert.

#### D-06 — Schema browsing UI with table selection

- **Responsibility:** UI page per data source listing discovered tables/columns
  (DataTable records), letting an Admin/Analyst mark tables
  `selected_for_ingestion` and set display names; persistence of selection.
- **Cohesion:** The user-facing half of discovery; selection is the handoff to ingestion.
- **Files:** `app/views/data_sources/`, `data_tables_controller.rb` (nested),
  `spec/requests/data_tables_spec.rb`, system spec.
- **Prerequisites:** D-05. **Dependents:** I-01.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Tables and columns render from `columns_metadata`.
  2. Selection toggles persist (`selected_for_ingestion`) and are role-gated
     (Analyst/Admin).
  3. Cross-tenant access to another org's DataTable returns 404 (T-04 harness).
- **Validation:** request specs + one Capybara system spec for select-and-save.
- **Contract:** outputs = selection state; rollback = revert views/controller.

#### D-07 — Connector network security guards (SSRF, limits, TLS)

- **Responsibility:** Shared connection-guard layer for all connectors: host/port
  validation, blocking loopback/link-local/private ranges unless admin-allowlisted,
  cloud metadata endpoints blocked, TLS verification never disabled, connect/read
  timeouts, response size and row caps, no tokens/connection strings in logs.
- **Cohesion:** One cross-connector security control; belongs to the connectors epic,
  not to each adapter.
- **Files:** `app/services/connectors/connection_guard.rb`, specs, admin allowlist
  setting on Organization settings.
- **Prerequisites:** D-02. **Dependents:** hardening of I-06..I-08.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Connection to `127.0.0.1`, `169.254.169.254`, `10.x/172.16.x/192.168.x` targets is
     refused unless explicitly allowlisted for the org.
  2. TLS verification failure aborts the connection; disabling verification is not
     possible via configuration.
  3. Timeouts and size/row caps are enforced (spec with a slow/large fake endpoint).
  4. Log redaction proven by spec (no secret substrings in logs).
- **Validation:** unit + integration specs with a local fake HTTP/DB endpoint.
- **Contract:** outputs = guarded connections; prohibited = bypass flags; rollback = revert.

---

### Epic 4 — Ingestion (I)

#### I-01 — Per-table sync strategy configuration

- **Responsibility:** For each selected DataTable: choose `full_refresh` or
  `incremental`, configure cursor/updated_at column (validated to exist in
  `columns_metadata`), primary key metadata, and store in `sync_configuration`.
- **Cohesion:** Configuration contract consumed by the pipeline; no execution yet.
- **Files:** `app/models/data_table.rb` additions, `sync_configurations` controller
  members/views, specs.
- **Prerequisites:** D-06. **Dependents:** I-02, I-04, I-05.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Incremental requires a valid cursor column present in metadata; invalid config is
     rejected with a clear error.
  2. Full refresh requires no cursor; both strategies persist and render in UI.
  3. Role-gated (Analyst/Admin); tenant-isolated.
- **Validation:** model/request specs incl. invalid cursor rejection.
- **Contract:** outputs = validated sync config; rollback = revert.

#### I-02 — SyncJob and IngestionBatch models with locking

- **Responsibility:** `SyncJob` and `IngestionBatch` models (plan §7.2 fields), status
  state machine (pending→running→succeeded/failed/cancelled), counters
  (read/written/rejected), uniqueness/lock preventing incompatible concurrent syncs of
  the same table, `error_summary`/`error_details` without secrets.
- **Cohesion:** The audit/coordination backbone of ingestion; jobs in I-04+ depend on it.
- **Files:** `app/models/{sync_job,ingestion_batch}.rb`, migrations,
  `spec/models/{sync_job,ingestion_batch}_spec.rb`.
- **Prerequisites:** D-01, I-01. **Dependents:** I-03, I-04, I-05, I-09, I-10.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. A second sync of the same table while one is running is rejected (DB-level
     advisory lock or unique partial index on running status).
  2. State transitions are enforced (invalid transitions raise).
  3. Counters and timestamps update; `completed_at` set only on terminal states.
  4. Error fields never contain credentials (spec).
- **Validation:** model specs incl. concurrency test (two threads, one wins).
- **Contract:** outputs = job/batch lifecycle records; rollback = migrations down.

#### I-03 — Raw/staging/analytics storage layer and atomic batch publisher

- **Responsibility:** Naming and creation conventions for the three logical layers
  (plan §5.1) inside the analytics PostgreSQL: raw tables keyed by source+batch,
  staging tables with typed columns, analytics tables per dataset; a
  `Ingestion::BatchPublisher` that swaps a validated staging batch into analytics
  atomically and never publishes a failed/partial batch.
- **Cohesion:** The storage contract between ingestion and the Query Engine; one
  publisher owns publication atomicity.
- **Files:** `app/services/ingestion/{schema_manager,batch_publisher}.rb`, specs,
  migration conventions doc in README section.
- **Prerequisites:** I-02. **Dependents:** I-04, I-05, S-04, Q-04.
- **Unknowns:** **Decision (plan §25.2 #1):** analytics data in the same PostgreSQL
  instance as metadata for the MVP (separate schemas), separate instance in production
  later. Default: same instance, separate schema. **Status:** ready with recorded
  default; confirm before H-06.
- **Acceptance criteria:**
  1. Raw rows carry `data_source_id`, `ingestion_batch_id`, extracted-at timestamp.
  2. Staging enforces typed columns; type-invalid rows are counted as rejected, not
     written.
  3. Publisher swap is atomic: a concurrent reader sees either the old or the new
     analytics table content, never a partial batch (integration spec with concurrent
     reader).
  4. A failed validation leaves the previous analytics table untouched.
- **Validation:** integration specs incl. failure-injection and concurrent-reader test.
- **Contract:** side effects = tables in analytics schema; cleanup = dropped temp
  staging tables after publish; rollback = revert services.

#### I-04 — Full-refresh ingestion pipeline (PostgreSQL source, end to end)

- **Responsibility:** `SyncDataSourceJob` + `IngestDataTableJob` +
  `NormalizeIngestionBatchJob` executing: extract (D-03) → raw → staging → validate →
  publish (I-03) → update DataTable/analytics state → invalidate affected query cache
  (Q-05 hook, no-op until Q-05 exists) → record metrics; idempotent on retry.
- **Cohesion:** One vertical: full refresh for DB sources, the plan §9.1 flow minus
  incremental.
- **Files:** `app/jobs/{sync_data_source_job,ingest_data_table_job,normalize_ingestion_batch_job}.rb`,
  `app/services/ingestion/{orchestrator,importer}.rb`, `spec/jobs/*`,
  `spec/services/ingestion/*`.
- **Prerequisites:** I-02, I-03, D-05. **Dependents:** I-05, I-06..I-08 (pipeline shape),
  S-04.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Syncing a local PG table twice produces identical analytics content (no
     duplicates) — idempotency proven.
  2. Counters (read/written/rejected) match the source row count on a clean run.
  3. A mid-pipeline failure (injected) marks the batch failed, leaves previous
     analytics intact, and a retry completes successfully.
  4. `last_synced_at` updates on the source; sync history is queryable.
- **Validation:** job integration specs against local PG; failure-injection spec.
- **Contract:** inputs = selected DataTable + strategy; outputs = published analytics
  table + batch records; cleanup = staging temp tables; rollback = revert jobs.

#### I-05 — Incremental sync with cursor (PostgreSQL source)

- **Responsibility:** Cursor-based incremental extraction for tables configured
  incremental (I-01): read rows with cursor > last checkpoint, store `source_cursor`
  on the batch, advance only on successful publish, repeated cursor safe.
- **Cohesion:** One strategy on top of the I-04 pipeline; isolated from full refresh.
- **Files:** `Ingestion::Synchronizer` additions, job param handling, specs.
- **Prerequisites:** I-04. **Dependents:** I-08 (REST incremental later).
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. First incremental run ingests all rows; second run ingests only new/updated rows
     (verified by counters and content diff).
  2. A failed run does not advance the cursor; retry re-reads the same window without
     duplicating published rows (upsert/dedup by primary key).
  3. Re-running with the same cursor is safe (plan §19.2 case 7).
- **Validation:** integration specs with a mutable local PG table.
- **Contract:** outputs = advanced checkpoint; rollback = revert.

#### I-06 — CSV connector and manual upload ingestion

- **Responsibility:** `Connectors::Csv` (contract-conformant where applicable) + upload
  flow: validate real MIME/extension, size and row limits, process in a background job
  (never in-request), type inference for staging, temporary file cleanup, no formula
  evaluation.
- **Cohesion:** File source end to end: upload → validate → ingest via I-04 pipeline.
- **Files:** `app/services/connectors/csv.rb`, uploads controller + views, job, specs,
  Gemfile (`csv` stdlib).
- **Prerequisites:** I-04, D-07. **Dependents:** I-07 (same pattern), I-10.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. A valid CSV ingests; columns typed; header row respected.
  2. Oversized file, wrong MIME (executable renamed .csv), and >row-limit files are
     rejected with safe errors before processing.
  3. Processing happens in a job; the request returns promptly; temp files are deleted
     after the batch (spec asserts cleanup).
  4. Re-uploading the same file does not duplicate analytics rows (idempotency via
     batch publish).
- **Validation:** request + job specs incl. malicious-file negatives; system spec for
  upload flow.
- **Contract:** inputs = uploaded file; outputs = analytics table; side effects = temp
  storage (cleaned); rollback = revert.

#### I-07 — XLSX connector

- **Responsibility:** `Connectors::Xlsx` using `roo` (or a recorded maintained
  alternative): sheet selection, header mapping, typed extraction into the same
  pipeline as I-06; same upload validation rules; no macro/formula execution.
- **Cohesion:** Second file format; identical pipeline, isolated parser.
- **Files:** `app/services/connectors/xlsx.rb`, specs, Gemfile (`roo`).
- **Prerequisites:** I-06. **Dependents:** I-10.
- **Unknowns:** **Decision:** `roo` vs. alternative — record choice + justification at
  implementation. **Status:** ready.
- **Acceptance criteria:** criteria 1–4 of I-06 with an XLSX fixture (multi-sheet,
  typed cells); formulas are read as values, never executed; macros ignored.
- **Validation:** job specs with fixture files incl. a formula-bearing file.
- **Contract:** as I-06.

#### I-08 — REST API connector with pagination and auth configuration

- **Responsibility:** `Connectors::RestApi`: configurable base URL, auth (API key
  header and Bearer token for MVP), pagination strategies (page-based and
  cursor/next-link), `updated_at`/cursor incremental where the API supports it,
  rate-limit handling (respect 429 + backoff), response size caps; extraction into the
  I-04 pipeline.
- **Cohesion:** The generic API source; one connector, parameterized — not per-API code.
- **Files:** `app/services/connectors/rest_api.rb`, specs with a stub HTTP server,
  configuration UI fields on DataSource.
- **Prerequisites:** I-04, D-07. **Dependents:** I-10.
- **Unknowns:** **Decision (plan §25.2 #4):** MVP supports API key + Bearer; OAuth2 is
  out of MVP scope. Confirm with owner. **Status:** ready with recorded default.
- **Acceptance criteria:**
  1. Full pagination walk completes against a stub API with 3 pages; counters match.
  2. 429 responses trigger backoff and retry within job limits; persistent 429 fails
     the batch terminally (I-09).
  3. Auth credentials are encrypted (D-01) and never logged (spec).
  4. Incremental run with `updated_at` cursor fetches only newer records (stub).
  5. SSRF guard (D-07) applies to configured base URLs.
- **Validation:** integration specs against a local stub API (WebMock or Rack app).
- **Contract:** inputs = API config + credentials; outputs = analytics rows; rollback = revert.

#### I-09 — Reliability: retries, backoff, dead-letter, cancellation

- **Responsibility:** Cross-cutting job reliability on the ingestion pipeline:
  Sidekiq retry with exponential backoff and max attempts, terminal dead-letter status
  after repeated failures, safe cancellation (cooperative checks between batches),
  per-batch error recording, duplicate-job protection (idempotency key per sync
  request where applicable).
- **Cohesion:** One reliability policy applied to all ingestion jobs; not per-job code.
- **Files:** `app/jobs/concerns/ingestion_reliable.rb`, Sidekiq config, specs,
  `spec/jobs/reliability_spec.rb`.
- **Prerequisites:** I-04. **Dependents:** I-10 (status display).
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. A failing extraction retries with backoff and reaches terminal `failed` after the
     configured max attempts (spec with stubbed failures).
  2. Cancellation between batches stops the job without corrupting published data
     (previous analytics intact).
  3. Duplicate enqueue of the same sync while running is a no-op (I-02 lock).
  4. Every terminal failure is visible in sync history with a safe error summary.
- **Validation:** job specs incl. cancellation and duplicate-enqueue tests.
- **Contract:** outputs = reliable job lifecycle; rollback = revert concern.

#### I-10 — Sync operations UI: trigger, history, monitoring

- **Responsibility:** UI to trigger a sync for a source/table, list `sync_jobs` with
  status/counters/duration (`GET /data_sources/:id/sync_jobs`), show batch error
  details safely, and display `last_synced_at`; role-gated.
- **Cohesion:** The operator surface for everything in Epic 4; read-mostly.
- **Files:** views + controller members, `spec/requests/sync_jobs_spec.rb`, system spec.
- **Prerequisites:** I-04, I-09. **Dependents:** none (terminal for epic).
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Triggering a sync from the UI runs the pipeline and reflects live status.
  2. History lists jobs with counters and safe errors; no secrets rendered.
  3. Viewer role cannot trigger syncs (negative).
- **Validation:** request specs + system spec (trigger → success visible).
- **Contract:** outputs = operator visibility; rollback = revert views.

---

### Epic 5 — Semantic modeling (S)

#### S-01 — Dataset and DatasetVersion with versioning on change

- **Responsibility:** `Dataset` (definition JSONB, materialization_strategy,
  refresh_interval, status, current_version) and `DatasetVersion`
  (definition_snapshot, schema_snapshot, created_by); every definition change creates a
  new version; datasets are built on top of ingested analytics tables.
- **Cohesion:** The versioned modeling unit; versions are the reproducibility contract.
- **Files:** `app/models/{dataset,dataset_version}.rb`, migrations, controller + minimal
  CRUD per §15, policies, specs.
- **Prerequisites:** I-03/I-04 (analytics tables exist), T-04. **Dependents:** S-02..S-04, Q-*, R-01.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Creating a dataset records version 1 with a definition snapshot.
  2. Any definition change bumps `current_version` and appends a new immutable
     `DatasetVersion` (old versions unchanged).
  3. A dataset cannot reference an analytics table outside its organization (validation
     + T-04 harness).
  4. CRUD per §15 with role gating (Analyst+ create/edit; Viewer read if shared —
     sharing comes with dashboards; Viewer denied here).
- **Validation:** model + request specs incl. version immutability and cross-tenant negatives.
- **Contract:** outputs = versioned datasets; rollback = migrations down.

#### S-02 — Dimensions and metrics with controlled aggregations

- **Responsibility:** `Dimension` (field_name, data_type, filterable/groupable flags,
  display_format, position) and `Metric` (field_name, aggregation from the §10.3
  allowlist, optional validated expression, format); validation that fields exist in
  the dataset's schema snapshot and types are compatible; inactive metrics excluded.
- **Cohesion:** The semantic vocabulary; one validation rule set for both.
- **Files:** `app/models/{dimension,metric}.rb`, `app/services/data_modeling/schema_validator.rb`,
  migrations, specs, controller members.
- **Prerequisites:** S-01. **Dependents:** S-03, Q-02, R-02.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Only the six aggregations are accepted; others rejected with a stable error code.
  2. A dimension/metric referencing a nonexistent field or incompatible type is
     rejected (plan §18.4).
  3. Metric expressions (if provided) are validated against the controlled DSL —
     arbitrary SQL strings are rejected (spec with injection attempt).
  4. Deactivation (`is_active=false`) hides a metric from new queries without deleting
     history.
- **Validation:** model + validator unit specs incl. injection negatives.
- **Contract:** outputs = validated semantic fields; rollback = migrations down.

#### S-03 — Dataset relationships with validation

- **Responsibility:** `DatasetRelationship` (type, source/target keys, cardinality,
  status) with validation: same organization, existing key fields, cardinality
  allowlist, cycle/ambiguity checks sufficient to prevent row explosion in planned
  joins (documented rule), no self-referential invalid graphs.
- **Cohesion:** The join contract the Query Engine will enforce; validation belongs to
  modeling, execution to Q-02.
- **Files:** `app/models/dataset_relationship.rb`, `app/services/data_modeling/relationship_resolver.rb`,
  migration, specs.
- **Prerequisites:** S-02. **Dependents:** Q-02.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Cross-tenant relationship creation is rejected.
  2. Keys must exist and be type-compatible on both datasets.
  3. Cardinality restricted to allowlist (many_to_one, one_to_many, one_to_one).
  4. A relationship that would fan out rows for the documented join pattern is
     rejected or flagged per the recorded rule (spec documents the chosen rule).
- **Validation:** model + resolver specs incl. negatives from plan §7.3.
- **Contract:** outputs = validated relationships; rollback = migration down.

#### S-04 — Dataset materialization

- **Responsibility:** `MaterializeDatasetJob` / `RefreshDatasetJob`: build/refresh the
  analytics table for a dataset from its definition (source tables, selected fields,
  joins per S-03), typed columns, refresh interval honored via Sidekiq schedule,
  publish via I-03 atomic swap, record materialization events.
- **Cohesion:** Turns definitions into queryable typed tables; the bridge modeling →
  Query Engine.
- **Files:** `app/jobs/{materialize_dataset_job,refresh_dataset_job}.rb`,
  `app/services/data_modeling/dataset_builder.rb`, specs, schedule config.
- **Prerequisites:** S-03, I-03. **Dependents:** Q-04, R-01.
- **Unknowns:** **Decision:** MVP materialization strategies = "view-over-analytics"
  (live query) vs. "materialized table". Default: materialized table on dataset save +
  scheduled refresh if `refresh_interval` set. Record decision. **Status:** ready with
  recorded default.
- **Acceptance criteria:**
  1. Materializing a dataset over local source data produces a typed analytics
     table matching the definition (columns, types).
  2. Re-materialization replaces content atomically (I-03 criteria still hold).
  3. A definition change marks the dataset stale and requires re-materialization
     before queries use new fields (status reflected).
  4. Scheduled refresh executes when `refresh_interval` is set (spec with fake clock).
- **Validation:** job integration specs; failure-injection (source table dropped →
  batch failed, previous table intact — plan §19.2 case 5).
- **Contract:** side effects = analytics tables; cleanup = orphaned tables dropped;
  rollback = revert.

#### S-05 — Modeling UI and dataset preview/validate endpoints

- **Responsibility:** UI to create/edit a dataset from ingested tables, define
  dimensions/metrics/relationships, run `POST /datasets/:id/preview` (sample rows) and
  `POST /datasets/:id/validate` (schema/field validation results) per §15.
- **Cohesion:** The analyst-facing surface of Epic 5; preview/validate reuse S-02/S-04
  services.
- **Files:** views + controllers, `spec/requests/datasets_spec.rb` additions, system spec.
- **Prerequisites:** S-04. **Dependents:** R-02 (builder reuses preview).
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. An analyst can create a dataset with dims/metrics via UI and see validation
     results (valid + error cases rendered safely).
  2. Preview returns sample rows from the materialized table, tenant-scoped.
  3. Viewer cannot create/edit datasets (negative).
- **Validation:** request specs + system spec (create → validate → preview).
- **Contract:** outputs = modeled dataset; rollback = revert views.

---

### Epic 6 — Query Engine (Q)

#### Q-01 — Query DSL definition and validator

- **Responsibility:** The structured query definition (plan §11.2 shape) as a
  validated Ruby object/JSON schema: dataset, dimensions[], metrics[], filters[],
  sort[], limit; validator enforcing allowlists — known dataset, known fields,
  operators from §11.3 only, payload size limits, max filters/sort entries; rejects
  unknown tables/columns/functions/operators.
- **Cohesion:** The input contract of the engine; validation precedes any resolution.
- **Files:** `app/services/query_engine/{definition,validator}.rb`, specs.
- **Prerequisites:** S-02. **Dependents:** Q-02..Q-06, R-01.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. A valid §11.2-style definition passes validation.
  2. Each of: unknown field, unknown dataset, non-allowlisted operator, oversized
     payload, wrong types — is rejected with a stable error code (spec matrix).
  3. Malicious strings (SQL fragments in field/operator/value positions) are treated as
     unknown identifiers/values, never executed (injection spec).
- **Validation:** unit spec matrix; fuzz-ish spec with hostile payloads.
- **Contract:** inputs = query definition JSON; outputs = validated definition or
  structured error; rollback = revert.

#### Q-02 — Resolvers: dataset, dimension, metric, relationships/join planning

- **Responsibility:** Resolve a validated definition against semantic metadata:
  dataset + version, dimension/metric → physical columns and aggregations, relationship
  graph → a join plan limited to validated relationships (S-03), with join-depth and
  join-count limits; ambiguous or unauthorized joins rejected.
- **Cohesion:** The metadata-resolution half of the engine, pure and unit-testable.
- **Files:** `app/services/query_engine/{dataset_resolver,metric_resolver,dimension_resolver,relationship_resolver}.rb`,
  specs.
- **Prerequisites:** Q-01, S-03. **Dependents:** Q-03.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Definition over the plan §10.1 example dataset resolves to expected physical
     columns/aggregations.
  2. A join plan is produced only along validated relationships; depth/count limits
     enforced; an unrelatable dataset pair is rejected.
  3. Field-level permission check hook exists (dataset/field authorization enforced in
     Q-04 execution path).
- **Validation:** unit specs with fixture metadata; limit-boundary specs.
- **Contract:** outputs = resolved query plan; rollback = revert.

#### Q-03 — Filter builder and parameterized SQL builder

- **Responsibility:** Translate filters (§11.3 operators, with `contains` escaping) and
  the resolved plan into parameterized SQL against the analytics schema: bound values
  only, identifiers quoted from metadata (never from client), no `SELECT *`, no
  DDL/DML possible, sort/limit applied, GROUP BY per dimensions.
- **Cohesion:** The SQL-generation half; the security-critical seam.
- **Files:** `app/services/query_engine/{filter_builder,sql_builder}.rb`, specs.
- **Prerequisites:** Q-02. **Dependents:** Q-04.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Generated SQL for the §11.2 example is parameterized (values as binds) and matches
     expected shape (dimensions grouped, metric aggregated, filter applied, sort/limit).
  2. Every §11.3 operator generates correct, escaped SQL (spec per operator, incl.
     `contains` with quote/wildcard escaping and `in`/`between` lists).
  3. No identifier in the SQL originates from client input (spec asserts identifiers
     resolve to metadata names).
  4. Builder output is read-only by construction (no mutation keywords can appear —
     spec).
- **Validation:** unit specs per operator; SQL snapshot specs.
- **Contract:** outputs = SQL + binds; prohibited = string interpolation of values;
  rollback = revert.

#### Q-04 — Executor: limits, timeout, result formatting, execution recording

- **Responsibility:** `Executor` runs the built SQL on the analytics connection with:
  statement timeout, max row limit, read-only role, result normalization (typed,
  columnar JSON), `QueryExecution` recording (status, duration_ms, rows_returned,
  error_code, user, dataset, report nullable), field/dataset authorization enforced
  before execution, safe error messages (no SQL internals to end users).
- **Cohesion:** The execution boundary; one place where limits and auditing live.
- **Files:** `app/services/query_engine/{executor,result_formatter}.rb`,
  `app/models/query_execution.rb`, migration, specs.
- **Prerequisites:** Q-03. **Dependents:** Q-05, Q-06, R-01, R-03.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Query against local analytics data returns normalized typed results.
  2. A query exceeding the timeout is cancelled and recorded as failed with a safe
     message; row limit truncates and is flagged in metadata.
  3. Every execution (success/failure) creates a `QueryExecution` row with correct
     fields; no credentials/sensitive payloads in `metadata`.
  4. A user lacking dataset permission gets an authorization error before execution
     (negative spec).
  5. Write attempts are impossible (read-only connection).
- **Validation:** integration specs against local PG incl. timeout (long query)
  and authorization negatives.
- **Contract:** outputs = normalized results + execution record; rollback = revert.

#### Q-05 — Query cache with tenant-scoped keys and invalidation

- **Responsibility:** `CacheManager`: cache normalized results keyed by organization,
  dataset+version, normalized definition, relevant permission context, and
  data/materialization version; TTL configurable per query type; invalidation on
  dataset update and on materialization publish (I-04/S-04 hook); no cross-tenant key
  collision.
- **Cohesion:** One cache policy + one invalidation path.
- **Files:** `app/services/query_engine/cache_manager.rb`, specs, Redis config.
- **Prerequisites:** Q-04. **Dependents:** R-01/R-06 latency.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Identical queries from different organizations never share a cache entry (spec
     with same-named datasets in two orgs — plan §19.2 case 1).
  2. Second identical query within TTL is a cache hit (`cache_hit=true` recorded).
  3. Publishing a new materialization or updating a dataset invalidates affected
     entries (integration spec).
  4. Permission-context change (role/membership) affects the key (no stale elevated
     results).
- **Validation:** integration specs incl. invalidation and cross-tenant collision.
- **Contract:** side effects = Redis entries; rollback = revert (engine works uncached).

#### Q-06 — Query API endpoints for the UI

- **Responsibility:** Internal JSON endpoints executing queries for the report builder
  and dashboards: dataset-scoped run/preview endpoint per §15 conventions
  (authorization, strong params, consistent errors, pagination where applicable,
  payload limits); used by R-02/R-06.
- **Cohesion:** The HTTP boundary of the engine; no engine logic in controllers.
- **Files:** `app/controllers/queries_controller.rb` (or datasets/queries nesting),
  routes, `spec/requests/queries_spec.rb`.
- **Prerequisites:** Q-04, Q-05. **Dependents:** R-02, R-06.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. POST with a valid definition returns normalized results JSON; invalid returns a
     stable error code + safe message.
  2. Authorization per role and tenant enforced (negative matrix from T-04 harness).
  3. Payload limit enforced (413 on oversized).
  4. Rate limiting hook present (full limits in H-03).
- **Validation:** request specs incl. negatives; manual curl check.
- **Contract:** outputs = results JSON; rollback = revert.

---

### Epic 7 — Reports and dashboards (R)

#### R-01 — Report model, CRUD and run endpoint

- **Responsibility:** `Report` (dataset_id + version, query_definition JSONB,
  visualization_type, visualization_options, status, created_by/updated_by), CRUD per
  §15, `POST /reports/:id/run` executing via Q-06 engine path and recording
  `query_executions` with `report_id`; reports runnable independently of dashboards.
- **Cohesion:** The persisted, executable analysis unit.
- **Files:** `app/models/report.rb`, `reports_controller.rb`, policy, migration, specs.
- **Prerequisites:** Q-06, S-01. **Dependents:** R-02..R-04, R-05, R-08.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. CRUD with role gating (Analyst+ create/edit; Viewer read) and tenant isolation
     (T-04 harness).
  2. `query_definition` validated against Q-01 on save; invalid definitions rejected.
  3. Run executes and returns normalized results; execution recorded with report_id.
  4. A report referencing a dataset of another org cannot be created (validation + DB
     constraint where feasible).
- **Validation:** model + request specs incl. negatives; run integration spec.
- **Contract:** outputs = persisted executable report; rollback = migration down.

#### R-02 — Report Builder UI (dataset/dimensions/metrics/filters/sort/limit + preview)

- **Responsibility:** Hotwire/Stimulus builder: select dataset, choose dimensions and
  metrics (from S-02 metadata), add filters (§11.3 operators), sort and limit, live
  preview via Q-06, save/update the report. No SQL input anywhere.
- **Cohesion:** The business-user authoring flow end to end.
- **Files:** `app/views/reports/`, `app/javascript/controllers/report_builder_controller.js`,
  system specs.
- **Prerequisites:** R-01, S-05, Q-06. **Dependents:** R-03 (visualization picker).
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. A user can build and save a report over the §10.1 example dataset without writing
     SQL (system test).
  2. Preview shows results for the current definition; errors render as actionable
     messages (no SQL internals).
  3. Only fields/metrics of the selected dataset are offered; cross-dataset selection
     impossible.
  4. Editing re-validates and re-runs preview; save bumps `updated_by`.
- **Validation:** system specs (Capybara) for the full build-save-edit flow + error case.
- **Contract:** outputs = saved report; rollback = revert views/JS.

#### R-03 — ECharts integration layer: table and KPI visualizations

- **Responsibility:** `Visualization::ChartDataBuilder` translating normalized Query
  Engine results into ECharts option JSON (decoupled from SQL); Stimulus
  `chart_controller` rendering; implement **table** and **KPI/single value** first
  with titles, formats and legends per §12.1 step 7.
- **Cohesion:** The translation layer + the two simplest visual types.
- **Files:** `app/services/visualization/chart_data_builder.rb`,
  `app/javascript/controllers/chart_controller.js`, views, specs (service unit specs +
  system render check).
- **Prerequisites:** R-01. **Dependents:** R-04.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Table report renders rows/columns from normalized results (system spec).
  2. KPI renders a single formatted value (number/date formats per metric format).
  3. Chart options are generated by the service layer; JS receives option JSON only
     (no result-to-chart logic in JS).
  4. Empty results render a defined empty state (not a broken chart).
- **Validation:** unit specs for option generation; system specs for rendering.
- **Contract:** outputs = rendered visuals; rollback = revert.

#### R-04 — Bar, line, pie/donut and area charts

- **Responsibility:** Extend `ChartDataBuilder` + visualization picker with bar, line,
  pie/donut and area types (§12.2), including axis/legend/series options from
  `visualization_options`; no other ECharts types in MVP.
- **Cohesion:** One batch of chart-type translations over the R-03 layer.
- **Files:** `chart_data_builder.rb` additions, picker UI, specs.
- **Prerequisites:** R-03. **Dependents:** R-06 (widgets render any type).
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Each of the four types renders from a fixture result set (system specs).
  2. Type switching preserves the query definition; only visualization changes.
  3. Invalid option combinations are rejected at save (validation).
- **Validation:** unit + system specs per type.
- **Contract:** outputs = four chart types; rollback = revert.

#### R-05 — Dashboard, DashboardWidget models and layout validation

- **Responsibility:** `Dashboard` (layout JSONB, filters_configuration, visibility,
  created_by/updated_by) and `DashboardWidget` (report_id, position, width, height,
  visualization_overrides); backend schema validation of layout (§13.2 shape: columns,
  widget grid coords/bounds); widget identity = real records (no arbitrary IDs for
  authorization); CRUD + duplicate endpoint per §15.
- **Cohesion:** The dashboard data model + layout contract; UI comes in R-06.
- **Files:** `app/models/{dashboard,dashboard_widget}.rb`, migrations,
  `dashboards_controller.rb`, policy, specs.
- **Prerequisites:** R-01. **Dependents:** R-06, R-07.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Layout JSONB validated server-side: coords within columns, positive sizes, no
     overlapping required-but-invalid shapes per recorded rule; invalid layouts
     rejected with stable errors.
  2. Widgets must reference reports of the same organization (validation + DB
     composite-FK/constraint where feasible — plan §6.3).
  3. CRUD + `POST /dashboards/:id/duplicate` work with role gating and tenant isolation.
  4. A revoked/deleted report referenced by a widget renders a defined placeholder, not
     an error page (plan §19.2 case 13).
- **Validation:** model + request specs incl. invalid layout and cross-tenant negatives.
- **Contract:** outputs = validated dashboards; rollback = migrations down.

#### R-06 — Dashboard Builder UI: widgets, reorder, resize, read mode

- **Responsibility:** Dashboard builder UI: add existing reports as widgets, drag to
  reorder, resize, persist layout via R-05 validation, and a read/view mode for
  Viewers rendering each widget through its report's query path with per-widget
  permission checks.
- **Cohesion:** The composition surface; persistence already validated in R-05.
- **Files:** `app/views/dashboards/`, `app/javascript/controllers/dashboard_builder_controller.js`,
  system specs.
- **Prerequisites:** R-05, R-04. **Dependents:** R-07.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. An analyst can create a dashboard, add two reports as widgets, move and resize
     them, and the layout persists after reload (system test).
  2. Read mode renders widgets for a Viewer; a widget whose report the Viewer may not
     see is hidden/denied per policy (negative system/request spec).
  3. Widget queries execute through the engine with limits (no unbounded queries).
- **Validation:** system specs for build + persistence; request specs for permission
  negatives.
- **Contract:** outputs = interactive dashboards; rollback = revert views/JS.

#### R-07 — Global dashboard filters with explicit field mapping

- **Responsibility:** Dashboard-level filters with an explicit mapping from each global
  filter field to compatible dimensions of each widget's dataset (§13.3): no
  name-matching assumption; unmapped widgets are unaffected and the mapping is
  validated at save; filters applied via the engine's filter path.
- **Cohesion:** One cross-widget contract; isolated from layout concerns.
- **Files:** `filters_configuration` handling in models/controllers, filter UI +
  `filter_controller.js`, specs.
- **Prerequisites:** R-06. **Dependents:** none (terminal for epic).
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. A mapped filter narrows only mapped widgets; unmapped widgets unchanged (system
     spec with two datasets).
  2. Two same-named fields in different datasets are NOT auto-mapped (negative spec —
     plan §19.2 warning).
  3. Invalid mapping (non-dimension, type-incompatible) rejected at save.
  4. Filter values go through Q-01 validation (no injection path).
- **Validation:** system + request specs incl. the same-name negative.
- **Contract:** outputs = working global filters; rollback = revert.

#### R-08 — CSV export of reports with injection protection

- **Responsibility:** `POST /reports/:id/export` + `ExportReportJob`: generate CSV from
  the report's query results (row limit honored), sanitize values to prevent CSV
  formula injection (prefix `'` for leading `=+-@` etc.), stream download, record the
  export in audit events (H-01 hook).
- **Cohesion:** The single MVP export format (PDF/XLSX are Fase 2).
- **Files:** `app/jobs/export_report_job.rb`, exports controller, specs.
- **Prerequisites:** R-01. **Dependents:** H-01 (audit hook).
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Export downloads a CSV matching the report results within the row limit.
  2. A value like `=cmd()` is neutralized in the output (spec with hostile fixture).
  3. Export is role-gated and tenant-isolated; large exports run in a job with size
     caps.
- **Validation:** request + job specs incl. injection fixture.
- **Contract:** outputs = CSV file; side effects = temp file (cleaned); rollback = revert.

---

### Epic 8 — Hardening and release (H)

#### H-01 — Audit events

- **Responsibility:** `AuditEvent` model + recording service; audit creation/update/
  deletion of data sources, credential changes, datasets, metrics, permissions/
  memberships, dashboards, and exports (§7.5, §21.1); tenant-scoped, no sensitive
  payloads in `metadata`.
- **Cohesion:** One cross-cutting audit mechanism applied at defined action points.
- **Files:** `app/models/audit_event.rb`, `app/services/audit/recorder.rb`, hooks in
  controllers/services, migration, specs.
- **Prerequisites:** any audited action exists (D-01+). **Dependents:** H-04 evidence.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Each listed action writes an audit event with org, user, action, resource,
     metadata.
  2. Metadata never contains credentials or raw query results (spec).
  3. Audit writes do not break the primary action on failure (best-effort with logged
     error, recorded rule).
- **Validation:** request specs asserting audit rows for representative actions.
- **Contract:** outputs = audit trail; rollback = revert hooks.

#### H-02 — Observability: structured logs, correlation IDs, error tracking

- **Responsibility:** Structured JSON logging with a correlation ID per request and per
  job (propagated through Sidekiq), log redaction of secrets, error-tracking
  integration (plan §3 "error platform" — choose a self-hostable/simple option),
  operational metrics listed in §21.2 emitted where cheap (sync duration, failure
  rate, query duration, cache hit ratio, Sidekiq queue depth).
- **Cohesion:** One observability baseline; no per-feature logging logic.
- **Files:** `config/initializers/logging.rb`, correlation middleware, Sidekiq
  middleware, error-tracker initializer, specs.
- **Prerequisites:** F-01. **Dependents:** H-06 operations.
- **Unknowns:** **Decision:** which error-tracking platform (Sentry self-hosted vs.
  alternative) — owner input; default: none-blocking, adapter behind an interface.
  **Status:** ready with recorded default.
- **Acceptance criteria:**
  1. A request and its spawned jobs share one correlation ID (integration spec).
  2. Seeded secrets (credential fields) never appear in logs (redaction spec).
  3. Unhandled exceptions are reported to the error tracker in a test harness.
  4. §21.2 metrics are emitted for sync and query paths (spec asserts presence).
- **Validation:** integration specs + manual log inspection.
- **Contract:** outputs = observable operations; rollback = revert initializers.

#### H-03 — Rate limiting and payload limits

- **Responsibility:** `rack-attack` throttling per user/IP on auth and query endpoints,
  payload size limits on uploads and query definitions, concurrency caps on query
  endpoints per organization (documented defaults, env-configurable).
- **Cohesion:** One abuse-resistance layer at the HTTP boundary.
- **Files:** `config/initializers/rack_attack.rb`, controller limits, specs.
- **Prerequisites:** Q-06, F-03. **Dependents:** none.
- **Unknowns:** **Decision (plan §25.2 #8):** per-tenant plan limits — MVP uses uniform
  env-configurable defaults. **Status:** ready with recorded default.
- **Acceptance criteria:**
  1. Exceeding the auth throttle returns 429 (spec).
  2. Query endpoint throttle and per-org concurrency cap enforced (spec).
  3. Oversized upload/query payloads rejected with 413.
- **Validation:** request specs incl. throttle simulation.
- **Contract:** outputs = bounded endpoints; rollback = revert initializer.

#### H-04 — Security test suite: multi-tenant, SQL injection, connector safety

- **Responsibility:** Consolidated adversarial suite executing plan §19.2 critical
  cases end to end: cross-tenant access matrix across all resources, SQL injection
  attempts through every client-input surface (filters, sort, field names, export),
  connector SSRF/secret-leak cases, partial-ingestion and duplicate-job cases,
  dataset-version change breaking a report (defined behavior), dashboard with revoked
  report.
- **Cohesion:** One adversarial regression suite; mostly reuses T-04 harness and prior
  specs, adding the missing end-to-end cases.
- **Files:** `spec/security/`, `spec/requests/security_spec.rb`.
- **Prerequisites:** all epics' features exist. **Dependents:** H-06 release gate.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Every §19.2 critical case has a passing automated test or a documented manual
     check with numbered steps and observable result.
  2. Zero known injection/tenant-leak failures; brakeman clean.
  3. Suite runs in CI as a separate tagged job.
- **Validation:** the suite itself; CI green.
- **Contract:** outputs = security evidence; rollback = test-only.

#### H-05 — Performance baseline and analytics indexes

- **Responsibility:** Index strategy on analytics/staging tables (keys, cursor columns,
  common filter/group columns), a small benchmark spec/script measuring query and sync
  latency against a seeded dataset (documented volumes), statement timeouts verified
  under load, and recorded baseline numbers.
- **Cohesion:** One measurable performance baseline before release; no speculative
  optimization beyond indexes.
- **Files:** migrations (indexes), `spec/performance/` or rake task, README section.
- **Prerequisites:** S-04, Q-04. **Dependents:** H-06.
- **Unknowns:** **Decision (plan §25.2 #2):** expected volumes per org/table — use a
  documented assumption (e.g., 1M rows/table) until owner provides numbers.
  **Status:** ready with recorded assumption.
- **Acceptance criteria:**
  1. Seeded benchmark (documented row count) completes dashboard queries within the
     recorded budget (e.g., p95 < 2s locally) — budget recorded, not aspirational.
  2. Indexes exist on all cursor and primary-key columns used by incremental sync.
  3. Timeout still cancels pathological queries (regression spec from Q-04).
- **Validation:** benchmark script output recorded in README/PR; specs green.
- **Contract:** outputs = baseline + indexes; rollback = drop indexes via migration.

#### H-06 — Backup/restore, deployment docs, staging deploy

- **Responsibility:** Documented and rehearsed backup + restore procedure for
  PostgreSQL (metadata + analytics), env/secret management via secret manager (no
  secrets in repo), deployment docs (web/worker/postgres/redis topology per §22),
  staging deployment with health checks and a documented rollback step.
- **Cohesion:** The release-readiness operations slice.
- **Files:** `docs/operations.md`, backup scripts/rake tasks, deploy config, README updates.
- **Prerequisites:** H-02, H-05. **Dependents:** H-07 final validation.
- **Unknowns:** ~~Decision (blocking): staging target platform~~ **Resolved (owner,
  2026-12-24): staging deploys to a VPS with Docker** (web + Sidekiq worker + PostgreSQL
  + Redis as containers behind a reverse proxy; TLS at the proxy). The §1.4
  local-services dev setup stays; containerization is a deployment-time concern.
  **Status:** unblocked — ready to implement.
- **Acceptance criteria:**
  1. A restore from backup into a clean environment succeeds and the app serves data
     (rehearsed, steps documented with commands).
  2. Staging serves the app with TLS, health checks pass, rollback procedure documented
     and (dry-run) verified.
  3. No secrets in the repository (bundler-audit/brakeman + manual grep gate).
- **Validation:** rehearsed restore (recorded output), staging smoke check.
- **Contract:** outputs = operable staging; rollback = documented procedure itself.

#### H-07 — End-to-end acceptance: plan §28 product flow

- **Responsibility:** Automated system test (plus a manual runbook) executing the full
  §28 flow: create org → register PostgreSQL source → test connection → discover →
  select table → sync → create dataset → define dimension + metric → build table/bar
  report → save → add to dashboard → Viewer opens dashboard → user of another org
  denied. This is the MVP's demonstration of done.
- **Cohesion:** One acceptance path; no new production code (fixes land in owning items).
- **Files:** `spec/system/mvp_acceptance_spec.rb`, `docs/acceptance-runbook.md`.
- **Prerequisites:** R-06, R-07, H-04. **Dependents:** release.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. The system test passes in CI against local services (real PG source, real
     Sidekiq).
  2. The manual runbook reproduces the flow with numbered steps and expected results.
  3. All §18 acceptance criteria (18.1–18.7) are each mapped to a passing test or
     documented check in a traceability table inside the runbook.
- **Validation:** the test + runbook execution; this is the release gate.
- **Contract:** outputs = acceptance evidence; rollback = n/a.

---

## 7. Prioritized build order

```markdown
- [x] F-01 — Rails skeleton, local PostgreSQL/Redis, Sidekiq, health check, README.
- [x] F-02 — RSpec/RuboCop/brakeman/bundler-audit + CI baseline.
- [x] F-03 — Authentication.
- [x] T-01 — Organization, Membership, roles.
- [x] T-02 — Tenant context (server-side resolution + scoping).
- [x] T-03 — Pundit policies + member management.
- [x] T-04 — Cross-tenant isolation harness.
- [x] D-01 — DataSource model, CRUD, credential encryption.
- [x] D-02 — Connector contract + registry.
- [x] D-03 — PostgreSQL connector (contract-complete).
- [x] D-04 — MySQL connector.
- [x] D-05 — test_connection / discover_schema endpoints, jobs, status UI.
- [x] D-06 — Schema browsing + table selection UI.
- [x] D-07 — Connection guards (SSRF, TLS, timeouts, limits).
- [x] I-01 — Per-table sync strategy configuration.
- [x] I-02 — SyncJob / IngestionBatch + locking.
- [x] I-03 — Storage layers + atomic batch publisher.
- [x] I-04 — Full-refresh ingestion pipeline (PostgreSQL source).
- [x] I-05 — Incremental sync with cursor.
- [x] I-06 — CSV connector + upload ingestion.
- [x] I-07 — XLSX connector.
- [x] I-08 — REST API connector (pagination, auth, rate limits).
- [x] I-09 — Reliability: retries, dead-letter, cancellation.
- [x] I-10 — Sync operations UI.
- [x] S-01 — Dataset + DatasetVersion.
- [x] S-02 — Dimensions + metrics (controlled aggregations).
- [x] S-03 — Dataset relationships + validation.
- [x] S-04 — Dataset materialization + refresh.
- [x] S-05 — Modeling UI + preview/validate.
- [x] Q-01 — Query DSL + validator.
- [x] Q-02 — Resolvers + join planning.
- [x] Q-03 — Filter builder + parameterized SQL builder.
- [x] Q-04 — Executor: limits, timeout, recording.
- [x] Q-05 — Query cache + invalidation.
- [x] Q-06 — Query API endpoints.
- [x] R-01 — Report model, CRUD, run.
- [x] R-02 — Report Builder UI.
- [x] R-03 — ECharts layer: table + KPI.
- [x] R-04 — Bar/line/pie/area charts.
- [x] R-05 — Dashboard/Widget models + layout validation.
- [x] R-06 — Dashboard Builder UI + read mode.
- [x] R-07 — Global filters with explicit mapping.
- [x] R-08 — CSV export with injection protection.
- [x] H-01 — Audit events.
- [x] H-02 — Observability baseline.
- [x] H-03 — Rate limiting + payload limits.
- [x] H-04 — Security test suite (§19.2 matrix).
- [x] H-05 — Performance baseline + indexes.
- [x] H-06 — Backup/restore, deploy docs, staging (unblocked: VPS with Docker).
- [x] H-07 — End-to-end acceptance (§28 flow).
- [x] SD-01 — Sample CSV data files (see §9 for the item blocks).
- [x] SD-02 — Seeds: sample CSV data source ingested.
- [x] SD-03 — Seeds: demo dataset + dimensions/metrics materialized.
- [x] SD-04 — Chart evidence A: table, kpi, bar, line screenshots (see §9).
- [x] SD-05 — Chart evidence B: pie, donut, area screenshots.
- [x] SD-06 — Feature evidence: dashboards, widgets, filters, screenshots (see §9).
- [x] SD-07 — Feature evidence: run/export, data sources, upload, syncs.
- [ ] SD-08 — Feature evidence: modeling surfaces, tenant context, memberships.
- [ ] SD-09 — User manual part 1: chart sections with embedded evidence.
- [ ] SD-10 — User manual part 2: app-feature sections + README pointer.
```

Notes on ordering:

- **F-01 → F-03 → T-01..T-04** establish the security base before any business data
  exists (plan §29: fixing tenancy later is expensive). T-04's harness is built early
  so every later resource reuses it.
- **D-02 before D-03/D-04**: the contract must exist first; D-03 precedes D-04 only to
  establish the integration-test pattern.
- **D-07** lands before file/HTTP connectors (I-06..I-08) because those expand the SSRF
  surface; DB connectors already benefit from it.
- **I-03 before I-04**: publication atomicity is a prerequisite for any pipeline run;
  I-05..I-08 all reuse the I-04 pipeline shape, which is why they follow it.
- **S-01..S-03 before Q-01**: the engine validates against semantic metadata; Q-02
  needs S-03's relationship graph.
- **Q-03 before Q-04**: SQL generation must be provably parameterized before anything
  executes it.
- **R-01 before R-02/R-03**: the persisted executable report is the unit the UI
  composes; R-05 before R-06 for the same reason (validated persistence before UI).
- **R-08, H-01..H-05** can partially run in parallel with Epic 7 once their
  prerequisites exist; H-04 and H-07 are last because they gate release on everything.
- **H-06 is unblocked**: the owner resolved the staging-platform decision on
  2026-12-24 — a VPS with Docker (web + worker + PostgreSQL + Redis containers behind
  a reverse proxy with TLS).

---

## 8. Definition of done (repository-wide)

- All 49 ready items completed within their declared scope; H-06 completed once its
  blocking decision is resolved.
- The §28 end-to-end flow passes as automated system test (H-07) and via the manual
  runbook.
- Every §18.1–18.7 acceptance criterion mapped to passing evidence (traceability table
  in the H-07 runbook).
- `bundle exec rspec`, `bundle exec rubocop`, `bundle exec brakeman`,
  `bundle exec bundler-audit` green in CI; no skipped or disabled checks.
- No unintended contract, configuration, or dependency changes: every gem addition
  traceable to the item that required it; versions pinned in the lockfile.
- No unrelated worktree changes in any merged item; each item's diff matches its
  allowed-files list.
- No secrets in code, logs, responses, or the repository; credentials encrypted at rest.
- Evidence recorded: green CI runs per item, benchmark baseline (H-05), rehearsed
  restore (H-06), acceptance runbook output (H-07).
- Open questions from §25.2 that affected implementation are answered and recorded in
  this document's decision log (I-03, I-07, I-08, S-04, H-02, H-03, H-05, H-06).
- Follow-up risks documented (deferred to Fase 2+ per plan §23).

---

## 9. Post-MVP batch: demo data, evidence, and user manual (SD-01..SD-10)

Owner request (2026-12-25, extended 2026-12-27): sample data sources in CSV
loaded through the seeds; screenshot evidence for every visualization type
the app provides (`Report::VISUALIZATION_TYPES`: table, kpi, bar, line, pie,
donut, area — 7 types, R-03/R-04) and for the app's feature surfaces
(dashboards/widgets, filters, run/export, data sources/upload/syncs,
modeling, tenant context, memberships); then a user manual embedding that
evidence. Guardrails inherited from §1: no new gems, no production code
outside `db/seeds.rb` and `db/seeds_data/`, seeds stay idempotent and
development-only (`Rails.env.local?`), tenant/security contracts untouched.
Screenshots are captured with the Playwright MCP against the local server
(web + Sidekiq running, README steps 7–8) — an environment prerequisite of
SD-04..SD-08, not a repository dependency. All evidence images live under
`docs/report-charts/` with a consistent viewport so the manual reads
uniformly.

#### SD-01 — Sample CSV data files

- **Responsibility:** deterministic, chart-friendly sample CSV files under
  `db/seeds_data/`: `sales_transactions.csv` (order_id, order_date,
  region, category, product, units, unit_price, amount — a few hundred
  rows across ≥4 regions, ≥3 categories, ≥12 months so every chart type
  has meaningful shape) and `sales_targets.csv` (region, month, target
  amount — for a second dataset/KPI comparison). Files committed to the
  repository; sizes well under the upload limits
  (`CsvUploadStore::MAX_FILE_BYTES`, `MAX_ROWS`).
- **Cohesion:** one data-authoring slice; no code.
- **Files:** `db/seeds_data/*.csv`.
- **Prerequisites:** none. **Dependents:** SD-02.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Both files parse with `CSV.foreach` and every row has the same column
     count as the header; values are typed as the ingestion infers them
     (dates ISO 8601, numerics plain).
  2. Content is deterministic (no randomness), so re-seeding reproduces
     identical analytics tables.
- **Validation:** a small `bin/rails runner` check parses both files and
  prints row counts + distinct regions/categories/months.
- **Contract:** outputs = the two CSVs; rollback = delete the files.

#### SD-02 — Seeds: sample CSV data source ingested

- **Responsibility:** extend `db/seeds.rb`: in the dev organization, create
  (idempotently) a `csv`-adapter DataSource "Sample Sales CSV", store
  `sales_transactions.csv` through `CsvUploadStore.store`, set the
  configuration the upload controller would set (`file_token`,
  `original_filename`, `table_name` via `Connectors::Csv.derive_table_name`),
  and run `CsvUploadIngestionJob.perform_now` so discovery + selection +
  sync happen synchronously (seeds cannot rely on a running Sidekiq).
  Re-running the seed must not duplicate rows or batches: if a DataTable
  with the derived name already exists and its analytics table is
  populated, skip the re-ingestion (or re-sync only when the file changed).
- **Cohesion:** one ingestion slice through the real I-04 pipeline.
- **Files:** `db/seeds.rb`.
- **Prerequisites:** SD-01, dev login seed (owner@bi.local, commit 02665cc).
  **Dependents:** SD-03.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. `bin/rails db:seed` twice in a row: the second run changes nothing
     (same DataTable, no new IngestionBatch/SyncJob, row counts equal).
  2. After seeding, the DataTable for the sample file exists with inferred
     typed columns, `selected_for_ingestion: true`, and its
     `analytics.dt<id>` table holds every CSV row.
  3. The uploaded file is deleted by the pipeline's cleanup hook (terminal
     batch), so no CSV copy lingers under `tmp/csv_uploads`.
- **Validation:** `bin/rails db:seed`; then a `bin/rails runner` check
  printing the DataTable, its column metadata, the SyncJob status and the
  analytics row count; run the seed twice to prove idempotence.
- **Contract:** outputs = seeded source + ingested table; rollback =
  `bin/rails db:drop` (dev data is disposable).

#### SD-03 — Seeds: demo dataset + dimensions/metrics materialized

- **Responsibility:** extend `db/seeds.rb`: create (idempotently) the
  dataset "Sales (sample)" over the SD-02 DataTable, materialize it
  synchronously (`MaterializeDatasetJob.perform_now` — the S-04 recorded
  default), and define the semantic model: dimensions region, category,
  product, order_date; metrics revenue (SUM amount), units (SUM units),
  orders (COUNT). Optionally a second dataset over `sales_targets.csv` if
  SD-02 ingests it; otherwise targets stay a manual-upload exercise.
- **Cohesion:** one modeling slice over the seeded table.
- **Files:** `db/seeds.rb`.
- **Prerequisites:** SD-02. **Dependents:** SD-04.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. The dataset's status is `active` with a materialized `analytics.ds<id>`
     table holding the joined/typed content.
  2. The four dimensions and three metrics exist and the dataset's
     validate path reports the model valid.
  3. Idempotent: re-running the seed does not duplicate dimensions,
     metrics or dataset versions.
- **Validation:** `bin/rails db:seed` twice; `bin/rails runner` check
  printing dataset status, dimension/metric names, and the materialized
  table's row count.
- **Contract:** outputs = a report-ready semantic model; rollback = as
  SD-02.

#### SD-04 — Chart evidence A: table, kpi, bar, line

- **Responsibility:** with the local server + worker running (README steps
  7–8) and the SD-03 model seeded, drive the real UI with the Playwright
  MCP: sign in as the dev user and build 4 reports in the Report Builder
  over "Sales (sample)" — table (region + category + revenue), kpi (total
  revenue, `format: number`), bar (region × revenue), line (order_date by
  month × revenue) — run each, and screenshot the rendered result into
  `docs/report-charts/<type>.png` (chart visible, not the builder form;
  consistent viewport across all shots of the batch).
- **Cohesion:** one evidence-capture slice; no code changes.
- **Files:** `docs/report-charts/{table,kpi,bar,line}.png`.
- **Prerequisites:** SD-03; local web + Sidekiq running; Playwright MCP
  available in the session. **Dependents:** SD-05, SD-06, SD-09.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Four PNGs exist, one per type, each showing the rendered report.
  2. Every report is a real saved report in the dev organization (created
     through the UI), so the manual's steps are reproducible.
- **Validation:** the screenshots exist and are non-trivial in size; the
  runner lists the created reports with their types.
- **Contract:** outputs = screenshot evidence; rollback = delete the PNGs
  (and optionally the reports).

#### SD-05 — Chart evidence B: pie, donut, area

- **Responsibility:** same session shape as SD-04: build and run 3 more
  reports over "Sales (sample)" — pie (category × revenue), donut (region ×
  units), area (order_date by month × revenue) — and screenshot each
  rendered result into `docs/report-charts/<type>.png` (same viewport as
  SD-04).
- **Cohesion:** one evidence-capture slice; no code changes.
- **Files:** `docs/report-charts/{pie,donut,area}.png`.
- **Prerequisites:** SD-04 (same environment; the first four reports exist).
  **Dependents:** SD-06, SD-09.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Three PNGs exist, one per type, each showing the rendered report.
  2. The reports are real saved reports in the dev organization.
- **Validation:** screenshots exist and are non-trivial in size; the runner
  lists the created reports with their types.
- **Contract:** outputs = screenshot evidence; rollback = delete the PNGs
  (and optionally the reports).

#### SD-06 — Feature evidence: dashboards, widgets, filters

- **Responsibility:** with the SD-04/SD-05 reports saved, drive the UI with
  the Playwright MCP: create a dashboard, add widgets reusing the saved
  reports (R-06 builder + read mode), duplicate the dashboard, and exercise
  the global filter (R-07) where it maps to the sample model (e.g. region).
  Screenshot dashboard read mode with widgets rendered, and the filtered
  vs. unfiltered state, into `docs/report-charts/dashboard-*.png`.
- **Cohesion:** one evidence-capture slice; no code changes.
- **Files:** `docs/report-charts/dashboard-*.png` (3–4 screenshots).
- **Prerequisites:** SD-05. **Dependents:** SD-10.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Screenshots show dashboard read mode with rendered widgets (not the
     builder form), plus a visible before/after filter state.
  2. The dashboard and its widgets are real persisted records in the dev
     organization, created through the UI.
- **Validation:** screenshots exist and are non-trivial in size; the runner
  lists the dashboard and its widget count.
- **Contract:** outputs = screenshot evidence; rollback = delete the PNGs
  (and optionally the dashboards).

#### SD-07 — Feature evidence: run/export, data sources, upload, syncs

- **Responsibility:** drive the data-surface flows with the Playwright MCP
  and screenshot each: the data sources index and one source's show page;
  the CSV upload flow (upload `sales_targets.csv` through the UI if SD-02
  did not ingest it, otherwise screenshot the upload form); trigger a sync
  and capture the sync jobs list with status/counters/duration (I-10); run
  a saved report and capture the CSV export (R-08) — keep the downloaded
  export as `docs/report-charts/export-sample.csv`. Files named
  `docs/report-charts/{data-sources,data-source-show,upload,sync-jobs,export}.png`.
- **Cohesion:** one evidence-capture slice; no code changes.
- **Files:** `docs/report-charts/{data-sources,data-source-show,upload,sync-jobs,export}.png`,
  optionally `docs/report-charts/export-sample.csv`.
- **Prerequisites:** SD-05. **Dependents:** SD-10.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Five PNGs exist showing the real UI states listed above (sync jobs
     show a completed job with counters; the export screenshot pairs with
     a real downloaded CSV).
  2. No production code changed; any uploaded file follows the normal
     pipeline (no direct DB writes from the session).
- **Validation:** screenshots exist and are non-trivial in size; the export
  CSV opens and matches the report's columns.
- **Contract:** outputs = screenshot evidence (+ export CSV); rollback =
  delete the PNGs/CSV (and optionally the uploaded target source).

#### SD-08 — Feature evidence: modeling surfaces, tenant context, memberships

- **Responsibility:** drive the modeling and administration surfaces with
  the Playwright MCP and screenshot each: a dataset's show page with
  preview/validate results (S-05), the dimensions/metrics management lists
  (S-02), the dataset relationships UI (S-03), the tenant context page,
  and the memberships index. Files named
  `docs/report-charts/{dataset-show,dimensions,metrics,relationships,tenant-context,memberships}.png`.
- **Cohesion:** one evidence-capture slice; no code changes.
- **Files:** `docs/report-charts/{dataset-show,dimensions,metrics,relationships,tenant-context,memberships}.png`.
- **Prerequisites:** SD-03 (the seeded model is the subject).
  **Dependents:** SD-10.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Six PNGs exist showing the real UI states listed above, with the
     seeded "Sales (sample)" model visible where applicable.
  2. No production code changed.
- **Validation:** screenshots exist and are non-trivial in size.
- **Contract:** outputs = screenshot evidence; rollback = delete the PNGs.

#### SD-09 — User manual part 1: chart sections

- **Responsibility:** write `docs/report-charts-manual.md` part 1: an
  intro (what the app is, how the sample data was seeded, how to sign in),
  then for each of the 7 types — what it is, when to use it, which
  fields/options the builder offers for it (the
  `Report::VISUALIZATION_OPTIONS` allowlist: title, legend, x/y axis
  titles for the cartesian types; format + decimals for the KPI), the
  exact numbered builder steps used with the sample data, and the embedded
  screenshot from SD-04/SD-05. Every claim about behavior must match the
  code (ChartDataBuilder rules: category axis from the first non-numeric
  column, one series per numeric column, pie slices per row).
- **Cohesion:** one documentation slice.
- **Files:** `docs/report-charts-manual.md`.
- **Prerequisites:** SD-05. **Dependents:** SD-10.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. All 7 types documented with an embedded image that renders (relative
     path into `docs/report-charts/`).
  2. Builder steps are numbered and reproducible against the seeded data.
- **Validation:** render check (paths resolve); full suite still green (no
  code changed).
- **Contract:** outputs = the manual part 1; rollback = delete the
  document.

#### SD-10 — User manual part 2: app features + README pointer

- **Responsibility:** extend `docs/report-charts-manual.md` with feature
  sections, each with numbered reproducible steps and the embedded
  screenshots from SD-06..SD-08: dashboards & widgets (build, read mode,
  duplicate), global filters, report run & CSV export, data ingestion
  (sources, CSV upload, syncs & sync jobs), semantic modeling (datasets,
  dimensions/metrics, relationships), and administration (tenant context,
  memberships). Close with a short "where things live" section (routes
  per §15). Add the one-line README pointer to the manual.
- **Cohesion:** one documentation slice.
- **Files:** `docs/report-charts-manual.md`, `README.md` (a one-line
  pointer).
- **Prerequisites:** SD-06, SD-07, SD-08, SD-09. **Dependents:** none.
- **Unknowns:** none. **Status:** ready.
- **Acceptance criteria:**
  1. Every feature section embeds at least one image that renders
     (relative path into `docs/report-charts/`).
  2. Steps are numbered and reproducible against the seeded data.
  3. README links to the manual.
- **Validation:** render check (paths resolve); full suite still green (no
  code changed).
- **Contract:** outputs = the complete manual; rollback = delete the
  document (and the README line).

Batch order: **SD-01 → SD-02 → SD-03 → SD-04 → SD-05 → SD-06 → SD-07 →
SD-08 → SD-09 → SD-10** (strictly linear; each consumes the previous
ones' outputs). One item per run, one commit per item, evidence appended
to `docs/evidence.md` per the standing rules.

---

## 10. Handoff report

- **Proposed item count:** 50 (F:3, T:4, D:7, I:10, S:5, Q:6, R:8, H:7).
- **Ready items:** 49.
- **Blocked / decision-required items:** 0 — the H-06 staging-platform decision was
  resolved by the owner on 2026-12-24 (VPS with Docker); H-06 is now ready.
- **Decision-required but ready-with-default:** I-03 (same-DB analytics for MVP), I-07
  (roo vs. alternative), I-08 (API key + Bearer only; OAuth2 out), S-04
  (materialized-table default), H-02 (error-tracker choice), H-03 (uniform limits, no
  per-plan tiers), H-05 (assumed volumes). Each records its default; owner can override
  before the item starts.
- **Already-complete items:** none (greenfield).
- **Recommended first item:** **F-01** — nothing else can start without a running,
  reproducible stack.
- **Recommended batch order:** F-01 → F-02 → F-03 → T-01 → T-02 → T-03 → T-04 →
  D-01 → D-02 → D-03 → D-04 → D-05 → D-06 → D-07 → I-01 → I-02 → I-03 → I-04 → I-05 →
  I-06 → I-07 → I-08 → I-09 → I-10 → S-01 → S-02 → S-03 → S-04 → S-05 → Q-01 → Q-02 →
  Q-03 → Q-04 → Q-05 → Q-06 → R-01 → R-02 → R-03 → R-04 → R-05 → R-06 → R-07 → R-08 →
  H-01 → H-02 → H-03 → H-05 → H-04 → H-07 → (H-06 when unblocked).
- **Major risks:**
  1. Tenancy/isolation defects discovered late — mitigated by T-02/T-04 first and the
     reusable harness.
  2. SQL generation vulnerabilities — mitigated by Q-01 allowlists, Q-03 parameterized
     builder with per-operator specs, Q-04 read-only execution.
  3. Ingestion partial failures corrupting analytics — mitigated by I-03 atomic
     publisher with failure-injection tests.
  4. SSRF/secret leakage via connectors — mitigated by D-07 guards and redaction specs.
  5. Scope creep (chart types, connectors, SQL Editor) — guarded by §1.2 exclusions.
- **Open questions for the owner (from plan §25.2):**
  1. Analytics data: same PostgreSQL instance as metadata for production, or separate?
     (MVP default: same instance, separate schema — I-03.)
  2. Expected volumes per organization/table? (H-05 assumption: 1M rows/table.)
  3. Which concrete REST APIs must work first (affects I-08 test fixtures)?
  4. Confirm API key + Bearer as the only MVP REST auth modes (OAuth2 deferred)?
  5. Retention/deletion policy per organization (affects storage growth; deletion UI is
     out of MVP)?
  6. SQL Editor in MVP? (Plan default: no — deferred pending decision.)
  7. Staging deployment target for H-06? **Answered (2026-12-24): VPS with Docker.**
  8. Any per-tenant limit tiers required at MVP, or uniform defaults (H-03)?

---

*Do not begin implementation until the owner approves scope, decisions, and batch
order. Each item is then executed one-per-run with its own evidence.*
