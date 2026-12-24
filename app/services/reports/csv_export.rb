module Reports
  # R-08 — CSV generation with formula-injection protection (plan §20.4
  # "Prevenir CSV formula injection en archivos exportados").
  #
  # The single implementation shared by the inline export path
  # (Reports::ExportsController) and the background path (ExportReportJob),
  # so the sanitization rule exists in exactly one place:
  #
  # - Every cell — headers included, since dimension/metric names are
  #   user-defined — that a spreadsheet application could interpret as a
  #   formula or command (leading = + - @, tab or carriage return) is
  #   prefixed with an apostrophe, the neutralizing marker the handoff
  #   records for this item.
  # - Non-string values (numbers, booleans, nil, timestamps already
  #   normalized by the Q-04 result formatter) pass through untouched.
  # - The csv gem performs RFC 4180 quoting/escaping, so delimiters, quotes
  #   and newlines inside values cannot break out of their cell.
  class CsvExport
    # Leading characters spreadsheet engines interpret as formulas or
    # control characters (OWASP CSV injection set).
    FORMULA_PREFIXES = [ "=", "+", "-", "@", "\t", "\r" ].freeze
    NEUTRAL_PREFIX = "'"

    class << self
      # Accepts any execution result carrying `columns` (array of hashes
      # with :name) and `rows` (array of value arrays) — the Q-04 normalized
      # shape. An empty result yields the header row only (the export's
      # empty state).
      def call(result)
        # RFC 4180 row separator, forced: the csv gem otherwise auto-detects
        # it from the data, which would make the output depend on the rows.
        CSV.generate(row_sep: "\r\n") do |csv|
          csv << result.columns.map { |column| sanitize(column[:name].to_s) }
          result.rows.each { |row| csv << row.map { |value| sanitize(value) } }
        end
      end

      def sanitize(value)
        return value unless value.is_a?(String)
        return value unless value.start_with?(*FORMULA_PREFIXES)

        NEUTRAL_PREFIX + value
      end
    end
  end
end
