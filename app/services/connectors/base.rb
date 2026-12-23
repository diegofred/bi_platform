# D-02 — Connector contract (plan §8.1/§8.2).
#
# Every connector implements the six operations below. The interface must not
# assume all sources share the same capabilities, so each connector reports
# its own `capabilities` hash (plan §8.2). Connector logic stays inside
# Connectors::; nothing here touches tenant data.
module Connectors
  class Base
    def test_connection
      raise NotImplementedError
    end

    def discover_schema
      raise NotImplementedError
    end

    def list_tables
      raise NotImplementedError
    end

    def describe_table(_table_name)
      raise NotImplementedError
    end

    def extract(table:, cursor: nil, limit: nil)
      raise NotImplementedError
    end

    def capabilities
      {
        incremental_sync: false,
        schema_discovery: false,
        pagination: false,
        read_only: true
      }
    end
  end
end
