# frozen_string_literal: true

# H-06 — Backup and restore for the PostgreSQL instance (plan §22.3:
# automatic backups and periodic restore rehearsals). The archive is one
# pg_dump custom-format file covering every schema of the environment's
# database — the metadata (public) plus the runtime ingestion layers
# (raw/staging/analytics) — so a restore brings back the whole system state.
#
# Usage:
#   BACKUP_DIR=/var/backups/bi-platform bin/rails backups:dump
#   DUMP_FILE=tmp/backups/....dump bin/rails backups:verify
#   RESTORE_DATABASE=bi_platform_restore bin/rails backups:restore
#
# The restore task writes into an existing, empty database (a clean
# environment); it never touches the database Rails is connected to unless
# that is explicitly the target. The full rehearsed procedure lives in
# docs/operations.md.
namespace :backups do
  desc "Dump the current environment's database (all schemas) into BACKUP_DIR"
  task dump: :environment do
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    dir = ENV.fetch("BACKUP_DIR", "tmp/backups")
    FileUtils.mkdir_p(dir)
    file = File.join(dir, "#{config[:database]}_#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}.dump")

    run_pg_dump(config, file)
    puts "Backup written: #{file} (#{File.size(file)} bytes)"
  end

  desc "Verify a dump archive's table of contents (DUMP_FILE)"
  task verify: :environment do
    file = require_dump_file
    ok = system("pg_restore", "--list", file)
    abort("backups: pg_restore --list failed for #{file}") unless ok
    puts "Archive verified: #{file}"
  end

  desc "Restore DUMP_FILE into the existing, empty RESTORE_DATABASE"
  task restore: :environment do
    file = require_dump_file
    target = ENV.fetch("RESTORE_DATABASE")
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    if target == config[:database]
      abort("backups: refusing to restore over the connected database #{target}")
    end

    # --no-owner --role: the archive carries the dumping role's ownership;
    # the restoring role takes ownership so the app can serve the data.
    ok = system(
      pg_env(config),
      "pg_restore", *pg_connection_args(config),
      "--dbname", target,
      "--no-owner",
      *pg_role_args(config),
      file
    )
    abort("backups: pg_restore failed for #{file} into #{target}") unless ok
    puts "Restored #{file} into #{target}"
  end

  def run_pg_dump(config, file)
    ok = system(
      pg_env(config),
      "pg_dump", *pg_connection_args(config),
      "--format", "custom",
      "--file", file,
      config[:database].to_s
    )
    abort("backups: pg_dump failed; #{file} not written") unless ok
  end

  # The local development setup authenticates as the OS user over the Unix
  # socket (no host/username/password in database.yml), so the connection
  # arguments are only passed when the configuration actually carries them.
  def pg_connection_args(config)
    args = []
    args += [ "--host", config[:host].to_s ] if config[:host]
    args += [ "--port", config[:port].to_s ] if config[:port]
    args += [ "--username", config[:username].to_s ] if config[:username]
    args
  end

  def pg_role_args(config)
    config[:username] ? [ "--role", config[:username].to_s ] : []
  end

  def pg_env(config)
    config[:password] ? { "PGPASSWORD" => config[:password].to_s } : {}
  end

  def require_dump_file
    file = ENV["DUMP_FILE"]
    abort("backups: set DUMP_FILE=<path to a .dump archive>") if file.nil?
    abort("backups: DUMP_FILE #{file} does not exist") unless File.exist?(file)
    file
  end
end
