require "rails_helper"

# R-08 — unit specs for the CSV generation and formula-injection
# sanitization (plan §20.4): the single rule both export paths rely on.
RSpec.describe Reports::CsvExport do
  # A minimal stand-in for the Q-04 normalized result (columns + rows).
  def result(columns, rows)
    Struct.new(:columns, :rows).new(columns, rows)
  end

  describe ".sanitize" do
    it "prefixes a leading equals with an apostrophe" do
      expect(described_class.sanitize("=cmd()")).to eq("'=cmd()")
    end

    [ "+SUM(A1)", "-2+3", "@import", "\ttab", "\rcr" ].each do |value|
      it "prefixes #{value.strip.inspect} with an apostrophe" do
        expect(described_class.sanitize(value)).to eq("'#{value}")
      end
    end

    it "leaves a benign string untouched" do
      expect(described_class.sanitize("normal value")).to eq("normal value")
    end

    it "leaves numbers untouched" do
      expect(described_class.sanitize(42)).to eq(42)
    end

    it "leaves nil untouched" do
      expect(described_class.sanitize(nil)).to be_nil
    end
  end

  describe ".call" do
    it "writes the sanitized header and rows with RFC 4180 quoting" do
      output = described_class.call(result(
        [ { name: "name", type: "string" }, { name: "total", type: "integer" } ],
        [ [ "=cmd()", 10 ], [ "a,b", 20 ], [ nil, 30 ] ]
      ))

      expect(output).to eq("name,total\r\n'=cmd(),10\r\n\"a,b\",20\r\n,30\r\n")
    end

    it "yields the header row only for an empty result (the export's empty state)" do
      output = described_class.call(result([ { name: "name", type: "string" } ], []))

      expect(output).to eq("name\r\n")
    end
  end
end
