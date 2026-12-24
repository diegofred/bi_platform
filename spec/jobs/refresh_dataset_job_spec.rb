require "rails_helper"

RSpec.describe RefreshDatasetJob, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  let(:organization) { create(:organization) }
  let(:dataset) { create(:dataset, organization: organization) }

  around do |example|
    travel_to(Time.current) { example.run }
  end

  def stub_builder(result = "analytics.ds#{dataset.id}")
    builder = instance_double(DataModeling::DatasetBuilder, materialize!: result)
    allow(DataModeling::DatasetBuilder).to receive(:new).with(dataset).and_return(builder)
    builder
  end

  it "no-ops when refresh_interval is blank" do
    allow(DataModeling::DatasetBuilder).to receive(:new)

    expect { described_class.perform_now(organization.id, dataset.id) }.not_to raise_error
    expect(dataset.dataset_materializations).to be_empty
    expect(DataModeling::DatasetBuilder).not_to have_received(:new)
  end

  it "no-ops for an unknown organization or dataset (T-02 rule)" do
    allow(DataModeling::DatasetBuilder).to receive(:new)
    dataset.update!(refresh_interval: 60)

    expect { described_class.perform_now(dataset.id + 10_000, dataset.id) }.not_to raise_error
    expect { described_class.perform_now(organization.id, dataset.id + 10_000) }.not_to raise_error
    expect(DataModeling::DatasetBuilder).not_to have_received(:new)
  end

  it "re-enqueues at the pending timestamp when it fires early (self-correcting chain)" do
    allow(DataModeling::DatasetBuilder).to receive(:new)
    dataset.update!(refresh_interval: 60, next_refresh_at: 30.minutes.from_now)

    expect { described_class.perform_now(organization.id, dataset.id) }
      .to have_enqueued_job(described_class).with(organization.id, dataset.id)
    expect(DataModeling::DatasetBuilder).not_to have_received(:new)
    expect(dataset.reload.next_refresh_at).to be_within(5.seconds).of(30.minutes.from_now)
  end

  it "materializes when due and re-anchors the chain one interval out" do
    dataset.update!(refresh_interval: 60, next_refresh_at: 1.minute.ago)
    stub_builder

    expect { described_class.perform_now(organization.id, dataset.id) }
      .to have_enqueued_job(described_class).with(organization.id, dataset.id)
    expect(DataModeling::DatasetBuilder).to have_received(:new).with(dataset)
    expect(dataset.reload.next_refresh_at).to be_within(5.seconds).of(60.minutes.from_now)
  end

  it "keeps the chain alive when the materialization fails" do
    dataset.update!(refresh_interval: 60, next_refresh_at: 1.minute.ago)
    failing = instance_double(DataModeling::DatasetBuilder)
    allow(DataModeling::DatasetBuilder).to receive(:new).with(dataset).and_return(failing)
    allow(failing).to receive(:materialize!)
      .and_raise(DataModeling::DatasetBuilder::BuildError, "injected refresh failure")

    expect { described_class.perform_now(organization.id, dataset.id) }.not_to raise_error
    expect(DataModeling::DatasetBuilder).to have_received(:new).with(dataset)
    expect(dataset.reload.next_refresh_at).to be_within(5.seconds).of(60.minutes.from_now)
    expect(described_class).to have_been_enqueued
  end
end
