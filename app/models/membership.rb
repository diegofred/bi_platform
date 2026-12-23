class Membership < ApplicationRecord
  ROLES = %w[owner admin analyst viewer].freeze
  STATUSES = %w[active invited disabled].freeze

  belongs_to :organization
  belongs_to :user

  enum :role, ROLES.index_by(&:itself), validate: true
  enum :status, STATUSES.index_by(&:itself), validate: true

  validates :role, presence: true
  validates :user_id, uniqueness: { scope: :organization_id }
end
