module QueryEngine
  # Q-02 — resolution failures carry a stable code the API surfaces (plan
  # §15), the same convention Definition::Malformed established. Resolvers
  # run after Validator, so most codes here are defense in depth: a payload
  # that passed validation can still hit metadata that changed underneath it.
  class ResolutionError < StandardError
    attr_reader :code

    def initialize(code, message)
      @code = code
      super(message)
    end
  end

  # Q-02 AC 3 — the field-level permission hook. Every resolver invokes it
  # for the dataset and for each field it resolves; the default allows
  # everything, and the Q-04 execution path passes the Pundit-backed
  # authorizer so dataset and field authorization are enforced before any
  # SQL is built (plan §11.4).
  class FieldAuthorizer
    ALLOW_ALL = new

    def dataset_authorized?(_dataset) = true

    def field_authorized?(_field) = true
  end

  # Q-02 — resolves the definition's dataset against organization metadata:
  # the tenant-scoped Dataset, its current immutable DatasetVersion, and the
  # physical query target — the materialized analytics table
  # (analytics.ds<id>, S-04) or, for view datasets, the organization's own
  # source tables the version snapshot records (RelationshipResolver joins
  # those at query time). The dataset is resolved inside the caller's
  # organization only, never from a client-sent id (T-02 rule).
  class DatasetResolver
    Resolution = Struct.new(:dataset, :version, :target, keyword_init: true)
    Target = Struct.new(:kind, :table, :tables, keyword_init: true)
    SourceTable = Struct.new(:table, :name, :columns, keyword_init: true)

    class << self
      def resolve(definition, organization:, authorizer: FieldAuthorizer::ALLOW_ALL)
        dataset = organization.datasets.find_by(slug: definition.dataset)
        raise ResolutionError.new(:unknown_dataset,
                                  %("#{definition.dataset}" does not exist in this organization)) unless dataset
        unless authorizer.dataset_authorized?(dataset)
          raise ResolutionError.new(:dataset_not_authorized,
                                    %("the dataset "#{definition.dataset}" is not authorized for this user"))
        end

        version = dataset.dataset_versions.find_by(version: dataset.current_version)
        raise ResolutionError.new(:dataset_has_no_version,
                                  "the dataset has no version to resolve against") unless version

        Resolution.new(dataset: dataset, version: version, target: build_target(dataset, version))
      end

      private

      def build_target(dataset, version)
        if dataset.materialized_table?
          Target.new(kind: :materialized, table: analytics_table(dataset))
        else
          Target.new(kind: :view, tables: resolve_source_tables(dataset, version))
        end
      end

      # One analytics table per dataset, stable across refreshes (S-04).
      def analytics_table(dataset)
        Ingestion::SchemaManager.validate_qualified_name!("analytics.ds#{dataset.id}")
      end

      # The version's snapshot tables, resolved to the organization's own
      # DataTables (tenant-scoped: a snapshot id pointing at another
      # organization's table resolves to nothing and fails safely).
      def resolve_source_tables(dataset, version)
        entries = version.schema_snapshot["tables"]
        raise ResolutionError.new(:dataset_has_no_source_tables,
                                  "the dataset has no source tables to query") if entries.blank?

        entries.map do |entry|
          columns = Array(entry["columns"])
          raise ResolutionError.new(:source_table_has_no_columns,
                                    "source table #{entry['name']} has no column metadata") if columns.empty?

          SourceTable.new(table: find_source_table(dataset, entry), name: entry["name"], columns: columns)
        end
      end

      def find_source_table(dataset, entry)
        scope = DataTable.where(organization_id: dataset.organization_id)
        table =
          if entry["id"].to_s.match?(/\A\d+\z/)
            scope.find_by(id: Integer(entry["id"]))
          else
            # Snapshots recorded before the id was part of the snapshot shape
            # fall back to the table name; an ambiguous name fails safely.
            matches = scope.where(table_name: entry["name"])
            raise ResolutionError.new(:ambiguous_source_table,
                                      "source table #{entry['name']} is ambiguous " \
                                      "(several tables of this organization share the name)") if matches.size > 1

            matches.first
          end
        raise ResolutionError.new(:source_table_missing,
                                  "source table #{entry['name']} is not available for querying") if table.nil?

        table
      end
    end
  end
end
