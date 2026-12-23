module Connectors
  # D-02 — Resolves a DataSource adapter_type to its connector class
  # (plan §8.3). Connector classes land in D-03/D-04/I-06..I-08; resolving a
  # known adapter whose connector does not exist yet fails loudly instead of
  # returning nil, and unknown adapters are rejected outright.
  class Registry
    UnknownAdapterError = Class.new(StandardError)
    ConnectorNotImplementedError = Class.new(StandardError)

    # The five MVP connectors (plan §8.3). Keys must stay in sync with
    # DataSource::ADAPTER_TYPES (D-01 AC 3).
    ADAPTER_CLASSES = {
      "postgresql" => "Connectors::Postgresql",
      "mysql" => "Connectors::Mysql",
      "rest_api" => "Connectors::RestApi",
      "csv" => "Connectors::Csv",
      "xlsx" => "Connectors::Xlsx"
    }.freeze

    class << self
      def resolve(adapter_type)
        class_name = ADAPTER_CLASSES.fetch(adapter_type) do
          raise UnknownAdapterError, "unknown adapter_type: #{adapter_type.inspect}"
        end

        class_name.constantize
      rescue NameError
        raise ConnectorNotImplementedError,
              "no connector implemented yet for adapter_type: #{adapter_type.inspect}"
      end

      def adapter_types
        ADAPTER_CLASSES.keys
      end
    end
  end
end
