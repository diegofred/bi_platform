# D-02 — Connector contract shared example (plan §8.1/§8.2).
#
# Applied by every connector spec (D-03, D-04, I-06..I-08) to prove the
# connector implements the full six-operation contract and reports the
# documented capabilities shape. These assertions must never be weakened to
# make a connector pass — if a connector cannot satisfy them, the defect is
# in the connector.
#
# Required lets (defined by the including spec):
#   connector   an instance of the connector under test, constructed with
#               whatever configuration/credentials that connector accepts.
RSpec.shared_examples "a connector implementing the contract" do
  it "inherits from Connectors::Base" do
    expect(connector).to be_a(Connectors::Base)
  end

  it "implements all six contract operations (plan §8.1)" do
    expect(connector).to respond_to(
      :test_connection, :discover_schema, :list_tables,
      :describe_table, :extract, :capabilities
    )
  end

  it "reports exactly the documented capability keys (plan §8.2)" do
    expect(connector.capabilities.keys)
      .to contain_exactly(:incremental_sync, :schema_discovery, :pagination, :read_only)
  end

  it "reports only boolean capability values (plan §8.2)" do
    expect(connector.capabilities.values).to all(be(true).or be(false))
  end

  it "stays read-only (plan §8.4: the BI never writes to a source)" do
    expect(connector.capabilities[:read_only]).to be(true)
  end
end
