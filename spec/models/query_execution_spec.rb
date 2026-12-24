require "rails_helper"

RSpec.describe QueryExecution do
  it "derives the organization server-side from the dataset (plan §6.3)" do
    execution = create(:query_execution)

    expect(execution.organization_id).to eq(execution.dataset.organization_id)
  end

  it "defaults cache_hit to false and metadata to an empty object (plan §7.5)" do
    execution = described_class.create!(
      user: create(:user), dataset: create(:dataset), status: "succeeded", started_at: Time.current
    )

    expect(execution.cache_hit).to be(false)
    expect(execution.metadata).to eq({})
  end

  it "accepts only succeeded/failed as status" do
    expect { create(:query_execution, status: "pending") }
      .to raise_error(ActiveRecord::RecordInvalid, /status/i)
  end

  it "requires started_at" do
    execution = build(:query_execution, started_at: nil)

    expect(execution).not_to be_valid
    expect(execution.errors[:started_at]).to be_present
  end

  it "caps the error code length" do
    execution = build(:query_execution, status: "failed", error_code: "x" * 101)

    expect(execution).not_to be_valid
    expect(execution.errors[:error_code]).to be_present
  end
end
