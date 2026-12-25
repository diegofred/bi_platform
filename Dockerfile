# H-06 — staging/production image (plan §22: web + worker topology, the
# containerized deployment target decided 2026-12-24: VPS with Docker).
# Multi-stage: compile gems and precompile assets in a builder, ship only
# the runtime libraries in the final image. Migrations are NOT run on boot
# (plan §22.3: controlled migrations) — run `bin/rails db:prepare` as an
# explicit deploy step (docs/operations.md).

ARG RUBY_VERSION=3.4.13
FROM ruby:${RUBY_VERSION}-slim AS builder

RUN apt-get update -qq && apt-get install -y --no-install-recommends \
    build-essential git libyaml-dev libpq-dev libmariadb-dev pkg-config \
  && rm -rf /var/lib/apt/lists/*

ENV BUNDLE_WITHOUT="development:test" \
    BUNDLE_DEPLOYMENT=1 \
    BUNDLE_JOBS=4 \
    BUNDLE_RETRY=3

WORKDIR /rails
COPY Gemfile Gemfile.lock ./
RUN bundle install && rm -rf ~/.bundle "${BUNDLE_PATH}"/ruby/*/cache

COPY . .

# Precompile with a dummy key: the real RAILS_MASTER_KEY is injected at
# runtime only, never baked into the image.
RUN SECRET_KEY_BASE_DUMMY=1 RAILS_ENV=production bin/rails assets:precompile

FROM ruby:${RUBY_VERSION}-slim

# Runtime shared libraries (pg, mysql2), the PostgreSQL client (the
# backups:* rake tasks run pg_dump/pg_restore inside the container), curl
# (container health checks) and procps (the worker health check).
RUN apt-get update -qq && apt-get install -y --no-install-recommends \
    libpq5 libmariadb3 postgresql-client curl procps \
  && rm -rf /var/lib/apt/lists/*

ENV RAILS_ENV=production \
    RAILS_LOG_LEVEL=info \
    PORT=3000 \
    BUNDLE_WITHOUT="development:test" \
    BUNDLE_DEPLOYMENT=1

WORKDIR /rails
COPY --from=builder /usr/local/bundle /usr/local/bundle
COPY --from=builder /rails /rails

RUN groupadd --system rails && useradd --system --gid rails --create-home rails \
  && chown -R rails:rails /rails /usr/local/bundle
USER rails

EXPOSE 3000
CMD ["bin/thrust", "bin/rails", "server"]
