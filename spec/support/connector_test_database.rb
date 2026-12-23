# D-03 — Local PostgreSQL test database for connector integration specs.
#
# The handoff runs integration tests against the local system PostgreSQL
# (owner decision, handoff §1.4 — no Docker). This module provisions, once per
# run, a dedicated database `bi_connector_test` and a dedicated role
# `bi_connector_reader` in the local instance, using the administrator
# connection available to the host user (peer authentication). The role
# password is a fixed test fixture, not a secret; the role only ever receives
# SELECT grants.
module ConnectorTestDatabase
  DATABASE = "bi_connector_test"
  ROLE = "bi_connector_reader"
  PASSWORD = "bi_connector_test_password"
  HOST = "127.0.0.1"
  PORT = 5_432
  ITEM_COUNT = 25

  module_function

  def provision
    admin = PG.connect(dbname: "postgres")
    ensure_role(admin)
    ensure_database(admin)
    admin.close
  end

  # Recreates the fixture tables with deterministic data, provisioning the
  # database and role on first use. Called before the connector examples; the
  # connector itself is read-only, so the data it reads is exactly this
  # fixture.
  def reset
    provision unless @provisioned
    @provisioned = true
    conn = PG.connect(dbname: DATABASE)
    conn.exec("DROP TABLE IF EXISTS connector_items")
    conn.exec("DROP TABLE IF EXISTS connector_lookup")
    conn.exec(<<~SQL)
      CREATE TABLE connector_items (
        id serial PRIMARY KEY,
        name text NOT NULL,
        amount integer NOT NULL,
        updated_at timestamp NOT NULL
      )
    SQL
    conn.exec("CREATE TABLE connector_lookup (code text PRIMARY KEY, label text NOT NULL)")
    ITEM_COUNT.times do |i|
      conn.exec_params(
        "INSERT INTO connector_items (name, amount, updated_at) VALUES ($1, $2, $3)",
        [ "item #{i + 1}", (i + 1) * 10, Time.utc(2026, 1, 1) + i * 60 ]
      )
    end
    conn.exec_params("INSERT INTO connector_lookup (code, label) VALUES ($1, $2)", %w[ACTIVE Active])
    conn.exec("GRANT USAGE ON SCHEMA public TO #{ROLE}")
    conn.exec("GRANT SELECT ON ALL TABLES IN SCHEMA public TO #{ROLE}")
    conn.close
  end

  # Configuration/credentials shape a DataSource would carry (D-01):
  # configuration holds host/port/database, credentials hold user/password.
  def reader_configuration
    { "host" => HOST, "port" => PORT, "database" => DATABASE }
  end

  def reader_credentials
    { "username" => ROLE, "password" => PASSWORD }
  end

  def reader_options
    reader_configuration.merge(reader_credentials)
  end

  def ensure_role(admin)
    exists = admin.exec("SELECT 1 FROM pg_roles WHERE rolname = $1", [ ROLE ]).ntuples.positive?
    if exists
      admin.exec("ALTER ROLE #{ROLE} WITH LOGIN PASSWORD '#{PASSWORD}'")
    else
      admin.exec("CREATE ROLE #{ROLE} LOGIN PASSWORD '#{PASSWORD}'")
    end
  end

  def ensure_database(admin)
    exists = admin.exec("SELECT 1 FROM pg_database WHERE datname = $1", [ DATABASE ]).ntuples.positive?
    admin.exec("CREATE DATABASE #{DATABASE} OWNER #{ROLE}") unless exists
    admin.exec("GRANT CONNECT ON DATABASE #{DATABASE} TO #{ROLE}")
  end
end
