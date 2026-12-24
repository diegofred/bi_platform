# D-04 — Local MySQL test database for connector integration specs.
#
# Mirrors ConnectorTestDatabase (D-03) for the MySQL adapter: the handoff
# runs integration tests against the local system MySQL (owner decision,
# handoff §1.4 — no Docker). This module provisions, once per run, a
# dedicated database `bi_connector_test` and a dedicated user
# `bi_connector_reader` in the local instance, using the administrator
# connection of the local service (root over TCP; the admin password is the
# local development default, overridable via environment variables and not a
# production secret). The reader user only ever receives SELECT grants, so
# the privilege layer enforces read-only on top of the connector's own
# read-only session.
module MysqlConnectorTestDatabase
  DATABASE = "bi_connector_test"
  USER = "bi_connector_reader"
  PASSWORD = "bi_connector_test_password"
  HOST = "127.0.0.1"
  PORT = 3_306
  ITEM_COUNT = 25

  ADMIN_USER = ENV.fetch("BI_MYSQL_ADMIN_USER", "root")
  ADMIN_PASSWORD = ENV.fetch("BI_MYSQL_ADMIN_PASSWORD", "password")

  module_function

  def provision
    admin = admin_connection
    admin.query("CREATE DATABASE IF NOT EXISTS #{DATABASE}")
    ensure_user(admin)
    admin.close
  end

  # Recreates the fixture tables with deterministic data, provisioning the
  # database and user on first use. Called before the connector examples; the
  # connector itself is read-only, so the data it reads is exactly this
  # fixture.
  def reset
    provision unless @provisioned
    @provisioned = true
    conn = admin_connection
    conn.query("USE #{DATABASE}")
    conn.query("DROP TABLE IF EXISTS connector_items")
    conn.query("DROP TABLE IF EXISTS connector_lookup")
    conn.query(<<~SQL)
      CREATE TABLE connector_items (
        id INT AUTO_INCREMENT PRIMARY KEY,
        name VARCHAR(255) NOT NULL,
        amount INT NOT NULL,
        updated_at TIMESTAMP NOT NULL
      )
    SQL
    conn.query("CREATE TABLE connector_lookup (code VARCHAR(10) PRIMARY KEY, label VARCHAR(255) NOT NULL)")
    ITEM_COUNT.times do |i|
      conn.query("INSERT INTO connector_items (name, amount, updated_at) VALUES (" \
                 "'#{Mysql2::Client.escape("item #{i + 1}")}', #{(i + 1) * 10}, '2026-01-01 00:#{format('%02d', i)}:00')")
    end
    conn.query("INSERT INTO connector_lookup (code, label) VALUES ('ACTIVE', 'Active')")
    conn.query("GRANT SELECT ON #{DATABASE}.* TO '#{USER}'@'127.0.0.1'")
    conn.close
  end

  # Configuration/credentials shape a DataSource would carry (D-01):
  # configuration holds host/port/database, credentials hold user/password.
  def reader_configuration
    { "host" => HOST, "port" => PORT, "database" => DATABASE }
  end

  def reader_credentials
    { "username" => USER, "password" => PASSWORD }
  end

  def reader_options
    reader_configuration.merge(reader_credentials)
  end

  def admin_connection
    Mysql2::Client.new(
      host: HOST,
      port: PORT,
      username: ADMIN_USER,
      password: ADMIN_PASSWORD,
      connect_timeout: 5,
      database_timezone: :utc
    )
  end

  def ensure_user(admin)
    admin.query("CREATE USER IF NOT EXISTS '#{USER}'@'127.0.0.1' IDENTIFIED BY '#{PASSWORD}'")
    admin.query("ALTER USER '#{USER}'@'127.0.0.1' IDENTIFIED BY '#{PASSWORD}'")
  end
end
