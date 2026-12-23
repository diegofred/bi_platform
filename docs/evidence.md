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

## F-03 — Authentication

**Date:** 2026-12-23
**Commit:** (this commit)

### What was implemented

Authentication built on the Rails 8.1 built-in authentication generator
(`bin/rails generate authentication`): `User` (`has_secure_password`, email
normalization, presence/uniqueness/format validations, min-8 password),
server-side `Session` records with signed HttpOnly cookies, sign-in/sign-out,
password reset via `PasswordsMailer` (token signed with expiry, sessions
revoked on reset), plus a `RegistrationsController` (sign-up, which the
generator does not include) and a protected placeholder page (`HomeController`
at `/`) so unauthenticated access redirects to sign-in.

**Decision (item unknown): Devise vs Rails 8 built-in auth** — chose the
Rails 8 built-in authentication generator. Plan §3 allows either; the built-in
generator covers registration, sessions and password reset without a large
third-party dependency, and `Current`/session plumbing matches T-02's planned
tenant-context extension point.

### Changed files and responsibility

- `db/migrate/20261223194226_create_users.rb`,
  `db/migrate/20261223194227_create_sessions.rb`, `db/schema.rb` — users
  (unique index on `email_address`, `password_digest`) and sessions
  (`user:references`, `ip_address`, `user_agent`).
- `app/models/user.rb` — `has_secure_password`, email normalization +
  validations, password min length; `app/models/session.rb` — DB-backed
  session; `app/models/current.rb` — `Current.session`/`Current.user`
  (generator; T-02 will extend with organization context).
- `app/controllers/concerns/authentication.rb` — session cookie handling,
  `require_authentication` / `allow_unauthenticated_access` (generator).
- `app/controllers/sessions_controller.rb` — sign in/out with generic
  invalid-credentials message and rate limit (generator).
- `app/controllers/passwords_controller.rb`, `app/mailers/passwords_mailer.rb`,
  `app/views/passwords*` — password reset flow (generator).
- `app/controllers/registrations_controller.rb`,
  `app/views/registrations/new.html.erb` — sign-up (added; not part of the
  generator) with validation errors, rate limit, auto sign-in.
- `app/controllers/home_controller.rb`, `app/views/home/show.html.erb` —
  protected placeholder page (signed-in email + sign-out button).
- `app/controllers/application_controller.rb` — `include Authentication`
  (generator insert); `config/routes.rb` — session/registration/password
  resources, `root "home#show"`.
- `app/views/sessions/new.html.erb` — link to sign-up page.
- `app/channels/application_cable/connection.rb` — generator artifact
  (Rails 8 default wiring for `Current.user` in cables).
- `Gemfile`, `Gemfile.lock` — `bcrypt` uncommented (required by
  `has_secure_password`; justification: password hashing).
- `spec/models/user_spec.rb`, `spec/factories/users.rb`,
  `spec/requests/auth_{registrations,sessions,passwords,protection}_spec.rb`,
  `spec/support/auth_request_helpers.rb` — specs per the item's contract.
- `spec/rails_helper.rb` — uncommented the stock `spec/support` require line
  (needed to load the shared sign-in helper).
- `config/environments/test.rb` — `active_job.queue_adapter = :test`
  (application.rb pins `:sidekiq`; the test adapter is required for
  `have_enqueued_mail` and later job specs).
- `.rubocop.yml` — scoped `RSpec/MultipleExpectations` and
  `RSpec/ExampleLength` excludes for `spec/requests/**` (see deviations).

### Deviations from the contract

- `.rubocop.yml` is outside the item's allowed-files list. Reason: the
  rubocop-rspec defaults (Max 1 expectation, 5 lines) predate any request
  specs and make multi-step request flows (request → redirect → follow-up
  state) impossible to express. The cops remain enabled with relaxed
  thresholds for `spec/requests/**` only; model specs were restructured to
  comply. This is a scoped threshold adjustment, not a cop disable.
- `config/environments/test.rb` and `spec/rails_helper.rb` are outside the
  allowed-files list. Reasons: the `:test` queue adapter is required for the
  mailer assertion in the password-reset spec (Sidekiq would push to Redis in
  tests); the support-dir require is the stock commented-out line needed for
  the shared helper. Both are minimal and required by the item's validation.
- `app/channels/`, `app/models/current.rb`, `app/models/session.rb` are
  generator artifacts of the chosen built-in auth (the item's file list says
  "Built-in auth controllers+views"); `Current` is the documented T-02
  extension point.

### Validation

| Command | Result |
|---|---|
| `bin/rails db:migrate` | exit 0 — users + sessions created |
| `bin/rails db:migrate:down` ×2 then `db:migrate` | exit 0 — both migrations reversible |
| `bin/rails db:test:prepare` | exit 0 |
| `bundle exec rspec spec/models/user_spec.rb spec/requests` | exit 0 — 22 examples, 0 failures |
| `bundle exec rspec` | exit 0 — 24 examples, 0 failures |
| `bundle exec rubocop` | exit 0 — 50 files, no offenses |
| `bundle exec brakeman -q` | exit 0 — no warnings |
| `bundle exec bundler-audit check` | exit 0 — no vulnerabilities |
| Manual: `curl` register → logout → login flow | see manual-check steps; all pass |

Baseline comparison vs last commit (F-02, 1 passing spec): no pre-existing
failures; the suite grew to 24 examples, all green.

### Manual-check steps

1. Preconditions: PostgreSQL and Redis running locally (`pg_isready`,
   `redis-cli ping`); `bin/rails server` on port 3000.
2. Open `http://localhost:3000/` while signed out → redirected to the
   sign-in page (`/session/new`).
3. Click "Create an account", register with email + password (≥ 8 chars,
   matching confirmation) → redirected to `/` showing
   "Signed in as <email>".
4. Click "Sign out" → back on the sign-in page; reloading `/` redirects to
   sign-in again (session invalidated server-side and cookie cleared).
5. Sign in with the same credentials → redirected to `/` showing the email.
6. Sign in with a wrong password → generic message "Try another email
   address or password." (no user enumeration).
7. "Forgot password?" → submit the email → notice "Password reset
   instructions sent (if user with that email address exists)."; the email
   (via Sidekiq) links to a reset form; setting a new password signs all
   existing sessions out.
8. `psql -d bi_platform_development -c "SELECT password_digest FROM users
   WHERE email_address='...'"` → bcrypt digest (`$2a$…`), no plaintext.

### Open items / follow-ups

- Password-reset emails are delivered via Sidekiq (`deliver_later`); verify
  delivery in a running-worker setup during later ingestion items.
- `Current` currently holds only `session`/`user`; T-02 adds organization
  context there.
- CI green for this commit must be confirmed on the owner's next push
  (same caveat as F-02).
