# S-01 — A dataset (plan §7.3 datasets, §10): the versioned modeling unit
# analysts build on top of ingested analytics tables. The `definition` JSONB
# is the modeling contract; every definition change appends an immutable
# DatasetVersion (versioning is the reproducibility contract plan §10.2
# requires), and `current_version` always points at the newest one.
#
# Tenant rule (plan §6.3): a dataset may only reference source tables of its
# own organization — the definition is validated against the organization's
# DataTables, so a forged id pointing at another org's analytics table is
# rejected before anything is persisted.
class Dataset < ApplicationRecord
  # S-04 recorded default (plan §25.2 #2): materialized table on save, with
  # scheduled refresh when refresh_interval is set. "view" stays available
  # as the live-query strategy.
  MATERIALIZATION_STRATEGIES = %w[materialized_table view].freeze
  STATUSES = %w[draft active stale].freeze

  belongs_to :organization
  # delete_all: versions are immutable (readonly), so the standard destroy
  # cascade would raise; deleting them outright is the documented behavior —
  # deleting a dataset removes its history with it.
  has_many :dataset_versions, dependent: :delete_all
  # S-02 — the semantic vocabulary built on the dataset; both derive their
  # organization from the dataset, so the cascade is a plain destroy.
  has_many :dimensions, dependent: :destroy
  has_many :metrics, dependent: :destroy
  # S-03 — the validated join contract the dataset anchors, in either
  # direction; a relationship is meaningless without its endpoints, so
  # deleting a dataset removes both sides instead of failing the FKs.
  has_many :dataset_relationships, dependent: :destroy
  has_many :incoming_dataset_relationships, class_name: "DatasetRelationship",
           foreign_key: :related_dataset_id, dependent: :destroy,
           inverse_of: :related_dataset
  # S-04 — the materialization history; a dataset's events die with it.
  has_many :dataset_materializations, dependent: :destroy

  enum :materialization_strategy, MATERIALIZATION_STRATEGIES.index_by(&:itself),
       validate: true, default: "materialized_table"
  enum :status, STATUSES.index_by(&:itself), validate: true, default: "draft"

  validates :name, presence: true
  validates :slug, presence: true,
                   uniqueness: { scope: :organization_id, case_sensitive: false },
                   format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/,
                             message: "must be URL-safe (lowercase letters, digits and dashes)" }
  validate :validate_definition

  # The definition is stored with string keys, so a symbol-keyed Hash from
  # Ruby callers and a parsed JSON payload are the same state on disk.
  before_validation do
    self.definition = {} if definition.nil?
    self.definition = definition.stringify_keys if definition.is_a?(Hash)
  end
  before_validation :generate_slug, if: -> { slug.blank? }

  # The user the controller attributes the change to; stored on the versions
  # (created_by_id), never trusted from client input.
  attr_accessor :created_by

  # Version 1 is written in the same transaction as the dataset itself, so a
  # dataset without its first snapshot can never exist (AC 1).
  after_create :record_initial_version
  # Any definition change bumps current_version and appends a new immutable
  # version; unrelated updates (description, name) do not (AC 2).
  after_update :record_version_on_definition_change, if: :saved_change_to_definition?

  # The source tables the definition references, resolved server-side.
  def source_tables
    DataTable.where(id: definition_source_table_ids, organization_id: organization_id)
  end

  # S-04 — the definition's source table ids as integers (empty when absent
  # or malformed). Public because the materialization builder resolves the
  # datasets a relationship's endpoints reference through it.
  def definition_source_table_ids
    Array(definition["source_tables"]).map { |id| Integer(id) }
  rescue TypeError, ArgumentError
    []
  end

  # The form's JSON textarea content: empty for a pristine draft, pretty
  # JSON once a definition exists.
  def definition_json_for_form
    definition.blank? ? "" : JSON.pretty_generate(definition)
  end

  private

    def validate_definition
      unless definition.is_a?(Hash)
        return errors.add(:definition, "must be an object")
      end

      ids = definition["source_tables"]
      return if ids.blank?

      unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) || id.to_s.match?(/\A\d+\z/) }
        return errors.add(:definition, "source_tables must be an array of table ids")
      end

      found = DataTable.where(organization_id: organization_id, id: ids.map { |id| Integer(id) }).count
      errors.add(:definition, "references a table outside this organization") if found != ids.uniq.size
    end

    def generate_slug
      base = name.to_s.parameterize.presence
      return if base.blank?

      candidate = base
      suffix = 1
      candidate = "#{base}-#{suffix += 1}" while organization && Dataset.exists?(organization_id: organization_id, slug: candidate)
      self.slug = candidate
    end

    def record_initial_version
      append_version!
    end

    def record_version_on_definition_change
      append_version!
      mark_stale_on_definition_change
      # Q-05 — a definition change invalidates the dataset's cached query
      # results (plan §14.1). The version bump alone already moves every
      # cache key; the explicit delete keeps no unreachable entries alive
      # until the TTL. Redis failures degrade to a no-op (the engine works
      # uncached), never to a failed update.
      QueryEngine::CacheManager.invalidate_dataset!(self)
    end

    # Appends the next immutable version inside the caller's transaction; a
    # failure here rolls the dataset change back (no unversioned state).
    def append_version!
      number = current_version + 1
      versions = definition_source_table_ids
      snapshot = DataTable.where(organization_id: organization_id, id: versions).order(:id).map do |table|
        # S-04 — the snapshot carries the DataTable id, so the materialization
        # builder resolves the exact analytics table even when several tables
        # of the organization share a name.
        { "id" => table.id, "name" => table.table_name, "columns" => table.columns_metadata }
      end
      dataset_versions.create!(
        organization_id: organization_id,
        version: number,
        definition_snapshot: definition,
        schema_snapshot: { "tables" => snapshot },
        created_by: created_by
      )
      update_column(:current_version, number)
    end

    # S-04 AC 3 — a definition change invalidates the materialized content:
    # an active dataset becomes stale and requires re-materialization before
    # queries use the new fields (the executor gate lands with Q-04). A
    # dataset that was never materialized stays draft — there is no content
    # to go stale.
    def mark_stale_on_definition_change
      update_column(:status, "stale") if status == "active"
    end
end
