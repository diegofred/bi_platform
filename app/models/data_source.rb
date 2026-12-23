class DataSource < ApplicationRecord
  # The five MVP connectors of plan §8.3 — the adapter allowlist (D-01 AC 3).
  ADAPTER_TYPES = %w[postgresql mysql rest_api csv xlsx].freeze
  STATUSES = %w[active disabled].freeze

  belongs_to :organization

  # Tables discovered on this source (D-05); rows are refreshed by
  # DiscoverDataSourceSchemaJob and consumed by D-06/I-*.
  has_many :data_tables, dependent: :destroy

  enum :adapter_type, ADAPTER_TYPES.index_by(&:itself), validate: true
  enum :status, STATUSES.index_by(&:itself), validate: true

  # Credentials are encrypted at rest (plan §7.2/§8.4): the ciphertext lives
  # in the credentials_ciphertext column, the plaintext never touches the
  # database. The column is text, so the hash is carried as JSON through the
  # encrypted attribute (write: Hash → JSON string → ciphertext; read:
  # ciphertext → JSON string → Hash).
  encrypts :credentials_ciphertext

  def credentials
    raw = credentials_ciphertext
    raw.present? ? JSON.parse(raw) : raw
  end

  def credentials=(value)
    self.credentials_ciphertext = value.is_a?(Hash) ? value.to_json : value
  end

  validates :name, presence: true
  validates :adapter_type, presence: true

  # Form-facing JSON text for the configuration textarea; writes go through
  # the controller's JSON parsing so parse failures surface as form errors.
  def configuration_json
    configuration.to_json
  end

  # Secrets never leave the model through serialization (D-01 AC 2): the
  # decrypted credentials and the ciphertext are stripped from every
  # as_json / render json path.
  def as_json(options = {})
    super(options).except("credentials", "credentials_ciphertext")
  end
end
