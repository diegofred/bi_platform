require "ipaddr"

class Organization < ApplicationRecord
  has_many :memberships, dependent: :destroy
  has_many :users, through: :memberships
  has_many :data_sources, dependent: :destroy
  # S-01 — datasets are organization-owned; their rows go away with the org.
  has_many :datasets, dependent: :destroy
  # R-01 — reports are organization-owned through their dataset; both the
  # model validation and the composite foreign key keep the pair consistent.
  has_many :reports, dependent: :destroy
  # R-05 — dashboards are organization-owned; their widgets go away with
  # the dashboard (and the org).
  has_many :dashboards, dependent: :destroy

  validates :name, presence: true
  validates :slug, presence: true, uniqueness: true,
                   format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/,
                             message: "must be URL-safe (lowercase letters, digits and dashes)" }

  before_validation :generate_slug, if: -> { slug.blank? }
  validate :connector_host_allowlist_format

  # D-07 — Admin-managed allowlist of connector target hosts/networks
  # (plan §8.4: loopback, link-local and private ranges are refused by
  # Connectors::ConnectionGuard unless explicitly allowlisted for the
  # organization). Stored in the JSONB settings; only Owner/Admin may change
  # organization settings (ApplicationPolicy#manage_connector_settings?).
  ALLOWLIST_SETTING_KEY = "connector_host_allowlist"

  def connector_host_allowlist
    Array(settings[ALLOWLIST_SETTING_KEY])
  end

  def connector_host_allowlist=(values)
    normalized = Array(values).map { |value| value.to_s.strip.downcase }.reject(&:blank?).uniq
    settings[ALLOWLIST_SETTING_KEY] = normalized
  end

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

  def connector_host_allowlist_format
    connector_host_allowlist.each do |entry|
      next if valid_allowlist_entry?(entry)

      errors.add(:connector_host_allowlist, "is not a valid host or network: #{entry}")
    end
  end

  def valid_allowlist_entry?(entry)
    IPAddr.new(entry)
  rescue IPAddr::InvalidAddressError
    entry.match?(Connectors::ConnectionGuard::HOSTNAME_RE)
  end
end
