require "rails_helper"

RSpec.describe DatasetVersion, type: :model do
  it "belongs to its organization and dataset" do
    version = create(:dataset_version)

    expect(version).to be_valid
    expect(version.organization_id).to eq(version.dataset.organization_id)
  end

  it "requires a positive version number" do
    expect(build(:dataset_version, version: 0)).not_to be_valid
    expect(build(:dataset_version, version: nil)).not_to be_valid
  end

  it "is read-only once persisted (append-only history)" do
    version = create(:dataset_version)

    expect(version).to be_readonly
    expect { version.update!(definition_snapshot: { "tampered" => true }) }
      .to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(version.reload.definition_snapshot).to eq({})
  end
end
