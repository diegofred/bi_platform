# Implementation evidence

## F-01 — Rails skeleton, local PostgreSQL/Redis, Sidekiq, health check, README

**Date:** 2026-12-23
**Commit:** (this commit)

### What was implemented

Rails 8.1.4.1 application skeleton (Ruby 3.4.13) generated in-repo with
PostgreSQL, Hotwire (Turbo + Stimulus, import maps), Sidekiq 8.1.8 as the
Active Job adapter (all environments), a `/up` health check verifying both
PostgreSQL and Redis, a `SmokeJob` Sidekiq worker, and a README with numbered
local-setup steps matching reality (local system services, no Docker — owner
decision in handoff §1.4).

### Changed files and responsibility

- `Gemfile`, `Gemfile.lock` — pinned stack; added `sidekiq` (required by the
  item: worker process per plan §22.2); removed `solid_queue` (conflicts with
  the pinned Sidekiq) and `kamal` (Docker-based deploy tool, out of F-01 scope
  and contrary to the no-Docker decision; deployment belongs to H-06).
- `config/` — Rails config; `config/initializers/sidekiq.rb` (Redis URL via
  `REDIS_URL`); `config/application.rb` (`queue_adapter = :sidekiq`);
  `config/environments/production.rb` (sidekiq adapter instead of solid_queue);
  `config/routes.rb` (`/up` → `health#show`); `config/database.yml` (removed
  the solid_queue `queue` database).
- `app/controllers/health_controller.rb` — `/up` returns 200 only when
  PostgreSQL (`SELECT 1`) and Redis (`PING`) both respond, 503 otherwise.
- `app/jobs/smoke_job.rb` — Sidekiq job logging `processed`.
- `README.md` — numbered setup steps (services, bundle, db:create, server,
  worker, verification, cleanup via `bin/rails db:drop`).
- `.gitignore`, `.ruby-version`, `.rubocop.yml`, `Rakefile`, `config.ru`,
  `app/` skeleton, `bin/`, `db/`, `lib/`, `log/`, `public/`, `script/`,
  `tmp/`, `vendor/` — standard Rails skeleton files.
- Databases created in local PostgreSQL: `bi_platform_development`,
  `bi_platform_test`.

### Deviations from the contract

- The item's file list names `Gemfile`, `config/`, `db/`, `bin/`, `README.md`,
  `.gitignore`, `.ruby-version`; the Rails generator necessarily also produces
  the standard skeleton (`app/`, `public/`, `Rakefile`, etc.), which is the
  item's deliverable ("the app runs locally"). No domain models, no CI, no
  auth (all excluded per the item).
- Removed generator extras `solid_queue`, `kamal`, `config/deploy.yml`,
  `.kamal/`, `config/queue.yml`, `config/recurring.yml`, `db/queue_schema.rb`,
  `bin/jobs` — reasons above. Kept `solid_cache`/`solid_cable` (Rails 8
  defaults, no conflict with Sidekiq).

### Validation

| Command | Result |
|---|---|
| `pg_isready` | exit 0 — `localhost:5432 - accepting connections` |
| `redis-cli ping` | exit 0 — `PONG` |
| `bin/rails db:create db:prepare` | exit 0 — both databases created |
| `bin/rails server` | boots, connects to PostgreSQL and Redis |
| `curl localhost:3000/up` | HTTP 200 — `{"status":"ok","postgresql":"ok","redis":"ok"}` |
| `/up` with unreachable Redis (`REDIS_URL=redis://localhost:9999/0`) | HTTP 503 — `{"status":"unavailable","error":"RedisClient::CannotConnectError"}` |
| `bundle exec sidekiq` | boots, connects to `redis://localhost:6379/0` |
| `SmokeJob.perform_async` (console) | worker logged `class=SmokeJob: processed` in 0.16s (< 10s) |
| `bundle exec rubocop` (new/edited files) | exit 0 — 5 files, no offenses |

### Manual-check steps

1. Preconditions: PostgreSQL and Redis running as local services
   (`pg_isready`, `redis-cli ping` succeed).
2. `bin/rails server` → starts on port 3000 without manual steps.
3. `curl localhost:3000/up` → 200 with `postgresql: ok` and `redis: ok`.
4. `bundle exec sidekiq` in a second terminal → connects to Redis.
5. `bin/rails console` → `SmokeJob.perform_async` → the Sidekiq terminal logs
   `class=SmokeJob: processed` within 10s.

### Open items / follow-ups

- F-02 (next): RSpec/RuboCop full config, brakeman, bundler-audit, CI
  workflow; full-suite rubocop baseline is F-02's gate.
- `solid_cache`/`solid_cable` remain Rails defaults; revisit cache/cable
  backends if the owner prefers Redis-backed ones.

## F-02 — Test, lint, security and CI baseline

**Date:** 2026-12-23
**Commit:** (this commit)

### What was implemented

Quality gate for all later items: RSpec 8.1 + FactoryBot 6.5 with Rails
transactional fixtures (`use_transactional_fixtures = true`), RuboCop with the
rails omakase config plus `rubocop-rspec` cops (via `plugins:`), Strong
Migrations 3.0 guarding schema changes, brakeman and bundler-audit, a
`quality:all` rake task aggregating the four gates, and a GitHub Actions
workflow running lint + tests + both security scans on push/PR with
PostgreSQL 16 and Redis 7 service containers.

### Changed files and responsibility

- `Gemfile`, `Gemfile.lock` — added `rspec-rails`, `factory_bot_rails`,
  `strong_migrations`, `rubocop-rspec` (all via `bundle add`, item-declared
  gems; justification: the item's contract is the test/lint/security gate).
- `.rspec`, `spec/spec_helper.rb`, `spec/rails_helper.rb` — RSpec bootstrap;
  FactoryBot syntax methods included; transactional fixtures on.
- `spec/requests/health_spec.rb` — the trivial passing spec (asserts `/up`
  returns the exact ok payload, exercising app boot + PostgreSQL + Redis in
  the test environment).
- `.rubocop.yml` — added `rubocop-rspec` plugin and `NewCops: enable`.
- `config/initializers/strong_migrations.rb` — gem defaults (lock/statement
  timeouts, auto-analyze, start-after today's timestamp).
- `lib/tasks/quality.rake` — `quality:all` runs rubocop, rspec, brakeman,
  bundler-audit; fails if any gate fails.
- `.github/workflows/ci.yml` — CI: rubocop → db:test:prepare → rspec →
  brakeman → bundler-audit, with PostgreSQL/Redis service containers and
  `DATABASE_URL`/`REDIS_URL`/`RAILS_MASTER_KEY` (from repo secret) env.

### Deviations from the contract

- `config/initializers/strong_migrations.rb` and `db/schema.rb` are outside
  the item's allowed-files list. Reason: the initializer is the gem's own
  install output needed to configure it; `db/schema.rb` is generated by
  `bin/rails db:migrate` (F-01 created the databases but had zero
  migrations, so no schema existed) and is required by
  `maintain_test_schema!`/`db:test:prepare`. Both are minimal and required
  for the gate to run.
- Acceptance criterion 4 ("CI workflow ... is green") cannot be verified in
  this session: pushing is prohibited by the run contract. The workflow is
  in place and mirrors the four locally green gates; CI green must be
  confirmed on the next push by the owner.

### Validation

| Command | Result |
|---|---|
| `bundle exec rspec` | exit 0 — 1 example, 0 failures |
| `bundle exec rubocop` | exit 0 — 31 files, no offenses |
| `bundle exec brakeman --quiet --no-summary` | exit 0 — no warnings |
| `bundle exec bundler-audit check --update` | exit 0 — no vulnerabilities (1536 advisories) |
| `bundle exec rake quality:all` | exit 0 — all four gates OK |
| `bin/rails db:migrate` | exit 0 (no migrations yet; dumps schema.rb) |
| `bin/rails db:test:prepare` | exit 0 |

Baseline comparison vs last commit (F-01): no pre-existing failures; all
gates were established by this item.

### Manual-check steps

1. Preconditions: PostgreSQL and Redis running locally (`pg_isready`,
   `redis-cli ping`).
2. `bundle exec rake quality:all` → prints `rubocop: OK`, `rspec: OK`,
   `brakeman: OK`, `bundler_audit: OK` and exits 0.
3. Push to GitHub (owner action) → the `CI` workflow runs on push/PR and
   goes green; add the `RAILS_MASTER_KEY` repo secret from
   `config/master.key` before the first run.

### Open items / follow-ups

- Confirm CI green after the owner pushes (criterion 4; blocked by the
  no-push rule of this session).
- `RAILS_MASTER_KEY` must be added as a GitHub repo secret for CI.
