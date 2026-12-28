# Architecture — BI Platform

How the project is built: layers, models, controllers, service classes,
background jobs, libraries and the non-functional machinery. Feature
behavior lives in `bi_platform_rails_plan.md` (the authoritative plan) and
`implementation-items.md` (the build handoff); this document explains the
*construction*.

---

## 1. What it is

A **multi-tenant, self-service BI platform** as a Rails 8 monolith
("monolito modular", plan §4.2): one deployable app, internally partitioned
into strict layers. An organization connects data sources (PostgreSQL,
MySQL, REST API, CSV, XLSX), ingests data into a consolidated analytics
store (separate PostgreSQL schemas), models datasets semantically
(dimensions/metrics/relationships), builds reports without SQL, composes
dashboards, and everything is read under role-based permissions with
tenant isolation.

| Property | Value |
|---|---|
| Runtime | Ruby 3.4 (`.ruby-version`), Rails 8.1 |
| Database | PostgreSQL only (metadata + analytics in one instance, separate schemas) |
| Jobs | Sidekiq + Redis |
| Frontend | Hotwire (Turbo + Stimulus), import maps, Apache ECharts, Tailwind CSS (tailwindcss-rails) |
| Auth | Rails 8 built-in (`has_secure_password`, `Session` model, bcrypt) |
| Authorization | Pundit policies per resource |
| Tests | RSpec + FactoryBot + Capybara (request / system / security / performance layers) |
| Deployment | Docker image + Compose stack (web, worker, postgres, redis, Caddy TLS proxy) — `docs/operations.md` |

---

## 2. System shape

```mermaid
flowchart LR
    subgraph Browser
        UI["Hotwire UI<br/>(Turbo + Stimulus + ECharts)"]
    end
    subgraph VPS["Docker host / dev host"]
        subgraph Rails["Rails monolith"]
            WEB["Web process (Puma + Thruster)"]
            WRK["Worker process (Sidekiq)"]
            subgraph Layers["Internal layers"]
                CTRL["Controllers + Pundit + TenantContext"]
                SVC["Service objects<br/>(connectors, ingestion,<br/>data_modeling, query_engine,<br/>visualization, observability...)"]
            end
        end
        PG[("PostgreSQL<br/>metadata (public)<br/>raw / staging / analytics")]
        RD[("Redis<br/>(Sidekiq queues)")]
        PROXY["Caddy (TLS)"]
    end
    SRC["External sources:<br/>PostgreSQL / MySQL /<br/>REST API / CSV / XLSX files"]
    PROXY --> WEB
    UI --> PROXY
    WEB --> PG
    WEB --> RD
    WRK --> PG
    WRK --> RD
    SVC --> SRC
```

The web and worker processes run the **same codebase**; the worker executes
the job classes, which call the same service objects the controllers use.
Business logic never lives in controllers or jobs — both are thin entry
points that resolve tenant context, authorize, and delegate.

---

## 3. Request lifecycle

Every authenticated request flows through the same pipeline:

```mermaid
sequenceDiagram
    participant B as Browser (Turbo)
    participant R as Router
    participant TC as TenantContext concern
    participant C as Controller
    participant P as Pundit policy
    participant S as Service object
    participant DB as PostgreSQL

    B->>R: request (cookie session)
    R->>C: route (resource-scoped)
    C->>TC: resolve tenant + authenticate
    TC->>DB: Session lookup, Membership resolution
    TC-->>C: Current.user / Current.organization (server-side only)
    C->>P: authorize record/action
    P-->>C: allow / refuse (403/404)
    C->>S: delegate the work
    S->>DB: scoped queries (organization_id always in scope)
    S-->>C: result / domain error
    C-->>B: HTML / Turbo Stream / JSON (sanitized)
```

Key rules (enforced by `app/controllers/concerns/`):

- **`tenant_context.rb`** — `resolve_organization!` sets `Current.user` /
  `Current.organization` from the *session's memberships only*; client-sent
  ids (`organization_id` params, headers, cookies) can never change the
  tenant. Also provides the `organization_scope` helper every controller
  uses for tenant-scoped lookups (a foreign resource is a 404, never a
  render).
- **`authentication.rb`** — require-an-authenticated-user gate; sessions
  are database records (`Session` model, Rails 8 auth generator shape).
- **`query_concurrency_limit.rb`** — wraps report/dashboard query endpoints
  with the `RateLimits::ConcurrencyLimiter` (per-organization slot lease,
  H-03).

---

## 4. Domain model

```mermaid
erDiagram
    USER ||--o{ MEMBERSHIP : has
    USER ||--o{ SESSION : has
    ORGANIZATION ||--o{ MEMBERSHIP : grants
    ORGANIZATION ||--o{ DATA_SOURCE : owns
    ORGANIZATION ||--o{ DATASET : owns
    ORGANIZATION ||--o{ REPORT : owns
    ORGANIZATION ||--o{ DASHBOARD : owns
    ORGANIZATION ||--o{ AUDIT_EVENT : records
    DATA_SOURCE ||--o{ DATA_TABLE : discovers
    DATA_SOURCE ||--o{ SYNC_JOB : runs
    SYNC_JOB ||--o{ INGESTION_BATCH : produces
    DATA_TABLE ||--o{ INGESTION_BATCH : receives
    DATASET ||--o{ DATASET_VERSION : versions
    DATASET ||--o{ DIMENSION : defines
    DATASET ||--o{ METRIC : defines
    DATASET ||--o{ DATASET_RELATIONSHIP : links
    DATASET ||--o{ DATASET_MATERIALIZATION : materializes
    DATASET ||--o{ REPORT : powers
    DATASET ||--o{ QUERY_EXECUTION : logs
    REPORT ||--o{ QUERY_EXECUTION : logs
    REPORT ||--o{ DASHBOARD_WIDGET : "embedded by (optional)"
    DASHBOARD ||--o{ DASHBOARD_WIDGET : lays out

    USER {
        string email_address
        string password_digest
    }
    MEMBERSHIP {
        string role "owner|admin|analyst|viewer"
        string status "active|invited|disabled"
    }
    DATA_SOURCE {
        string adapter_type "postgresql|mysql|rest_api|csv|xlsx"
        text configuration "JSON (host/port/database, file token)"
        text credentials_ciphertext "encrypted at rest"
        datetime last_tested_at
        datetime last_synced_at
    }
    DATA_TABLE {
        string table_name
        jsonb columns_metadata "inferred typed columns"
        boolean selected_for_ingestion
        string sync_strategy "full_refresh|incremental"
        jsonb sync_configuration "cursor column etc."
    }
    DATASET {
        string slug
        string status "draft|active|stale"
        string materialization_strategy
    }
    REPORT {
        string visualization_type "table|kpi|bar|line|pie|donut|area"
        jsonb query_definition "dimensions/metrics/filters/sort/limit"
        jsonb visualization_options "per-type allowlist"
    }
    DASHBOARD {
        jsonb global_filters
    }
    DASHBOARD_WIDGET {
        integer x "grid position (§13.2)"
        integer y
        integer w
        integer h
    }
    INGESTION_BATCH {
        string status "pending|running|succeeded|failed|cancelled"
        integer records_read
        integer records_written
        integer records_rejected
    }
    QUERY_EXECUTION {
        string status
        integer duration_ms
        jsonb definition_snapshot
    }
```

Model responsibilities (all tenant-owned models `belongs_to :organization`
and every query goes through the organization scope):

| Model | Responsibility |
|---|---|
| `User`, `Session` | Authentication (bcrypt `has_secure_password`); sessions are server-side records. |
| `Organization`, `Membership` | Tenancy. `Membership` carries the role enum (`owner/admin/analyst/viewer`) + status; the Owner role is protected (an Admin cannot promote/demote owners). |
| `Current` | Request-scoped context (`user`, `organization`) — the single carrier of tenant state. |
| `DataSource` | Connection registration. `configuration` is plain JSON (non-secret topology); `credentials_ciphertext` is **encrypted at rest** (`encrypts`) and write-only from the UI's perspective. Adapter enum validated against the connector registry. |
| `DataTable` | A discovered table of a source: inferred `columns_metadata` (typed), ingestion selection flag, sync strategy (`full_refresh` / `incremental` with cursor configuration). |
| `SyncJob`, `IngestionBatch` | The ingestion lifecycle: a sync creates one batch per selected table; the batch holds counters (`records_read/written/rejected`), status, locking (concurrent syncs for the same table are refused), and error details. |
| `Dataset`, `DatasetVersion` | The semantic model container. Every definition change produces an immutable `DatasetVersion` (the report pins its version). |
| `Dimension`, `Metric` | Semantic fields: dimension (field + data type), metric (field + aggregation from the fixed set `SUM/COUNT/COUNT_DISTINCT/AVG/MIN/MAX`, optional format). |
| `DatasetRelationship` | Allowed joins between datasets (resolved by the query engine's relationship resolver). |
| `DatasetMaterialization` | Record of the materialized analytics table build (`analytics.ds<id>`). |
| `Report` | A persisted executable query: `query_definition` (JSON), `visualization_type` from the fixed allowlist, per-type `visualization_options` allowlist, status (`active/archived`). |
| `Dashboard`, `DashboardWidget` | Composition: widgets embed reports with a §13.2 grid layout (x/y/w/h validated); `global_filters` apply only with an explicit field mapping. |
| `QueryExecution` | The execution audit trail: who ran what, duration, status, definition snapshot — survives report deletion (`dependent: :nullify`). |
| `AuditEvent` | Sensitive-action audit (source created/revoked, membership changes, dataset materialized, exports...). |

---

## 5. Controllers

Thin CRUD + operation controllers under `app/controllers`, one per resource,
all inheriting the tenant/authentication concerns and Pundit verification
(`after_action :verify_authorized`):

| Area | Controllers |
|---|---|
| Auth | `sessions`, `registrations`, `passwords` (Rails 8 auth shape; `layouts/auth` entry screens) |
| Tenancy | `organizations`, `memberships` (member management with Turbo Stream row updates), `tenant_contexts` (org switcher) |
| Data | `data_sources` (CRUD + `test_connection` / `discover_schema` / `sync` operations), `data_source_uploads` (CSV/XLSX upload: validate → store → enqueue), `data_tables` (selection + display name), `sync_configurations` (per-table strategy), `sync_jobs` (history) |
| Modeling | `datasets` (+ `datasets/section` Turbo-Frame panels), `dimensions`, `metrics`, `dataset_relationships` |
| Insights | `reports` (CRUD + `run` + builder state), `reports/exports` (CSV export with the inline-cap/queued-file two-click flow), `dashboards` (builder + read mode) |
| Shell | `home` (overview), `health` (`/up` — 200 only when PostgreSQL **and** Redis respond) |

Controllers never contain business logic: they resolve context, authorize,
call a service/job, and respond (HTML, Turbo Stream for in-place updates, or
JSON for the Q-06 API endpoints).

---

## 6. Service layer (`app/services`)

The real application. Nine namespaces, each owning one domain concern:

| Namespace | Classes | Responsibility |
|---|---|---|
| `Connectors` | `Base` (abstract contract), `Postgresql`, `Mysql`, `RestApi`, `Csv`, `Xlsx`, `Registry`, `ConnectionGuard` | The plan §8 connector contract: `test_connection`, `discover_schema`, `list_tables`, `describe_table`, `extract(table:, cursor:, limit:)`, `capabilities`. `Registry` maps adapter names to classes. `ConnectionGuard` enforces the SSRF/TLS/timeout/limits rules for every outbound connection (D-07). |
| `Ingestion` | `Orchestrator`, `Importer`, `SchemaManager`, `BatchPublisher` | The pipeline (see §8): extract → raw → staging → validate → publish. `SchemaManager` owns the raw/staging/analytics naming + DDL conventions; `BatchPublisher` owns the **atomic** staging→analytics swap (a validated batch replaces content in one transaction; a failed batch never touches the previous materialization). |
| `DataModeling` | `DatasetBuilder`, `DatasetValidator`, `SchemaValidator`, `ExpressionValidator`-adjacent checks, `RelationshipResolver`, `DatasetPreview` | Materialization: build the typed analytics table for a dataset from its dimensions/metrics/relationships; validate the semantic model honestly (missing fields / incompatible types are errors, not silent renders). |
| `QueryEngine` | `Validator`, `Definition`, `DatasetResolver`, `DimensionResolver`, `MetricResolver`, `RelationshipResolver`, `FilterBuilder`, `SqlBuilder`, `Executor`, `ResultFormatter`, `CacheManager`, `PolicyAuthorizer`, `DashboardReadAuthorizer` | The read engine (see §9): allowlist validation → metadata resolution → parameterized SQL → read-only execution → normalized results. No string interpolation of user data reaches SQL; identifiers are metadata-resolved, values are bound parameters. |
| `Visualization` | `ChartDataBuilder` | The single seam between query results and charts: translates the normalized result into ECharts option JSON (per-type rules; no chart logic in JavaScript). |
| `Reports` | `CsvExport` | Sanitized CSV serialization (injection protection per §20.4). |
| `RateLimits` | `ConcurrencyLimiter` | Per-organization slot leases for query endpoints (H-03). |
| `Audit` | `Recorder` | Structured audit-event emission for sensitive actions. |
| `Observability` | `JsonLogFormatter`, `LogRedactor`, `Metrics`, `ErrorTracker` | Structured JSON logs with correlation ids, secret redaction, metric emission (query/job durations, queue depth), error capture. |

---

## 7. Background jobs (`app/jobs`)

All jobs re-resolve tenant context server-side (`DataSourceContext` concern
takes ids, re-authorizes, and never trusts the caller) and share the
`IngestionReliable` concern (retries with backoff, dead-lettering, error
recording, cancellation checks).

| Job | Chain role |
|---|---|
| `SyncDataSourceJob` | Entry: creates `SyncJob` + one `IngestionBatch` per selected table, then enqueues ingest per batch. |
| `IngestDataTableJob` | Extracts from the source into the `raw` schema, then enqueues normalize. |
| `NormalizeIngestionBatchJob` | Stages typed rows (`staging`), validates counts, publishes atomically to `analytics`, cleans up. |
| `DiscoverDataSourceSchemaJob` | Discovers tables/columns → creates/refreshes `DataTable`s with inferred types. |
| `TestDataSourceConnectionJob` | Runs the connector's `test_connection`, records the outcome (sanitized). |
| `CsvUploadIngestionJob` | File-upload entry: discover → select → sync (the same machinery as database sources). |
| `MaterializeDatasetJob` | Builds/refreshes the dataset's analytics table (`DataModeling::DatasetBuilder`). |
| `RefreshDatasetJob` | Delayed re-materialization after definition changes. |
| `ExportReportJob` | Generates the capped CSV for large exports (server-side temp file, cleaned after download). |
| `SmokeJob` | Worker liveness smoke test. |

```mermaid
flowchart TD
    A["SyncDataSourceJob<br/>(or CsvUploadIngestionJob)"] --> B["IngestDataTableJob<br/>per batch"]
    B --> C["NormalizeIngestionBatchJob"]
    C --> D{"counters coherent?"}
    D -- no --> E["batch failed<br/>staging kept for inspection<br/>analytics untouched"]
    D -- yes --> F["BatchPublisher.publish!<br/>atomic swap into analytics"]
    F --> G["batch succeeded<br/>staging + raw file cleaned"]
    H["MaterializeDatasetJob"] --> I["DatasetBuilder.materialize!<br/>analytics.ds<id>"]
    I --> J["RefreshDatasetJob (delayed)"]
```

---

## 8. Storage layers (PostgreSQL schemas)

One PostgreSQL instance, four logical areas (plan §5.1, recorded decision
default):

| Schema | Contents | Written by |
|---|---|---|
| `public` | Rails metadata tables (the models above) | Migrations (20, guarded by `strong_migrations`) |
| `raw` | `raw.s<source>_b<batch>` — extracted rows as JSONB + provenance columns | `Ingestion::Orchestrator` |
| `staging` | `staging.b<batch>` — typed columns, type-invalid rows rejected | `Ingestion::Importer` |
| `analytics` | `analytics.dt<table>` (per data table, stable name) and `analytics.ds<dataset>` (materialized datasets) — indexed at publish time | `Ingestion::BatchPublisher`, `DataModeling::DatasetBuilder` |

These three are **runtime DDL**, not migrations: `SchemaManager` creates and
names them, and every published record is traceable to source + batch.
Backups cover all schemas in one archive (`lib/tasks/backups.rake`).

---

## 9. Query engine flow

```mermaid
flowchart LR
    D["Report.query_definition<br/>(JSON, no SQL)"] --> V["Validator<br/>(§11.3 allowlists: operators,<br/>aggregations, fields)"]
    V --> R["Resolvers<br/>dataset / dimension / metric /<br/>relationship (metadata only)"]
    R --> FB["FilterBuilder<br/>(bound values)"]
    FB --> SB["SqlBuilder<br/>(parameterized, metadata-resolved<br/>identifiers)"]
    SB --> C{"CacheManager<br/>(dataset-version keyed)"}
    C -- hit --> RF["ResultFormatter<br/>(normalized columns + rows)"]
    C -- miss --> E["Executor<br/>(read-only session, row limit,<br/>statement timeout, QueryExecution recorded)"]
    E --> RF
    RF --> CH["ChartDataBuilder<br/>(ECharts option JSON)"]
    RF --> T["Server-rendered table fallback"]
```

Non-negotiables: the engine accepts only authorized datasets/fields
(`PolicyAuthorizer` re-checks on every run), writes are impossible
(read-only session), unknown operators/fields are refused, and every
execution is recorded (`QueryExecution`) with duration and status.

---

## 10. Frontend architecture

- **No SPA, no React** (plan §1.2). Server-rendered HTML + Hotwire:
  Turbo Drive for navigation, Turbo Frames for dataset sections and the
  sync status surface (`auto_refresh_controller` polls only while
  in-progress operations exist), Turbo Streams for in-place form responses
  (memberships rows, report run results) and toasts.
- **Stimulus controllers** (`app/javascript/controllers`): `chart` (renders
  the ECharts option JSON produced by `ChartDataBuilder` — no chart logic
  in JS), `report_builder` (live preview + field swapping from per-dataset
  metadata), `dashboard_builder` (widget grid), `filter` (dashboard global
  filters auto-submit), `navigation` (sidebar drawer), `section_nav`,
  `side_panel`, `toast`, `auto_refresh`, `frame_error`.
- **Styling**: Tailwind via `tailwindcss-rails` (`app/assets/tailwind/`,
  built by `bin/rails tailwindcss:build` / `bin/dev`); shared vocabulary in
  `app/views/shared/ui/` (`page_header`, `card`, `table`, `empty_state`,
  `badge`, `toast`, `tooltip`) + `UiHelper` so every screen speaks the same
  design language.
- **Charts**: Apache ECharts vendored once (`vendor/javascript/echarts.min.js`,
  import map).

---

## 11. Libraries (Gemfile)

| Gem | Why it's here |
|---|---|
| `rails`, `propshaft`, `puma`, `thruster` | Framework, asset pipeline, app server (+ accel proxy). |
| `pg`, `mysql2` | Source connectors' database drivers (the analytics store itself is `pg`). |
| `solid_cache`, `solid_cable` | Rails 8 database-backed cache/cable (production adapters). |
| `sidekiq`, `redis` | Background processing + its broker. |
| `turbo-rails`, `stimulus-rails`, `importmap-rails` | Hotwire stack. |
| `tailwindcss-rails` | Styling build. |
| `bcrypt` | Password hashing. |
| `pundit` | Authorization policies. |
| `rack-attack` | HTTP-level throttling/payload guards (H-03). |
| `strong_migrations` | Migration safety gate. |
| `csv` (stdlib), `marcel`, `roo` | CSV parsing, content-type sniffing (uploads), XLSX reading. |
| Dev/test: `rspec-rails`, `factory_bot_rails`, `capybara`, `webmock`, `brakeman`, `bundler-audit`, `rubocop-rails-omakase`, `rubocop-rspec` | The verification battery. |

---

## 12. Non-functional machinery

### Security (handoff §1.4, plan §6.3/§8.4/§20)

- **Tenancy**: server-side resolution only (`TenantContext`), organization
  scope on every query, tenant-scoped lookups return 404, cross-tenant
  isolation harness (`spec/requests/tenant_isolation_spec.rb`) reused
  everywhere.
- **Authorization**: Pundit per resource; role matrix (`owner > admin >
  analyst > viewer`) in `ApplicationPolicy`; Owner-protection rules; jobs
  re-authorize server-side.
- **Secrets**: data-source credentials encrypted at rest (`encrypts`),
  never rendered/logged (`Observability::LogRedactor` + redaction specs),
  Rails credentials + gitignored master key, `deploy/.env` outside the
  repository, `filter_parameter_logging`.
- **Query safety**: operator/field allowlists, parameterized values,
  metadata-resolved identifiers, read-only sessions, statement timeout,
  row/size caps.
- **Outbound safety**: `Connectors::ConnectionGuard` (SSRF guards incl.
  private-DNS rebinding, TLS, timeouts, limits) applied to every connector.
- **Uploads**: content sniffing (Marcel), extension + size + row caps,
  opaque storage tokens (`CsvUploadStore` — no client-controlled paths),
  no parsing in-request.
- **HTTP surface**: `rack_attack` throttles + payload limits, CSP
  initializer, `brakeman` + `bundler-audit` in CI.

### Observability (H-02)

JSON structured logs (correlation id threaded through web → job payloads),
metric emission (`sidekiq.job_duration_ms`, query durations, queue depth),
`ErrorTracker` hook, `/up` health endpoint (PostgreSQL + Redis), audit
events for sensitive actions.

### Performance (H-05)

Publish-time indexes on analytics tables (PK/cursor/dimension indexes),
query cache keyed by dataset version, statement timeout, recorded benchmark
(`bin/rails performance:baseline`, p95 < 2s budget at the documented 1M
rows/table assumption).

### Reliability (I-09)

Job retries with backoff + dead-letter with error details, idempotent
terminal batches (a retry never duplicates data), concurrent-sync locking,
**atomic publish** (a failed partial batch can never replace a valid
materialization), cancellation checks in the orchestrator.

### Testing

Layered RSpec: request specs (per-resource contracts + tenant isolation),
system specs (Capybara user journeys incl. the §28 acceptance test),
security adversarial suite (§19.2 matrix), service-level failure-injection
specs, performance specs; CI runs rspec + rubocop + brakeman +
bundler-audit (`.github/workflows/ci.yml`).

### Deployment (H-06)

Multi-stage `Dockerfile` (non-root, no secrets baked), Compose stack
(web/worker/postgres/redis + Caddy TLS), controlled migrations
(`db:prepare` as an explicit deploy step), health checks per container,
rehearsed backup/restore (`backups:*` rake tasks), documented rollback —
`docs/operations.md`.

---

## 13. Directory map

```
app/
  controllers/            thin HTTP entry points (+ concerns/, reports/, datasets/)
  jobs/                   Sidekiq job classes (+ concerns/)
  models/                 ActiveRecord models (+ concerns/)
  policies/               Pundit authorization
  services/               domain logic (9 namespaces, §6)
  views/                  ERB + shared/ui vocabulary + layouts
  javascript/controllers/ Stimulus controllers
lib/
  performance/            benchmark harness (H-05)
  tasks/                  backups.rake, performance.rake, quality.rake
db/
  migrate/                20 metadata migrations (strong_migrations-guarded)
  seeds.rb                dev login + demo data (idempotent, dev-only)
  seeds_data/             sample CSVs (SD-01)
deploy/                   compose stack, Caddyfile, env template (H-06)
docs/                     operations.md, acceptance-runbook.md, report-charts-manual.md
spec/                     request / system / security / services / jobs / performance
openspec/                 change management + evidence reports
```
