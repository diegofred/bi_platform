require "rails_helper"

# I-10 — Sync operations UI: trigger, history, monitoring. Request specs for
# the two endpoints (trigger + history), the role gating, tenant scoping and
# the no-secrets guarantee of the rendered history.
RSpec.describe "Sync jobs", type: :request do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) { create(:data_source, organization:, name: "Sales DB") }

  before do
    create(:membership, organization:, user: admin, role: "admin")
    sign_in admin
  end

  describe "GET /data_sources/:id/sync_jobs" do
    it "lists the source's sync jobs with status and counters" do
      job = create(:sync_job, data_source: source, status: "running",
                              records_read: 25, records_written: 24)

      get data_source_sync_jobs_path(source)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Sales DB")
      # application-ui-experience: statuses render as humanized badge text
      expect(response.body).to include("Running")
      expect(response.body).to include("25")
      expect(SyncJob.where(data_source: source)).to contain_exactly(job)
    end

    it "shows a terminal job's duration and its batch error details safely" do
      job = create(:sync_job, data_source: source, status: "failed")
      job.update_columns(started_at: 3.minutes.ago, completed_at: Time.current,
                         error_summary: "extraction failed")
      batch = create(:ingestion_batch, data_source: source, sync_job: job, status: "failed")
      batch.update_columns(error_details: { "stage" => "extract", "error" => "connection refused" })

      get data_source_sync_jobs_path(source)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("failed")
      expect(response.body).to include("connection refused")
    end

    it "renders an empty state when the source has no syncs" do
      get data_source_sync_jobs_path(source)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No syncs yet")
    end

    it "never renders credential values (secrets injected raw into stored errors)" do
      job = create(:sync_job, data_source: source, status: "failed")
      # The model sanitizes error_summary on write; writing around it proves
      # the view itself cannot leak a secret that reached the column.
      job.update_columns(error_summary: "failed with s3cr3t-pw")
      batch = create(:ingestion_batch, data_source: source, sync_job: job, status: "failed")
      batch.update_columns(error_details: { "error" => "auth failed for s3cr3t-pw" })

      get data_source_sync_jobs_path(source)

      expect(response.body).not_to include("s3cr3t-pw")
    end

    it "is visible to an analyst (data-modeling visibility)" do
      analyst = create(:user)
      create(:membership, organization:, user: analyst, role: "analyst")
      sign_in analyst

      get data_source_sync_jobs_path(source)

      expect(response).to have_http_status(:ok)
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      get data_source_sync_jobs_path(source)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "returns 404 for a source of another organization" do
      get data_source_sync_jobs_path(create(:data_source))

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST /data_sources/:id/sync" do
    it "refuses the trigger when no tables are selected for ingestion (no job, no started toast)" do
      post data_source_sync_path(source)

      expect(response).to redirect_to(data_source_data_tables_path(source))
      expect(flash[:alert]).to eq("No tables are selected for ingestion — select tables from the source's tables page.")
      expect(SyncDataSourceJob).not_to have_been_enqueued
    end

    it "enqueues the sync job for the source's selected tables" do
      create(:data_table, data_source: source, selected_for_ingestion: true)

      post data_source_sync_path(source)

      expect(response).to redirect_to(data_source_sync_jobs_path(source))
      expect(flash[:notice]).to eq("Sync started for \"Sales DB\".")
      expect(SyncDataSourceJob).to have_been_enqueued.with(organization.id, source.id, admin.id, DataTable.where(selected_for_ingestion: true).pluck(:id))
    end

    it "refuses the trigger when the explicit ids qualify nothing (foreign or unselected)" do
      own_table = create(:data_table, data_source: source, selected_for_ingestion: false)

      post data_source_sync_path(source), params: { data_table_ids: [ own_table.id ] }

      expect(response).to redirect_to(data_source_data_tables_path(source))
      expect(flash[:alert]).to be_present
      expect(SyncDataSourceJob).not_to have_been_enqueued
    end

    it "scopes explicit table ids to the source (foreign ids dropped)" do
      own_table = create(:data_table, data_source: source, selected_for_ingestion: true)
      foreign_table = create(:data_table, selected_for_ingestion: true)

      post data_source_sync_path(source), params: { data_table_ids: [ own_table.id, foreign_table.id ] }

      expect(SyncDataSourceJob).to have_been_enqueued
        .with(organization.id, source.id, admin.id, [ own_table.id ])
    end

    it "denies an analyst" do
      analyst = create(:user)
      create(:membership, organization:, user: analyst, role: "analyst")
      sign_in analyst

      post data_source_sync_path(source)

      expect(response).to redirect_to(root_path)
      expect(SyncDataSourceJob).not_to have_been_enqueued
    end

    it "denies a viewer (I-10 AC 3)" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      post data_source_sync_path(source)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
      expect(SyncDataSourceJob).not_to have_been_enqueued
    end

    it "returns 404 for a source of another organization" do
      post data_source_sync_path(create(:data_source))

      expect(response).to have_http_status(:not_found)
      expect(SyncDataSourceJob).not_to have_been_enqueued
    end
  end
end
