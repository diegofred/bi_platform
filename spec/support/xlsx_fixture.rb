require "date"
require "stringio"
require "zip"

# I-07 — Builds minimal-but-real XLSX workbooks (OOXML zip packages) for the
# connector and upload specs, so the fixtures exercise roo's actual parser
# instead of a stub. Supports inline strings, numbers, booleans, date-formatted
# cells (via a date number format style) and formula cells with a cached value
# (roo reads the cached value; nothing is ever evaluated).
#
# A cell is either a plain value (String, Integer, Float, true/false, Date)
# or a two-element array [:formula, expression_string, cached_value].
module XlsxFixture
  DATE_SERIAL_EPOCH = Date.new(1899, 12, 30)

  CONTENT_TYPES = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
      <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
      <Default Extension="xml" ContentType="application/xml"/>
      <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
      <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
      %s
    </Types>
  XML

  ROOT_RELS = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
    </Relationships>
  XML

  WORKBOOK_RELS = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      %s
      <Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
    </Relationships>
  XML

  WORKBOOK = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
              xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
      <sheets>%s</sheets>
    </workbook>
  XML

  STYLES = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
      <numFmts count="1"><numFmt numFmtId="164" formatCode="yyyy\\-mm\\-dd"/></numFmts>
      <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
      <fills count="1"><fill><patternFill patternType="none"/></fill></fills>
      <borders count="1"><border/></borders>
      <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
      <cellXfs count="2">
        <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
        <xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
      </cellXfs>
    </styleSheet>
  XML

  WORKSHEET = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
      <sheetData>%s</sheetData>
    </worksheet>
  XML

  module_function

  # sheets: hash of { sheet_name => rows }, rows an array of cell arrays.
  # Returns the workbook bytes.
  def build(sheets)
    buffer = StringIO.new
    sheet_names = sheets.keys
    Zip::OutputStream.write_buffer(buffer) do |zip|
      zip.put_next_entry("[Content_Types].xml")
      zip.write(format(CONTENT_TYPES, sheet_overrides(sheet_names)))
      zip.put_next_entry("_rels/.rels")
      zip.write(ROOT_RELS)
      zip.put_next_entry("xl/workbook.xml")
      zip.write(format(WORKBOOK, sheet_entries(sheet_names)))
      zip.put_next_entry("xl/_rels/workbook.xml.rels")
      zip.write(format(WORKBOOK_RELS, sheet_relationships(sheet_names)))
      zip.put_next_entry("xl/styles.xml")
      zip.write(STYLES)
      sheet_names.each_with_index do |name, index|
        zip.put_next_entry("xl/worksheets/sheet#{index + 1}.xml")
        zip.write(format(WORKSHEET, sheet_data(sheets[name])))
      end
    end
    buffer.string
  end

  # Builds a workbook and stores it in the upload store; returns the token.
  def store(sheets)
    CsvUploadStore.store(StringIO.new(build(sheets)))
  end

  def sheet_overrides(names)
    names.each_with_index.map do |_name, index|
      %(<Override PartName="/xl/worksheets/sheet#{index + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>)
    end.join
  end

  def sheet_entries(names)
    names.each_with_index.map do |name, index|
      %(<sheet name="#{name}" sheetId="#{index + 1}" r:id="rId#{index + 1}"/>)
    end.join
  end

  def sheet_relationships(names)
    names.each_with_index.map do |_name, index|
      %(<Relationship Id="rId#{index + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet#{index + 1}.xml"/>)
    end.join
  end

  def sheet_data(rows)
    rows.each_with_index.map do |cells, row_index|
      row_xml(row_index + 1, cells)
    end.join
  end

  def row_xml(row_number, cells)
    tds = cells.each_with_index.map do |cell, column_index|
      cell_xml(row_number, column_index + 1, cell)
    end.join
    %(<row r="#{row_number}">#{tds}</row>)
  end

  def cell_xml(row_number, column_number, cell)
    reference = "#{column_letter(column_number)}#{row_number}"
    case cell
    when :formula, Array
      _kind, expression, cached = Array(cell)
      %(<c r="#{reference}"><f>#{expression}</f><v>#{cached}</v></c>)
    when Date
      %(<c r="#{reference}" s="1"><v>#{(cell - DATE_SERIAL_EPOCH).to_i}</v></c>)
    when true, false
      %(<c r="#{reference}" t="b"><v>#{cell ? 1 : 0}</v></c>)
    when Numeric
      %(<c r="#{reference}"><v>#{cell}</v></c>)
    else
      %(<c r="#{reference}" t="inlineStr"><is><t>#{cell}</t></is></c>)
    end
  end

  def column_letter(number)
    letters = []
    while number.positive?
      number, remainder = (number - 1).divmod(26)
      letters.prepend(("A".ord + remainder).chr)
    end
    letters.join
  end
end
