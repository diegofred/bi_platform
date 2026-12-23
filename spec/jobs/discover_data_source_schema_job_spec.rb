require "rails_helper"

RSpec.describe DiscoverDataSourceSchemaJob, type: :job do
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
    # This spec adds a table to the fixture database mid-example; make sure
    # no leftover from a previous run leaks into the next example.
    conn = PG.connect(dbname: ConnectorTestDatabase::DATABASE)
    conn.exec("DROP TABLE IF EXISTS connector_extra")
    conn.close
  end


  def perform(organization_id = organization.id, data_source_id = source.id, user_id = admin.id)
    described_class.perform_now(organization_id, data_source_id, user_id)
  end

  it "creates DataTable rows with columns metadata from the local PostgreSQL (D-05 AC 2)" do
    expect { perform }.to change(DataTable, :count).by(2)

    tables = source.data_tables.order(:table_name)
    expect(tables.map(&:table_name)).to eq(%w[connector_items connector_lookup])
    expect(tables.first.columns_metadata).to include(
      a_hash_including("name" => "id", "type" => "integer"),
      a_hash_including("name" => "name", "type" => "text")
    )
    expect(tables.map(&:organization_id).uniq).to eq([ organization.id ])
    expect(source.reload.last_discovery_at).to be_present
    expect(source.last_discovery_error).to be_nil
  end

  it "refreshes metadata on a second run without duplicating rows (D-05 AC 4)" do
    perform

    # The source schema gains a table between discoveries.
    conn = PG.connect(dbname: ConnectorTestDatabase::DATABASE)
    conn.exec("DROP TABLE IF EXISTS connector_extra")
    conn.exec("CREATE TABLE connector_extra (id serial PRIMARY KEY, note text)")
    conn.exec("GRANT SELECT ON connector_extra TO #{ConnectorTestDatabase::ROLE}")
    conn.close

    expect { perform }.to change(DataTable, :count).by(1)

    expect(source.data_tables.count).to eq(3)
    expect(source.data_tables.where(table_name: "connector_items").count).to eq(1)
    expect(source.data_tables.order(:table_name).map(&:table_name))
      .to eq(%w[connector_extra connector_items connector_lookup])
  end

  it "does not create rows and records a safe error when discovery fails" do
    source.update!(credentials: {
      "username" => ConnectorTestDatabase::ROLE, "password" => "wrong-secret-pw"
    })

    expect { perform }.not_to change(DataTable, :count)

    expect(source.reload.last_discovery_error).to be_present
    expect(source.last_discovery_error).not_to include("wrong-secret-pw")
    expect(source.last_discovery_error).not_to include("SELECT")
  end

  it "no-ops for a source of another organization (cross-tenant)" do
    foreign_source = create(:data_source)

    expect { perform(organization.id, foreign_source.id, admin.id) }
      .not_to change(DataTable, :count)
  end

  it "no-ops when the requesting user's membership was revoked" do
    source
    Membership.find_by(user: admin, organization:).destroy!

    expect { perform }.not_to change(DataTable, :count)
  end

  it "no-ops when the requesting user is only a viewer" do
    source
    viewer = create(:user)
    create(:membership, organization:, user: viewer, role: "viewer")

    expect { perform(organization.id, source.id, viewer.id) }.not_to change(DataTable, :count)
  end
end
