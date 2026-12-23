require "rails_helper"

RSpec.describe Connectors::Registry do
  describe ".resolve" do
    it "resolves an adapter_type to its connector class" do
      connector_class = Class.new(Connectors::Base)
      stub_const("Connectors::Postgresql", connector_class)

      expect(described_class.resolve("postgresql")).to eq(connector_class)
    end

    it "raises for an adapter outside the MVP allowlist" do
      expect { described_class.resolve("oracle") }
        .to raise_error(described_class::UnknownAdapterError, /oracle/)
    end

    it "raises for a nil adapter_type" do
      expect { described_class.resolve(nil) }
        .to raise_error(described_class::UnknownAdapterError)
    end

    it "fails loudly for a known adapter whose connector is not implemented yet" do
      expect { described_class.resolve("mysql") }
        .to raise_error(described_class::ConnectorNotImplementedError, /mysql/)
    end
  end

  describe ".adapter_types" do
    it "covers exactly the five MVP connectors (plan §8.3)" do
      expect(described_class.adapter_types)
        .to contain_exactly("postgresql", "mysql", "rest_api", "csv", "xlsx")
    end

    it "stays in sync with the DataSource adapter allowlist (D-01 AC 3)" do
      expect(described_class.adapter_types).to eq(DataSource::ADAPTER_TYPES)
    end
  end
end
