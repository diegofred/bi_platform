class Organization < ApplicationRecord
  has_many :memberships, dependent: :destroy
  has_many :users, through: :memberships
  has_many :data_sources, dependent: :destroy

  validates :name, presence: true
  validates :slug, presence: true, uniqueness: true,
                   format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/,
                             message: "must be URL-safe (lowercase letters, digits and dashes)" }

  before_validation :generate_slug, if: -> { slug.blank? }

  # Creates the organization and makes +user+ its Owner in one atomic step
  # (T-01 acceptance criterion 1). Returns false with errors populated on
  # self when anything fails; nothing is persisted on failure.
  def save_with_owner(user)
    transaction do
      save!
      memberships.create!(user: user, role: :owner, status: :active)
      true
    end
  rescue ActiveRecord::RecordInvalid
    false
  end

  private

  def generate_slug
    base = name.to_s.parameterize.presence
    return if base.blank?

    candidate = base
    suffix = 1
    candidate = "#{base}-#{suffix += 1}" while Organization.exists?(slug: candidate)
    self.slug = candidate
  end
end
