# MVP acceptance runbook (H-07)

This runbook reproduces the plan §28 product flow by hand and maps every
§18 MVP acceptance criterion to its passing evidence. It is the manual
companion of the automated journey in `spec/system/mvp_acceptance_spec.rb`
(the same 13 steps, driven by Capybara against the real local services).

## Preconditions

- The README's numbered local setup (steps 1–10) has been run: PostgreSQL
  and Redis are up as local system services (`pg_isready`, `redis-cli ping`),
  `bin/rails db:prepare` has run, the web server (`bin/rails server`) and the
  Sidekiq worker (`bundle exec sidekiq`) are running, and
  `curl localhost:3000/up` returns 200.
- A disposable PostgreSQL "source" database is reachable with a read-only
  login. For a local rehearsal you can reuse the connector fixture the
  integration specs provision (database `bi_connector_test`, role
  `bi_connector_reader`, password `bi_connector_test_password` — a fixed
  test fixture, not a secret; see `spec/support/connector_test_database.rb`).
  It contains `connector_items` (25 rows: `id`, `name`, `amount`,
  `updated_at`) and `connector_lookup`.
- The automated journey: `bundle exec rspec spec/system/mvp_acceptance_spec.rb`
  (passes against the local services; it runs the real job chain through the
  Sidekiq-backed adapter and cleans up after itself).

## Manual flow — plan §28, steps 1–13

| # | Step | Action | Expected result |
|---|------|--------|-----------------|
| 1 | Register and create the organization | Sign up at `/registration/new`; then open `/organizations/new`, name the organization, submit | The user is signed in; the organization exists and the creator is its Owner membership (visible under **Members**) |
| 2 | Register a PostgreSQL source | **Data sources → New**: name it, pick adapter `postgresql`, enter configuration JSON `{"host":"127.0.0.1","port":5432,"database":"bi_connector_test"}` and credentials JSON `{"username":"bi_connector_reader","password":"bi_connector_test_password"}`, submit | The source page shows the source with status `active`; the password appears nowhere on the page |
| 3 | Test the connection | Click **Test connection** on the source page; wait for the worker (a second or two) and reload | The page shows `Test outcome: succeeded` and a fresh *Last tested* timestamp |
| 4 | Discover the tables | Click **Discover schema**; reload | *Discovered tables* lists `connector_items (4 columns)` and `connector_lookup (2 columns)` |
| 5 | Select a table for ingestion | Open **Browse tables and select for ingestion**, tick **Selected** for `connector_items`, **Save** | Confirmation `Table "connector_items" updated.`; the selection survives a reload |
| 6 | Run a sync | Back on the source page click **Sync now (selected tables)**, then open **Sync history** | The run shows status `succeeded` for `connector_items` with 25 rows read and written; *Last synced* is fresh |
| 7 | Create a dataset | **Datasets → New**: name it `Sales`, tick source table `connector_items (Sales DB)`, submit | The dataset page shows the source table; the dataset's status becomes `active` once materialization finishes (worker log: `MaterializeDatasetJob` succeeded) |
| 8 | Define a dimension and a metric | On the dataset page, under **Dimensions** add `Region` → field `name`, type `string`; under **Metrics** add `Total revenue` → field `amount`, aggregation `SUM` | Both appear in their lists (`SUM(amount)` for the metric); **Validate** reports the model is valid |
| 9 | Build a table report | **Reports → New**: pick dataset `Sales`, **Show fields**, tick `Region` and `Total revenue`, **Preview** | The preview shows 25 rows, e.g. `item 1` with revenue `10` — built without any SQL |
| 10 | Save the report | Name it `Items revenue`, **Create Report** | The report page renders the saved report's results |
| 11 | Add it to a dashboard | **Dashboards → New dashboard** named `Sales overview`; in the builder add the `Items revenue` widget, **Update Dashboard**; open the dashboard | The read mode renders the widget with the report's data |
| 12 | A Viewer of the same organization opens it | As the Owner, add the Viewer under **Members** (see known issue below); sign out; sign in as the Viewer; open the `Sales overview` dashboard | The Viewer sees the dashboard and the widget's data, and no edit surface |
| 13 | A user of another organization is denied | Sign in as a user whose only membership is in a different organization; open the first organization's dashboard URL (and its report URL) | Both return 404 — the tenant-scoped lookup never leaks the record |

## Known issue found by the acceptance run (T-03 defect)

The **Members** page's "Add member" form posts unprefixed fields
(`email_address`, `role`), but `MembershipsController#create` requires
`params[:membership]` — submitting the form raises
`ActionController::ParameterMissing`. Request specs pass because they post
`membership: {...}` directly; the HTML form was never exercised end-to-end
until this runbook. Repro: as an Owner, fill "Add member" on `/memberships`
and submit. The fix belongs to T-03 (`app/views/memberships/index.html.erb`
or the controller's param shape); step 12 of the automated journey creates
the membership server-side (factory) until it lands.

## §18 acceptance criteria — traceability

Legend: **A** = automated passing test, **D** = documented manual check
(this runbook), **P** = pending (tracked open item).

### 18.1 Organizations and security

| Criterion | Evidence |
|---|---|
| A user cannot query another organization's resources | A — `spec/requests/tenant_isolation_spec.rb`, `spec/requests/security_spec.rb`, `spec/security/critical_cases_spec.rb`; D — step 13 |
| Policies are applied in UI, controllers, jobs and services | A — `spec/policies/application_policy_spec.rb`, `spec/policies/membership_policy_spec.rb`, per-controller request specs, job re-validation specs (e.g. `spec/jobs/ingest_data_table_job_spec.rb` "cannot be re-resolved server-side") |
| Credentials never appear in logs or responses | A — `spec/requests/data_sources_spec.rb` (D-01 AC 2), `spec/services/observability/log_redactor_spec.rb`, `spec/services/connectors/connection_guard_spec.rb` |
| Roles correctly limit operations | A — `spec/policies/application_policy_spec.rb` (role × action matrix), `spec/requests/memberships_spec.rb`; D — step 12 (Viewer read-only) |
| Negative cross-access tests exist | A — `spec/requests/tenant_isolation_spec.rb` (T-04 harness), reused by resource specs |

### 18.2 Sources

| Criterion | Evidence |
|---|---|
| PostgreSQL and MySQL can be registered | A — `spec/requests/data_sources_spec.rb` (adapter allowlist), `spec/services/connectors/postgresql_spec.rb`, `spec/services/connectors/mysql_spec.rb` |
| A connection can be validated | A — `spec/jobs/test_data_source_connection_job_spec.rb`; D — step 3 |
| Schema and tables can be discovered | A — `spec/jobs/discover_data_source_schema_job_spec.rb`; D — step 4 |
| A source can be revoked | A — `spec/requests/data_sources_spec.rb` (destroy + cascade) |
| Connection errors are visible without leaking secrets | A — `spec/services/connectors/connection_guard_spec.rb` (sanitization), `spec/jobs/test_data_source_connection_job_spec.rb` (failure recording) |

### 18.3 Ingestion

| Criterion | Evidence |
|---|---|
| CSV and XLSX can be imported | A — `spec/system/csv_upload_spec.rb`, `spec/services/connectors/csv_spec.rb`, `spec/services/connectors/xlsx_spec.rb`, `spec/requests/data_source_uploads_spec.rb`, `spec/requests/data_source_xlsx_uploads_spec.rb` |
| A paginated REST API can be consumed | A — `spec/jobs/rest_api_ingestion_spec.rb`, `spec/services/connectors/rest_api_spec.rb` |
| Jobs are idempotent or document their limits | A — `spec/jobs/ingest_data_table_job_spec.rb` ("no-ops for a terminal batch"), `spec/jobs/ingestion_reliable_spec.rb` |
| A retry does not duplicate data | A — `spec/services/ingestion/batch_publisher_spec.rb` (atomic publish), `spec/jobs/ingestion_reliable_spec.rb` |
| Failures are recorded | A — `spec/jobs/ingestion_reliable_spec.rb` (dead-letter, error details), `spec/models/ingestion_batch_spec.rb` |
| An invalid batch never replaces a valid materialization | A — `spec/services/ingestion/batch_publisher_spec.rb`, `spec/services/data_modeling/dataset_builder_spec.rb` (failure-injection cases) |
| It is known when each source was synced | A — `spec/models/data_source_spec.rb` (`last_synced_at`), D — step 6 (sync history) |

### 18.4 Modeling

| Criterion | Evidence |
|---|---|
| A dataset can be created | A — `spec/requests/datasets_spec.rb`, `spec/system/dataset_modeling_spec.rb`; D — step 7 |
| Dimensions and metrics can be defined | A — `spec/requests/dimensions_spec.rb`, `spec/requests/metrics_spec.rb`, `spec/system/dataset_modeling_spec.rb`; D — step 8 |
| Allowed relationships can be established | A — `spec/requests/dataset_relationships_spec.rb`, `spec/models/dataset_relationship_spec.rb`, `spec/services/data_modeling/relationship_resolver_spec.rb` |
| Definition changes produce a version | A — `spec/models/dataset_version_spec.rb`, `spec/models/dataset_spec.rb` |
| Missing fields / incompatible types are detected | A — `spec/services/data_modeling/schema_validator_spec.rb`, `spec/services/data_modeling/dataset_validator_spec.rb`, `spec/services/data_modeling/expression_validator_spec.rb` |

### 18.5 Query Engine

| Criterion | Evidence |
|---|---|
| Accepts only authorized datasets and fields | A — `spec/services/query_engine/validator_spec.rb`, `spec/services/query_engine/dataset_resolver_spec.rb` |
| Parameterizes values | A — `spec/services/query_engine/sql_builder_spec.rb`, `spec/services/query_engine/filter_builder_spec.rb` |
| Rejects unknown operators and fields | A — `spec/services/query_engine/validator_spec.rb` (§11.3 allowlist) |
| Applies limits and timeout | A — `spec/services/query_engine/executor_spec.rb`, `spec/models/query_execution_spec.rb` |
| Does not allow writes | A — `spec/services/query_engine/executor_spec.rb` (read-only connection) |
| Returns normalized results | A — `spec/services/query_engine/result_formatter_spec.rb` |
| Records duration and execution status | A — `spec/services/query_engine/executor_metric_emission_spec.rb`, `spec/models/query_execution_spec.rb` |

### 18.6 Reports and dashboards

| Criterion | Evidence |
|---|---|
| A report can be created and saved | A — `spec/requests/reports_spec.rb`, `spec/system/report_builder_spec.rb`; D — step 10 |
| It can be run and visualized | A — `spec/system/report_visualization_spec.rb`, `spec/requests/reports_spec.rb` (run endpoint); D — steps 9–10 |
| KPI, tables and basic charts work | A — `spec/system/report_visualization_spec.rb` (R-03/R-04 ECharts layer) |
| A report can be added to a dashboard | A — `spec/system/dashboard_builder_spec.rb`; D — step 11 |
| Widgets can be moved and resized | A — `spec/system/dashboard_builder_spec.rb` (layout persistence) |
| Global filters apply only with a valid mapping | A — `spec/system/dashboard_global_filters_spec.rb`, `spec/models/dashboard_global_filters_spec.rb` |
| Permissions are respected per widget | A — `spec/system/dashboard_builder_spec.rb` (revoked report hidden), `spec/requests/dashboards_spec.rb` |

### 18.7 Operation

| Criterion | Evidence |
|---|---|
| CI runs tests and lint | A — `.github/workflows/ci.yml` (quality + security jobs) |
| Failed jobs can be inspected | A — `spec/system/sync_operations_spec.rb`, `spec/requests/sync_jobs_spec.rb` (status, counters, error summaries) |
| Structured logs exist | A — `spec/services/observability/json_log_formatter_spec.rb`, `spec/services/observability/metrics_spec.rb` |
| Backup and a rehearsed restore procedure exist | **P** — H-06 (unblocked: the owner resolved the staging-platform decision on
2026-12-24 — VPS with Docker; its backup/restore and docs portions are ready to run) |
| Configuration and deployment documentation exists | A/D — README (local configuration, storage layers, performance baseline); deployment docs **P** — H-06 |

## Follow-ups

1. **T-03 defect** — the Members "Add member" HTML form is broken
   (`ActionController::ParameterMissing`); fix in T-03's files, then step 12
   of this runbook can drive the UI instead of a server-side membership.
2. **H-06** — backup/restore rehearsal and deployment documentation remain
   open (unblocked: staging target decided as a VPS with Docker, 2026-12-24).
