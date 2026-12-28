# BI Platform

Multi-tenant, self-service BI platform on Rails 8.x + PostgreSQL. See
`bi_platform_rails_plan.md` for the authoritative plan,
`implementation-items.md` for the implementation handoff, and
`docs/report-charts-manual.md` for the user manual (charts + app features).

## Stack

- Ruby 3.4 (see `.ruby-version`), Rails 8.1
- PostgreSQL (metadata + analytics), Redis, Sidekiq
- Hotwire (Turbo + Stimulus) via import maps

## Local setup

The MVP runs entirely on local system services — no Docker (owner decision,
2026-12-23). PostgreSQL and Redis are installed on the host and run as system
services.

1. Install Ruby 3.4 (`.ruby-version`) and the `libpq` development headers.
2. Ensure PostgreSQL is running and accepting connections:

   ```sh
   pg_isready
   # if stopped, start the system service, e.g.:
   sudo systemctl start postgresql
   ```

3. Ensure Redis is running:

   ```sh
   redis-cli ping   # expected: PONG
   # if stopped:
   sudo systemctl start redis-server   # or redis, depending on the distro
   ```

4. Install dependencies:

   ```sh
   bundle install
   ```

5. Vendor the Apache ECharts asset (R-04; `vendor/javascript` is gitignored
   and `bin/importmap pin` cannot fetch echarts' module graph, so the
   official single-file dist is downloaded once):

   ```sh
   curl -L -o vendor/javascript/echarts.min.js \
     https://cdn.jsdelivr.net/npm/echarts@5.6.0/dist/echarts.min.js
   ```

6. Build the Tailwind stylesheet (the `tailwindcss-rails` gem bundles the
   Tailwind executable; no Node toolchain needed):

   ```sh
   bin/rails tailwindcss:build
   # during development, rebuild on change with:
   bin/rails tailwindcss:watch
   ```

7. Create and prepare the databases (uses your OS user as the PostgreSQL role):

   ```sh
   bin/rails db:create db:prepare
   ```

8. Start the web server:

   ```sh
   bin/rails server
   ```

9. In a second terminal, start the Sidekiq worker:

   ```sh
   bundle exec sidekiq
   ```

10. Verify the app: `curl localhost:3000/up` returns 200 with
   `{"status":"ok","postgresql":"ok","redis":"ok"}`.

11. Smoke-test the worker (console):

   ```sh
   bin/rails console
   > SmokeJob.perform_async
   ```

   The Sidekiq terminal logs `class=SmokeJob: processed` within a few seconds.

### Dev login (seed)

`bin/rails db:seed` creates a local owner account (idempotent, development
environments only):

- **Email:** `owner@bi.local`
- **Password:** `dev-password-1`
- Organization: `Dev Organization`, membership role `owner`

Sign in at `http://localhost:3000/session/new`. The password is a
development-only value; the seed never runs in production.

## Configuration

- `REDIS_URL` (default `redis://localhost:6379/0`) — Redis used by Sidekiq.
- Rails credentials: `config/credentials.yml.enc` with `config/master.key`
  (never committed). Edit with `bin/rails credentials:edit`.

## Storage layers (ingestion)

The three logical layers of plan §5.1 live as separate PostgreSQL schemas in
the same instance as the metadata (recorded decision default, plan §25.2 #1;
revisit before deployment in H-06). `Ingestion::SchemaManager` owns the
naming and creation conventions; `Ingestion::BatchPublisher` owns loading
and publication.

| Layer | Schema | Table name | Contents |
|---|---|---|---|
| Raw | `raw` | `raw.s<data_source_id>_b<batch_id>` | Extracted rows as `payload` JSONB, plus NOT NULL provenance columns `data_source_id`, `ingestion_batch_id`, `extracted_at`. |
| Staging | `staging` | `staging.b<batch_id>` | Typed columns from the discovered column metadata; type-invalid rows are rejected, never written. |
| Analytics | `analytics` | `analytics.dt<data_table_id>` | Published, validated content per data table; the name is stable across syncs. |

Publication rules (plan §5.2/§9.2):

- Only a `running` batch whose staging row count matches its persisted
  counters (`records_read == records_written + records_rejected`) can be
  published; anything else raises `Ingestion::BatchPublisher::PublicationError`
  and leaves the previous analytics table untouched.
- The swap is one transaction that replaces the content in place (DELETE +
  INSERT under an ACCESS EXCLUSIVE lock), so a concurrent reader sees either
  the old or the new content — never a partial batch and never a missing
  table. (The swap leaves dead tuples behind; plan a VACUUM/pack strategy
  with the performance work in H-05.)
- The staging table is dropped after a successful publish and left in place
  after a failure for inspection (`discard_staging!` removes it explicitly).
- These tables are runtime DDL, not Rails migrations; `bin/rails db:drop`
  removes them with the databases.

## Performance baseline (H-05)

Analytics tables are indexed at publish time (runtime DDL, like the tables
themselves): the primary-key columns (unique for incremental tables, which
merge by primary key; non-unique for full-refresh tables), the incremental
cursor column, and — on materialized dataset tables — one index per
filterable/groupable dimension (`idx_ds<id>_d<position>`).

The recorded baseline (recorded assumption until the owner provides volumes:
**1M rows per org/table**, plan §25.2 #2 decision default; budget: **p95 <
2s** locally for dashboard queries):

| Measurement (1M rows, 10 runs/shape) | Result |
|---|---|
| Seed (generate_series + indexes + ANALYZE) | ~1.9s |
| KPI filtered aggregate | p50 33ms / p95 33ms |
| Dimension group-by | p50 39ms / p95 39ms |
| Filtered dimension group-by | p50 40ms / p95 40ms |
| Sync: staging insert (100k rows) | ~0.2s |
| Sync: merge publish (100k rows into 1M-row table) | ~1.0s |
| Statement timeout regression | pathological query cancelled at ~0.52s (500ms timeout) |

Reproduce it:

```
bin/rails performance:baseline
```

The task seeds `analytics.benchmark_orders` (dropped afterwards), measures
the three dashboard query shapes the report builder emits on a read-only
session with the Q-04 statement timeout, the incremental publish shape
(staging insert + primary-key merge), and verifies the timeout still cancels
a pathological query under load. It exits non-zero when the p95 budget is
exceeded. `spec/performance` runs the same harness at a smaller documented
volume (50k rows) inside the test suite.

## Cleanup

- Drop the local databases: `bin/rails db:drop`.

## Staging deployment (H-06)

Staging runs on a VPS with Docker (owner decision, 2026-12-24): the plan
§22.2 topology — web, Sidekiq worker, PostgreSQL, Redis — behind a
TLS-terminating Caddy proxy. See `docs/operations.md` for the deploy
procedure, secret management (`deploy/.env`, gitignored), the rehearsed
backup/restore procedure (`backups:*` rake tasks), and the rollback
procedures (application and data axes; the dry-run is recorded there).

Local rehearsal of the containerized stack (no VPS needed):

```sh
cp deploy/env.staging.example deploy/.env   # fill in the values
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env up -d --build
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env run --rm web bin/rails db:prepare
curl -k https://localhost/up                # Caddy internal TLS for localhost
```
