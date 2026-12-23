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
