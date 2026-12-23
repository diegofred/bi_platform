# BI Platform

Multi-tenant, self-service BI platform on Rails 8.x + PostgreSQL. See
`bi_platform_rails_plan.md` for the authoritative plan and
`implementation-items.md` for the implementation handoff.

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

5. Create and prepare the databases (uses your OS user as the PostgreSQL role):

   ```sh
   bin/rails db:create db:prepare
   ```

6. Start the web server:

   ```sh
   bin/rails server
   ```

7. In a second terminal, start the Sidekiq worker:

   ```sh
   bundle exec sidekiq
   ```

8. Verify the app: `curl localhost:3000/up` returns 200 with
   `{"status":"ok","postgresql":"ok","redis":"ok"}`.

9. Smoke-test the worker (console):

   ```sh
   bin/rails console
   > SmokeJob.perform_async
   ```

   The Sidekiq terminal logs `class=SmokeJob: processed` within a few seconds.

## Configuration

- `REDIS_URL` (default `redis://localhost:6379/0`) — Redis used by Sidekiq.
- Rails credentials: `config/credentials.yml.enc` with `config/master.key`
  (never committed). Edit with `bin/rails credentials:edit`.

## Cleanup

- Drop the local databases: `bin/rails db:drop`.
