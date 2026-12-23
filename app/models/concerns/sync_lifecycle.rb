# I-02 — Shared lifecycle of SyncJob and IngestionBatch (plan §7.2/§9.2):
# pending → running → succeeded/failed/cancelled. Transitions are enforced
# (invalid ones raise), completed_at exists only on terminal states, and
# started_at is stamped when the record starts running.
module SyncLifecycle
  extend ActiveSupport::Concern

  STATUSES = %w[pending running succeeded failed cancelled].freeze
  TERMINAL_STATUSES = %w[succeeded failed cancelled].freeze
  ALLOWED_TRANSITIONS = {
    "pending" => %w[running cancelled],
    "running" => %w[succeeded failed cancelled],
    "succeeded" => [],
    "failed" => [],
    "cancelled" => []
  }.freeze

  class InvalidTransitionError < StandardError; end

  included do
    enum :status, STATUSES.index_by(&:itself), validate: true, default: "pending"
    validate :validate_completed_at_only_on_terminal
  end

  def start!(at: Time.current)
    transition_to!(:running, at: at)
  end

  def transition_to!(new_status, at: Time.current)
    new_status = new_status.to_s
    unless ALLOWED_TRANSITIONS.fetch(status, []).include?(new_status)
      raise InvalidTransitionError,
            "#{self.class.model_name.singular} cannot transition from #{status} to #{new_status}"
    end

    self.status = new_status
    self.started_at = at if new_status == "running" && started_at.nil?
    self.completed_at = TERMINAL_STATUSES.include?(new_status) ? at : nil
    save!
    self
  end

  def terminal?
    TERMINAL_STATUSES.include?(status)
  end

  private

    def validate_completed_at_only_on_terminal
      return if completed_at.nil? || terminal?

      errors.add(:completed_at, "can only be set on a terminal status")
    end
end
