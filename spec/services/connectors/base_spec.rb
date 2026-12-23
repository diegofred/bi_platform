require "rails_helper"

RSpec.describe Connectors::Base do
  subject(:connector) { described_class.new }

  it_behaves_like "a connector implementing the contract"

  %i[test_connection discover_schema list_tables].each do |operation|
    it "raises NotImplementedError for unimplemented ##{operation}" do
      expect { connector.public_send(operation) }.to raise_error(NotImplementedError)
    end
  end

  it "raises NotImplementedError for unimplemented #describe_table" do
    expect { connector.describe_table("events") }.to raise_error(NotImplementedError)
  end

  it "raises NotImplementedError for unimplemented #extract" do
    expect { connector.extract(table: "events") }.to raise_error(NotImplementedError)
  end

  it "returns the documented default capabilities (plan §8.2)" do
    expect(connector.capabilities)
      .to eq(incremental_sync: false, schema_discovery: false, pagination: false, read_only: true)
  end
end
