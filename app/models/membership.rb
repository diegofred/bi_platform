class Membership < ApplicationRecord
  ROLES = %w[owner admin analyst viewer].freeze
  STATUSES = %w[active invited disabled].freeze

  belongs_to :organization
  belongs_to :user

  enum :role, ROLES.index_by(&:itself), validate: true
  enum :status, STATUSES.index_by(&:itself), validate: true

  validates :role, presence: true
  validates :user_id, uniqueness: { scope: :organization_id }
  validate :organization_keeps_an_active_owner, on: :update
  before_destroy :refuse_removing_the_last_active_owner

  private

    # The organization must keep at least one active owner: refuse any change
    # (an active owner's role or status moving away from active owner) that
    # would leave none. Ownership transfer works because granting owner to
    # another member happens first, leaving at least one active owner at
    # every accepted state. Creating a membership never removes an owner.
    def organization_keeps_an_active_owner
      return unless was_active_owner?
      return unless losing_active_owner?
      return if other_active_owners.exists?

      errors.add(:base, "the organization must keep at least one active owner")
    end

    def refuse_removing_the_last_active_owner
      return unless active_owner?
      return if other_active_owners.exists?

      errors.add(:base, "the organization must keep at least one active owner")
      throw :abort
    end

    # The membership was an active owner before the in-flight change (for an
    # unchanged persisted record this equals its current state).
    def was_active_owner?
      role_was == "owner" && status_was == "active"
    end

    def active_owner?
      owner? && status == "active"
    end

    def losing_active_owner?
      (role_changed? && role != "owner") || (status_changed? && status != "active")
    end

    def other_active_owners
      organization.memberships.active.owner.where.not(id: id)
    end
end
