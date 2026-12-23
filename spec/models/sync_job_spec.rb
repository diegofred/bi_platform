require "rails_helper"

RSpec.describe SyncJob, type: :model do
  describe "defaults and tenant invariant" do
    it "starts pending with zeroed counters and no timestamps" do
      job = create(:sync_job)

      expect(job.reload).to have_attributes(
        status: "pending", started_at: nil, completed_at: nil,
        records_read: 0, records_written: 0, records_rejected: 0,
        error_summary: nil, metadata: {}
      )
    end

    it "mirrors the organization of its data source" do
      source = create(:data_source)
      job = create(:sync_job, data_source: source, organization: create(:organization))

      expect(job.reload.organization_id).to eq(source.organization_id)
    end
  end

  describe "error summary sanitization (AC 4)" do
    it "redacts structural secrets and the source's credential values" do
      source = create(:data_source)
      job = create(:sync_job, data_source: source,
                              error_summary: "extract failed for postgres://bi_reader:s3cr3t-pw@db/x password=s3cr3t-pw")

      expect(job.reload.error_summary).not_to include("s3cr3t-pw")
      expect(job.error_summary).to include("extract failed")
    end

    it "leaves a clean summary untouched" do
      job = create(:sync_job, error_summary: "connection refused")

      expect(job.reload.error_summary).to eq("connection refused")
    end
  end

  describe "state machine (AC 2)" do
    it "start! moves pending to running and stamps started_at" do
      job = create(:sync_job)

      expect { job.start! }.to change { job.reload.status }.from("pending").to("running")

      expect(job.reload.started_at).to be_present
      expect(job.reload.completed_at).to be_nil
    end

    it "running to a terminal status sets completed_at" do
      job = create(:sync_job)
      job.start!

      job.transition_to!(:failed)

      expect(job.reload).to have_attributes(status: "failed", completed_at: be_present)
    end

    it "pending can be cancelled before starting" do
      job = create(:sync_job)

      job.transition_to!(:cancelled)

      expect(job.reload).to have_attributes(status: "cancelled", started_at: nil, completed_at: be_present)
    end

    it "raises on invalid transitions" do
      job = create(:sync_job)

      expect { job.transition_to!(:succeeded) }.to raise_error(SyncLifecycle::InvalidTransitionError)

      job.start!
      expect { job.transition_to!(:running) }.to raise_error(SyncLifecycle::InvalidTransitionError)

      job.transition_to!(:succeeded)
      expect { job.transition_to!(:failed) }.to raise_error(SyncLifecycle::InvalidTransitionError)
      expect(job.reload.status).to eq("succeeded")
    end

    it "rejects completed_at on a non-terminal record" do
      job = build(:sync_job, status: "running", completed_at: Time.current)

      expect(job).not_to be_valid
      expect(job.errors[:completed_at]).to be_present
    end
  end

  describe "counters (AC 3)" do
    it "updates and persists the counters" do
      job = create(:sync_job)
      job.start!

      job.update!(records_read: 100, records_written: 97, records_rejected: 3)
      job.transition_to!(:succeeded)

      expect(job.reload).to have_attributes(records_read: 100, records_written: 97, records_rejected: 3)
    end
  end

  describe "active-sync lock (AC 1)" do
    it "rejects a second sync of the same source while one is active (DB level)" do
      source = create(:data_source)
      create(:sync_job, data_source: source).start!

      expect { create(:sync_job, data_source: source) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "allows a new sync after the previous one reached a terminal state" do
      source = create(:data_source)
      create(:sync_job, data_source: source).start!.transition_to!(:succeeded)

      expect { create(:sync_job, data_source: source) }.not_to raise_error
    end

    it "allows concurrent syncs of different sources" do
      create(:sync_job).start!

      expect { create(:sync_job) }.not_to raise_error
    end
  end
end
