# Operations (H-06)

Deployment, backup/restore and rollback procedures for the BI platform.
Source requirements: plan §22 (deployment and infrastructure) and the
handoff's H-06 item. Staging target (owner decision, 2026-12-24): **a VPS
with Docker** — web + Sidekiq worker + PostgreSQL + Redis containers behind a
reverse proxy with TLS. The development environment stays on local system
services (owner decision, 2026-12-23); containerization is a
deployment-time concern only.

## 1. Topology (plan §22.2)

```
            ┌──────────── VPS (Docker) ────────────┐
Internet ──▶ proxy (Caddy, TLS 80/443)             │
            │   └─▶ web (Puma via thrust :3000)    │
            │        ├─▶ postgres :5432 (volume)   │
            │        └─▶ redis :6379               │
            │   worker (Sidekiq, same app image)   │
            └──────────────────────────────────────┘
```

| Service | Container | Notes |
|---|---|---|
| proxy | `caddy:2` | Terminates TLS; obtains/renews certificates automatically for `STAGING_DOMAIN`. Config: `deploy/Caddyfile`. |
| web | app image | Puma on :3000 (behind the proxy only). Health check: `curl /up` inside the container. |
| worker | app image | `bundle exec sidekiq`, same env as web. Health check: sidekiq process alive. |
| postgres | `postgres:17-alpine` | Metadata (public schema) + analytics layers (raw/staging/analytics schemas) in one database, plus the Rails 8 cache/cable databases. Named volume `postgres-data`. |
| redis | `redis:7-alpine` | Sidekiq queue only. |

Files: `Dockerfile`, `.dockerignore`, `deploy/docker-compose.staging.yml`,
`deploy/Caddyfile`, `deploy/env.staging.example`.

## 2. Environment variables and secret management (plan §22.3)

Secrets live in **`deploy/.env` on the host only** (gitignored; template:
`deploy/env.staging.example`). Nothing secret is committed; the repository
gate in §7 verifies it.

| Variable | Meaning |
|---|---|
| `STAGING_DOMAIN` | Domain Caddy terminates TLS for (`localhost` in a local rehearsal → internal certificate). |
| `POSTGRES_USER` | PostgreSQL role (default `bi_platform`). |
| `BI_PLATFORM_DATABASE_PASSWORD` | The database password — used by both PostgreSQL and Rails (same role). |
| `RAILS_MASTER_KEY` | Rails credentials master key (from `config/master.key`, which is gitignored). |
| `BI_PLATFORM_IMAGE` | Image tag to deploy; the rollback re-points this (§5). |

Non-secret configuration is `RAILS_ENV=production`, `REDIS_URL`
(`redis://redis:6379/0` inside the stack), and
`BI_PLATFORM_DATABASE_HOST=postgres` (read by `config/database.yml`'s
production block; unset it falls back to the local socket, so the file is
behavior-preserving outside containers).

Rails encrypted credentials (`config/credentials.yml.enc`) remain the store
for anything not expressible as an env var; edit with
`bin/rails credentials:edit`. The master key itself is transferred to the
host out of band (e.g. `scp`) and never enters the repository or the image:
the Dockerfile precompiles assets with `SECRET_KEY_BASE_DUMMY=1` and
`.dockerignore` excludes `config/master.key`.

## 3. Deploy procedure

```sh
# on the VPS, in the repository checkout
git pull                                  # or fetch the release tag
docker build -t bi-platform:staging .     # tag every release: bi-platform:<date|sha>
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env up -d

# controlled migrations (plan §22.3) — an explicit step, never on boot:
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env \
  run --rm web bin/rails db:prepare

# verify
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env ps
curl -s https://$STAGING_DOMAIN/up        # {"status":"ok","postgresql":"ok","redis":"ok"}
```

The `web` and `worker` services are healthy only after their health checks
pass (`start_period: 30s` covers boot + eager load). Health endpoint: `/up`
returns 200 only when PostgreSQL and Redis both respond.

Smoke test the worker after a deploy:

```sh
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env \
  run --rm web bin/rails runner "SmokeJob.perform_async"
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env \
  logs worker | tail      # expect "class=SmokeJob ... done"
```

## 4. Backup and restore (plan §22.3: automatic backups, periodic restore rehearsals)

The archive is one `pg_dump` custom-format file of the environment's whole
database — metadata plus the runtime `raw`/`staging`/`analytics` schemas —
produced by the `backups:*` rake tasks (they run `pg_dump`/`pg_restore` with
the environment's own connection configuration; `postgresql-client` is in
the image).

### 4.1 Backup

```sh
# inside the stack (writes to the container FS — mount a host dir in
# production, or run from a host checkout pointed at the same database):
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env \
  run --rm -v /var/backups/bi-platform:/rails/tmp/backups web \
  bin/rails backups:dump
# → tmp/backups/bi_platform_production_<UTC timestamp>.dump
```

Schedule: nightly (`cron` on the VPS running the command above), keep at
least 7 daily archives off-host (copy them off the VPS — e.g. object
storage or a second machine — a backup on the same disk is not a backup).
Retention: 30 days, per the MVP policy; revisit with the owner's retention
decision (plan §25.2 #5).

### 4.2 Restore into a clean environment (the rehearsed procedure)

```sh
# 1. Create an empty target database on the (new) host
createdb bi_platform_restore

# 2. Verify the archive's table of contents
DUMP_FILE=<path>.dump bin/rails backups:verify

# 3. Restore (refuses to target the database Rails is connected to)
DUMP_FILE=<path>.dump RESTORE_DATABASE=bi_platform_restore bin/rails backups:restore

# 4. Point the app at the restored database and verify it serves data
DATABASE_URL=postgres://localhost/bi_platform_restore bin/rails runner \
  'puts Organization.count'          # compare with the source database
DATABASE_URL=postgres://localhost/bi_platform_restore PORT=3001 bin/rails server
curl -s localhost:3001/up            # 200 {"status":"ok",...}
```

**Rehearsal record (2026-12-25, local):** dumped
`bi_platform_development` (96,698 bytes, custom format), verified the
archive (`pg_restore --list` OK), created the empty
`bi_platform_restore_rehearsal`, restored it
(`--no-owner --role bi_platform`... role omitted for the peer-auth local
setup), and served it: `orgs=7 users=1 datasets=3 reports=1`,
1 analytics table present, `/up` → 200 with `postgresql: ok`, root → 302 to
sign-in. The rehearsal is repeatable with exactly these commands.

## 5. Rollback (documented procedure, dry-run verified)

Two independent rollback axes; use the one matching the failure.

### 5.1 Application rollback (bad release)

```sh
# 1. Keep every release image on the host (never prune release tags):
docker images bi-platform

# 2. Point the stack at the previous release tag
sed -i "s|^BI_PLATFORM_IMAGE=.*|BI_PLATFORM_IMAGE=bi-platform:<previous-tag>|" deploy/.env

# 3. Recreate web + worker on the previous image (postgres/redis untouched)
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env up -d

# 4. Verify
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env ps
curl -s https://$STAGING_DOMAIN/up
```

**Dry-run record (2026-12-25, local):** the running image was retagged
`bi-platform:staging-previous`, `deploy/.env` re-pointed at it, `up -d`
recreated web + worker on the previous tag, both health checks passed and
`/up` returned 200 over TLS. The mechanics of the procedure are verified;
on the VPS only the tag names differ.

### 5.2 Data rollback (bad migration / data corruption)

```sh
# 1. Stop the writers so the corruption does not spread
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env stop worker web

# 2. Restore the last known-good backup into a clean database (§4.2)
createdb bi_platform_rollback
DUMP_FILE=<last-good>.dump RESTORE_DATABASE=bi_platform_rollback bin/rails backups:restore

# 3. Swap the databases (rename, keep the corrupted one for forensics)
psql -c "ALTER DATABASE bi_platform_production RENAME TO bi_platform_corrupted_<ts>"
psql -c "ALTER DATABASE bi_platform_rollback RENAME TO bi_platform_production"

# 4. Bring the stack back and verify
docker compose -f deploy/docker-compose.staging.yml --env-file deploy/.env start web worker
curl -s https://$STAGING_DOMAIN/up
```

If the bad release also shipped a migration, run
`bin/rails db:migrate` back to the previous version against the restored
database only after checking the migration is reversible
(`strong_migrations` guards the forward path; verify the `down` by hand).

## 6. Operational notes (plan §22.3)

- **Logs:** JSON structured logs to stdout (H-02), collected by the Docker
  json-file driver; `docker compose logs <service>` on the host. Ship them
  off-host when a log destination is chosen (post-MVP).
- **Metrics:** the H-02 metrics emission (query durations, job durations,
  Sidekiq queue depth) is in the logs; scrape/aggregate later.
- **Resource limits:** add `deploy.resources` limits per service when the
  VPS sizing is known (compose `mem_limit`/`cpus`); not invented before
  then.
- **Monitoring:** `/up` is the external health probe; the compose health
  checks are the internal ones. A dead worker surfaces as an unhealthy
  container and in the Sidekiq queue-depth metric.
- **Storage layers:** the analytics tables are runtime DDL inside the same
  PostgreSQL instance (recorded decision default, plan §25.2 #1) — they are
  part of every backup automatically because they live in the same database.
- **The vendored ECharts asset:** `vendor/javascript/echarts.min.js` is
  gitignored (README step 5); it must be present in the build context for
  `assets:precompile` inside the Docker build.

## 7. Secrets gate (H-06 AC 3)

Before every release:

```sh
bundle exec brakeman --no-progress && bundle exec bundler-audit
git grep -nE "(master\.key|BEGIN (RSA |EC )?PRIVATE KEY|password.{0,4}=.{0,4}['\"][^'\"]{8,})" \
  -- ':!spec' ':!docs' ':!*.md' || echo "clean"
git status --porcelain deploy/   # deploy/.env must never appear
```

`bi_connector_test_password` in the specs/runbook is a documented test
fixture (a fixed local-only role), not a secret.
