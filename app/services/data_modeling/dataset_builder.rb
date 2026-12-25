module DataModeling
  # S-04 — Builds and refreshes the analytics table of a dataset (plan §7.3,
  # recorded default: materialized table on dataset save + scheduled refresh
  # when refresh_interval is set). The materialization works from the
  # dataset's current DatasetVersion snapshots — the reproducibility contract
  # S-01 established — so a version always materializes to the same table
  # shape regardless of later definition edits.
  #
  # Storage conventions (I-03): the staging table is
  # staging.ds<dataset_id>_v<version>, typed from the version's schema
  # snapshot; the published table is analytics.ds<dataset_id> and is swapped
  # with the same atomic in-place pattern BatchPublisher uses (DELETE+INSERT
  # under an ACCESS EXCLUSIVE lock, CREATE TABLE ... LIKE on first publish),
  # so a concurrent reader sees either the old or the new content and a
  # failed build never replaces valid analytics data (plan §19.2 case 5).
  #
  # Joins (the recorded S-04 rule): a definition referencing more than one
  # source table is joined pairwise (in snapshot order) along the
  # organization's active dataset relationships. A relationship joins the
  # pair only when its endpoints' definitions reference the respective
  # tables, its keys exist in both tables' columns and are type-compatible
  # (RelationshipResolver), and the traversal does not fan out the left
  # table's rows (the recorded S-03 rule). Zero or several candidate
  # relationships are refused — the MVP has no join search.
  #
  # Every attempt is recorded as a DatasetMaterialization event, created
  # before the build transaction so a failure is visible even though the
  # build itself rolls back.
  class DatasetBuilder
    BuildError = Class.new(StandardError)

    # Distinct advisory-lock namespace from DiscoverDataSourceSchemaJob
    # (source_id + 1_000_000): concurrent materializations of the same
    # dataset serialize instead of racing on the shared staging table.
    LOCK_KEY_OFFSET = 2_000_000

    def initialize(dataset)
      @dataset = dataset
    end

    # Builds the dataset's analytics table from its current version and
    # returns the qualified table name. Raises BuildError with a safe,
    # actionable message on any failure; the previous analytics content is
    # never touched in that case.
    def materialize!
      raise BuildError, "view datasets are queried live and are not materialized" unless dataset.materialized_table?

      version = dataset.dataset_versions.find_by(version: dataset.current_version)
      raise BuildError, "the dataset has no version to materialize" if version.nil?

      event = DatasetMaterialization.create!(
        dataset: dataset, dataset_version: version.version, status: "running", started_at: Time.current
      )
      written = build_version!(version)
      event.update!(status: "succeeded", records_written: written, completed_at: Time.current)
      # Q-05 — a successful publish replaced the analytics content without a
      # definition change, so the dataset's cached results are stale: drop
      # them (plan §14.1 invalidation on materialization publish).
      QueryEngine::CacheManager.invalidate_dataset!(dataset)
      published_table
    rescue BuildError => e
      record_failure!(event, e)
      raise
    rescue StandardError => e
      error = BuildError.new(e.message.first(500))
      record_failure!(event, error)
      raise error
    end

    private

    attr_reader :dataset

    # One transaction holds the advisory lock, the staging build and the
    # swap: everything commits together or rolls back together, so a failed
    # build leaves no staging table behind and never touches the published
    # table (plan §5.2).
    def build_version!(version)
      tables = resolve_source_tables!(version)
      # The flattened field list is validated before any SQL is built, so a
      # duplicate field name fails with an actionable message instead of a
      # database error.
      columns = flattened_columns(tables)
      plans = join_plans!(version, tables)
      connection.transaction do
        connection.execute("SELECT pg_advisory_xact_lock(#{connection.quote(lock_key)})")
        staging = create_staging_table!(version, columns)
        written = load_staging!(staging, tables, plans, columns)
        swap_into_analytics!(staging)
        mark_active!
        written
      end
    end

    def lock_key
      dataset.id + LOCK_KEY_OFFSET
    end

    def published_table
      # One analytics table per dataset, stable across refreshes; the ds
      # prefix keeps dataset tables apart from the ingestion tables
      # (analytics.dt<data_table_id>, I-03).
      Ingestion::SchemaManager.validate_qualified_name!("analytics.ds#{dataset.id}")
    end

    # The version's snapshot tables, resolved to the organization's own
    # DataTables (tenant-scoped: a snapshot id pointing at another
    # organization's table resolves to nothing and fails safely).
    def resolve_source_tables!(version)
      entries = version.schema_snapshot["tables"]
      raise BuildError, "the version has no source tables to materialize" if entries.blank?

      entries.map do |entry|
        table = find_source_table(entry)
        columns = Array(entry["columns"])
        raise BuildError, "source table #{entry['name']} has no column metadata" if columns.empty?

        # The analytics content of every source table must exist before the
        # build starts; a missing table is an ingestion problem, not a SQL
        # error, and is reported as one.
        unless Ingestion::SchemaManager.table_exists?(Ingestion::SchemaManager.analytics_table_name(table))
          raise BuildError, "source table #{entry['name']} has not been ingested yet"
        end

        { table: table, name: entry["name"], columns: columns }
      end
    end

    def find_source_table(entry)
      scope = DataTable.where(organization_id: dataset.organization_id)
      table =
        if entry["id"].present?
          scope.find_by(id: Integer(entry["id"]))
        else
          # Snapshots recorded before the id was part of the snapshot shape
          # fall back to the table name; an ambiguous name fails safely.
          matches = scope.where(table_name: entry["name"])
          raise BuildError, "source table #{entry['name']} is ambiguous (several tables of this organization share the name)" if matches.size > 1

          matches.first
        end
      raise BuildError, "source table #{entry['name']} has not been ingested yet" if table.nil?

      table
    end

    def join_plans!(version, tables)
      return [] if tables.size == 1

      relationships = DatasetRelationship.active.where(organization_id: dataset.organization_id).to_a
      tables.each_cons(2).map { |left, right| plan_for_pair!(relationships, left, right) }
    end

    def plan_for_pair!(relationships, left, right)
      candidates = relationships.filter_map { |relationship| orientation(relationship, left, right) }
      if candidates.empty?
        raise BuildError,
              "no validated relationship joins source table #{left[:name]} to #{right[:name]} " \
              "(multi-table datasets are joined along active dataset relationships only)"
      end
      if candidates.size > 1
        raise BuildError,
              "the join between source tables #{left[:name]} and #{right[:name]} is ambiguous " \
              "(more than one active relationship connects them)"
      end

      candidates.first
    end

    # A relationship joins (left, right) when its endpoints' definitions
    # reference the respective tables and its keys resolve on both sides.
    # The fan-out check uses the dataset referencing the left table as the
    # base (the recorded S-03 rule: a traversal that would multiply the
    # base's rows is refused).
    def orientation(relationship, left, right)
      if definition_table_ids(relationship.dataset).include?(left[:table].id) &&
         definition_table_ids(relationship.related_dataset).include?(right[:table].id)
        key_plan(left, relationship.source_key, right, relationship.target_key, relationship, relationship.dataset_id)
      elsif definition_table_ids(relationship.dataset).include?(right[:table].id) &&
            definition_table_ids(relationship.related_dataset).include?(left[:table].id)
        key_plan(left, relationship.target_key, right, relationship.source_key, relationship,
                 relationship.related_dataset_id)
      end
    end

    def key_plan(left, left_key, right, right_key, relationship, base_dataset_id)
      left_key = left_key.to_s
      right_key = right_key.to_s
      return nil unless column_of(left, left_key) && column_of(right, right_key)
      return nil unless RelationshipResolver.keys_type_compatible?(column_of(left, left_key)["type"],
                                                                   column_of(right, right_key)["type"])
      return nil if RelationshipResolver.fans_out?(relationship, base_dataset_id)

      { left_key: left_key, right_key: right_key }
    end

    def definition_table_ids(target)
      return [] unless target.is_a?(Dataset)

      target.definition_source_table_ids
    end

    def column_of(table, name)
      table[:columns].find { |column| column["name"] == name }
    end

    # The materialized columns are the version's schema snapshot fields, in
    # snapshot order. A field name shared by two source tables is ambiguous
    # for the flattened table shape and is refused (the MVP has no column
    # prefixing).
    def flattened_columns(tables)
      tables.flat_map { |table| table[:columns] }.tap do |columns|
        names = columns.map { |column| column["name"] }
        duplicate = names.tally.find { |_, count| count > 1 }&.first
        raise BuildError, "field \"#{duplicate}\" exists in more than one source table and is ambiguous" if duplicate
      end
    end

    def create_staging_table!(version, columns)
      definitions = columns.map do |column|
        "#{connection.quote_column_name(validate_identifier!(column["name"]))} " \
          "#{Ingestion::SchemaManager.pg_type(column["type"])}#{column["nullable"] == false ? " NOT NULL" : ""}"
      end
      name = staging_table_name(version)
      connection.execute("CREATE TABLE #{connection.quote_table_name(name)} (#{definitions.join(', ')})")
      name
    end

    def staging_table_name(version)
      Ingestion::SchemaManager.validate_qualified_name!("staging.ds#{dataset.id}_v#{version.version}")
    end

    def load_staging!(staging, tables, plans, columns)
      column_names = columns.map { |column| validate_identifier!(column["name"]) }
      columns_sql = column_names.map { |name| connection.quote_column_name(name) }.join(", ")
      connection.execute(
        "INSERT INTO #{connection.quote_table_name(staging)} (#{columns_sql}) #{select_sql(tables, plans)}"
      )
      connection.select_value("SELECT count(*) FROM #{connection.quote_table_name(staging)}").to_i
    end

    def select_sql(tables, plans)
      selects = tables.each_with_index.flat_map do |table, index|
        table[:columns].map do |column|
          name = validate_identifier!(column["name"])
          "t#{index}.#{connection.quote_column_name(name)} AS #{connection.quote_column_name(name)}"
        end
      end
      from = "FROM #{quoted_source_table(tables.first)} AS t0"
      joins = plans.each_with_index.map do |plan, index|
        right = index + 1
        "INNER JOIN #{quoted_source_table(tables[right])} AS t#{right} " \
          "ON t#{index}.#{connection.quote_column_name(plan[:left_key])} " \
          "= t#{right}.#{connection.quote_column_name(plan[:right_key])}"
      end
      "SELECT #{selects.join(', ')} #{from} #{joins.join(' ')}"
    end

    def quoted_source_table(table)
      Ingestion::SchemaManager.quoted_table_name(Ingestion::SchemaManager.analytics_table_name(table[:table]))
    end

    # The I-03 atomic swap (BatchPublisher#swap_publish! pattern): the
    # content is replaced in place under an ACCESS EXCLUSIVE lock, so the
    # relation never disappears and a concurrent reader sees either the old
    # or the new content — never a partial batch.
    def swap_into_analytics!(staging)
      target = Ingestion::SchemaManager.quoted_table_name(published_table)
      if Ingestion::SchemaManager.table_exists?(published_table)
        connection.execute("LOCK TABLE #{target} IN ACCESS EXCLUSIVE MODE")
        connection.execute("DELETE FROM #{target}")
      else
        connection.execute(
          "CREATE TABLE #{target} (LIKE #{connection.quote_table_name(staging)} INCLUDING ALL)"
        )
      end
      connection.execute("INSERT INTO #{target} SELECT * FROM #{connection.quote_table_name(staging)}")
      # H-05 — the published dataset table is indexed on the dimensions the
      # semantic layer filters and groups by, so dashboard queries hit
      # indexed columns instead of sequential scans (AC 1). One index per
      # dimension, named by the dimension's position: deterministic and
      # collision-free across refreshes.
      Ingestion::SchemaManager.ensure_analytics_indexes!(published_table, dimension_index_specs)
      connection.execute("DROP TABLE #{connection.quote_table_name(staging)}")
    end

    def dimension_index_specs
      dataset.dimensions.where(filterable: true).or(dataset.dimensions.where(groupable: true))
             .order(:position).filter_map do |dimension|
        next if dimension.field_name.blank?

        { columns: [ dimension.field_name ], name: "idx_ds#{dataset.id}_d#{dimension.position}" }
      end
    end

    def mark_active!
      dataset.update!(status: "active") unless dataset.active?
    end

    def record_failure!(event, error)
      return if event.nil?

      event.update!(status: "failed", error: error.message.first(2_000), completed_at: Time.current)
    end

    def validate_identifier!(name)
      Ingestion::SchemaManager.validate_identifier!(name)
    end

    def connection
      ActiveRecord::Base.connection
    end
  end
end
