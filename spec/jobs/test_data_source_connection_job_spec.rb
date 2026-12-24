require "rails_helper"

RSpec.describe TestDataSourceConnectionJob, type: :job do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) do
    create(:data_source, organization:, adapter_type: "postgresql",
                         configuration: ConnectorTestDatabase.reader_configuration,
                         credentials: ConnectorTestDatabase.reader_credentials)
  end

  before do
    create(:membership, organization:, user: admin, role: "admin")
    ConnectorTestDatabase.reset
  end


  def perform(organization_id = organization.id, data_source_id = source.id, user_id = admin.id)
    described_class.perform_now(organization_id, data_source_id, user_id)
  end

  it "records a successful test against the local PostgreSQL (D-05 AC 1)" do
    expect { perform }.to change { source.reload.last_tested_at }.from(nil)

    expect(source.reload.last_test_outcome).to eq("succeeded")
    expect(source.last_test_error).to be_nil
  end

  it "records a safe, actionable failure for invalid credentials" do
    source.update!(credentials: {
      "username" => ConnectorTestDatabase::ROLE, "password" => "wrong-secret-pw"
    })

    perform

    expect(source.reload.last_test_outcome).to eq("failed")
    expect(source.last_test_error).to include("could not connect to the PostgreSQL server")
    expect(source.last_test_error).not_to include("wrong-secret-pw")
  end

  it "tests a MySQL source against the local MySQL (D-04 wired through the D-05 job)" do
    MysqlConnectorTestDatabase.reset
    source.update!(
      adapter_type: "mysql",
      configuration: MysqlConnectorTestDatabase.reader_configuration,
      credentials: MysqlConnectorTestDatabase.reader_credentials
    )

    expect { perform }.to change { source.reload.last_tested_at }.from(nil)

    expect(source.reload.last_test_outcome).to eq("succeeded")
    expect(source.last_test_error).to be_nil
  end

  it "no-ops for a source of another organization (cross-tenant)" do
    foreign_source = create(:data_source)

    expect { perform(organization.id, foreign_source.id, admin.id) }
      .not_to change { foreign_source.reload.last_tested_at }
  end

  it "no-ops for a deleted source" do
    source

    perform(organization.id, source.id + 10_000, admin.id)

    expect(source.reload.last_tested_at).to be_nil
  end

  it "no-ops when the requesting user's membership was revoked" do
    Membership.find_by(user: admin, organization:).destroy!

    expect { perform }.not_to change { source.reload.last_tested_at }
  end

  it "no-ops when the requesting user is only a viewer" do
    viewer = create(:user)
    create(:membership, organization:, user: viewer, role: "viewer")

    expect { perform(organization.id, source.id, viewer.id) }
      .not_to change { source.reload.last_tested_at }
  end
end
