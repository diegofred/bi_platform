require "rails_helper"

RSpec.describe "Metrics", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    create(:membership, organization: organization, user: analyst, role: "analyst")
    sign_in analyst
  end

  describe "GET /datasets/:dataset_id/metrics" do
    it "lists the dataset's metrics as JSON" do
      create(:metric, dataset: dataset, name: "Total Amount")

      get dataset_metrics_path(dataset), as: :json

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Total Amount")
    end
  end

  describe "POST /datasets/:dataset_id/metrics" do
    let(:valid_params) do
      { metric: { name: "Total Amount", field_name: "amount", aggregation: "SUM" } }
    end

    it "creates a metric in the current organization's dataset" do
      expect { post dataset_metrics_path(dataset), params: valid_params }
        .to change { dataset.metrics.count }.by(1)

      expect(response).to redirect_to(dataset_path(dataset, section: "metrics", anchor: "metrics"))
    end

    it "rejects an unsupported aggregation with a stable error (S-02 AC 1)" do
      post dataset_metrics_path(dataset), as: :json,
           params: { metric: { name: "Median Amount", field_name: "amount", aggregation: "MEDIAN" } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("not a supported aggregation")
    end

    it "rejects an expression carrying SQL with a safe error (S-02 AC 3)" do
      sibling = create(:metric, dataset: dataset, name: "Revenue")

      post dataset_metrics_path(dataset), as: :json,
           params: { metric: { name: "Evil", expression: "#{sibling.name}); DROP TABLE metrics; --" } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).not_to include("DROP TABLE")
    end

    it "denies a viewer (role gating enforced server-side)" do
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      expect { post dataset_metrics_path(dataset), params: valid_params }
        .not_to change(Metric, :count)
      expect(response).to redirect_to(root_path)
    end
  end

  describe "PATCH /datasets/:dataset_id/metrics/:id" do
    let(:metric) { create(:metric, dataset: dataset) }

    it "deactivates a metric without deleting it (S-02 AC 4)" do
      patch dataset_metric_path(dataset, metric), params: { metric: { is_active: false } }

      expect(metric.reload.is_active).to be(false)
      expect(Metric.count).to eq(1)
      expect(dataset.metrics.active).to be_empty
    end

    it "returns JSON validation errors for an invalid update" do
      patch dataset_metric_path(dataset, metric), as: :json,
            params: { metric: { aggregation: "MEDIAN" } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("not a supported aggregation")
    end
  end

  describe "DELETE /datasets/:dataset_id/metrics/:id" do
    it "removes the metric" do
      metric = create(:metric, dataset: dataset)

      expect { delete dataset_metric_path(dataset, metric) }
        .to change(Metric, :count).by(-1)
    end
  end

  describe "cross-tenant access (plan §19.2)" do
    let(:foreign_dataset) { create(:dataset, :with_items_schema) }
    let!(:foreign_metric) { create(:metric, dataset: foreign_dataset) }

    it "404s a foreign dataset's metric collection" do
      get dataset_metrics_path(foreign_dataset)

      expect(response).to have_http_status(:not_found)
    end

    it "404s a foreign metric on update and leaves it unchanged" do
      original = foreign_metric.attributes

      patch dataset_metric_path(foreign_dataset, foreign_metric),
            params: { metric: { name: "Stolen" } }

      expect(response).to have_http_status(:not_found)
      expect(foreign_metric.reload.attributes).to eq(original)
    end

    it "404s a foreign metric on delete" do
      expect { delete dataset_metric_path(foreign_dataset, foreign_metric) }
        .not_to change(Metric, :count)
      expect(response).to have_http_status(:not_found)
    end

    it "cannot create a metric on a foreign dataset" do
      expect do
        post dataset_metrics_path(foreign_dataset),
             params: { metric: { name: "Intruder", field_name: "amount", aggregation: "SUM" } }
      end.not_to change(Metric, :count)
      expect(response).to have_http_status(:not_found)
    end
  end
end
