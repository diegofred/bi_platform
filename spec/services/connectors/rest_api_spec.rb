require "rails_helper"
require "stringio"

RSpec.describe Connectors::RestApi do
  # The stub API lives at a loopback URL, so the connector is constructed
  # with the loopback address allowlisted (in production the allowlist comes
  # from the organization via the tenant context, T-02/D-07).
  subject(:connector) { described_class.new(configuration, credentials, allowlist: allowlist) }

  let(:allowlist) { [ "127.0.0.1" ] }
  let(:configuration) do
    { "base_url" => "http://127.0.0.1:8377", "path" => "/items",
      "pagination" => "page", "per_page" => 10 }
  end
  let(:credentials) { {} }

  after { connector.close }

  # Three stub pages (I-08 AC 1): 10 + 10 + 5 rows; the short last page ends
  # the page walk. Rows carry typed values so discovery and extraction are
  # exercised against realistic JSON.
  def item_rows(page, count, offset = 0)
    (1..count).map do |i|
      id = offset + i
      { "id" => id, "name" => "item #{id}", "amount" => id * 10,
        "score" => id * 0.5, "active" => id.even?,
        "updated_at" => "2026-01-01T00:#{format('%02d', id - 1)}:00Z" }
    end
  end

  # WebMock matches query strings exactly unless the stub URL is a regex,
  # so every stub targets the collection URL by regex and asserts query
  # params through `with(query: hash_including(...))` where they matter.
  def stub_page(page, rows, headers: {}, body: nil)
    stub_request(:get, %r{http://127\.0\.0\.1:8377/items(\?|\z)})
      .with(query: hash_including("page" => page.to_s))
      .to_return(status: 200, headers: headers,
                 body: body || { "data" => rows }.to_json)
  end

  def stub_catalog
    stub_page(1, item_rows(1, 10))
    stub_page(2, item_rows(2, 10, 10))
    stub_page(3, item_rows(3, 5, 20))
  end

  def extracted_rows(**options)
    rows = []
    connector.extract(table: "items", **options) { |batch| rows.concat(batch) }
    rows
  end

  it_behaves_like "a connector implementing the contract"

  it "reports the REST API capabilities (I-08 contract)" do
    expect(connector.capabilities)
      .to eq(incremental_sync: true, schema_discovery: true, pagination: true, read_only: true)
  end

  describe "#test_connection" do
    it "succeeds against the stub API" do
      stub_page(1, [])

      expect(connector.test_connection).to be(true)
    end

    it "fails with a safe error on an HTTP failure" do
      stub_request(:get, %r{http://127\.0\.0\.1:8377/items}).to_return(status: 500, body: "boom")

      expect { connector.test_connection }
        .to raise_error(described_class::ConnectionError, /HTTP 500/)
    end

    it "fails with a safe error when the base_url is missing or invalid" do
      broken = described_class.new({ "path" => "/items" }, {}, allowlist: allowlist)

      expect { broken.test_connection }
        .to raise_error(described_class::ConnectionError, /base_url/)
    end

    it "fails for an unresolvable host and never includes a connection string" do
      unreachable = described_class.new(
        configuration.merge("base_url" => "http://no-such-host.invalid"),
        credentials, allowlist: allowlist
      )

      expect { unreachable.test_connection }
        .to raise_error(described_class::ConnectionError) { |e| expect(e.message).not_to include("http://") }
    ensure
      unreachable&.close
    end

    it "never leaks credentials into the logs on failure" do
      io = StringIO.new
      original_logger = Rails.logger
      Rails.logger = Logger.new(io)
      secret_source = described_class.new(
        configuration.merge("base_url" => "http://no-such-host.invalid"),
        { "bearer_token" => "logged-secret-token" }, allowlist: allowlist
      )

      expect { secret_source.test_connection }.to raise_error(described_class::ConnectionError)
      expect(io.string).not_to include("logged-secret-token")
    ensure
      Rails.logger = original_logger
      secret_source&.close
    end
  end

  describe "auth (I-08 recorded decision: API key + Bearer, no OAuth2)" do
    it "sends the API key under the configured header" do
      keyed = described_class.new(
        configuration.merge("auth_type" => "api_key"),
        { "api_key" => "secret-api-key-123" }, allowlist: allowlist
      )
      stub = stub_request(:get, %r{http://127\.0\.0\.1:8377/items})
             .with(headers: { "X-Api-Key" => "secret-api-key-123" })
             .to_return(status: 200, body: { "data" => [] }.to_json)

      keyed.test_connection

      expect(stub).to have_been_requested
    ensure
      keyed&.close
    end

    it "sends the bearer token as the Authorization header" do
      bearer = described_class.new(
        configuration.merge("auth_type" => "bearer"),
        { "bearer_token" => "secret-bearer-456" }, allowlist: allowlist
      )
      stub = stub_request(:get, %r{http://127\.0\.0\.1:8377/items})
             .with(headers: { "Authorization" => "Bearer secret-bearer-456" })
             .to_return(status: 200, body: { "data" => [] }.to_json)

      bearer.test_connection

      expect(stub).to have_been_requested
    ensure
      bearer&.close
    end

    it "fails safely when the configured auth credentials are missing" do
      broken = described_class.new(
        configuration.merge("auth_type" => "bearer"), {}, allowlist: allowlist
      )

      expect { broken.test_connection }
        .to raise_error(described_class::ConnectionError, /bearer_token/)
    ensure
      broken&.close
    end
  end

  describe "#list_tables and table naming" do
    it "exposes the collection path as a single table" do
      expect(connector.list_tables).to eq([ "items" ])
    end

    it "derives a safe table name from the path" do
      derived = described_class.new({ "base_url" => "http://127.0.0.1:8377", "path" => "/v2/sales-records/" },
                                    {}, allowlist: allowlist)

      expect(derived.list_tables).to eq([ "sales_records" ])
    ensure
      derived&.close
    end

    it "honors an explicit table_name" do
      named = described_class.new(configuration.merge("table_name" => "sales"), {}, allowlist: allowlist)

      expect(named.list_tables).to eq([ "sales" ])
    ensure
      named&.close
    end
  end

  describe "#describe_table and #discover_schema" do
    before { stub_page(1, item_rows(1, 3) + [ { "id" => 4, "name" => nil, "amount" => 40, "score" => 2.0, "active" => false, "updated_at" => "2026-01-01T00:03:00Z" } ]) }

    it "infers information_schema-style columns from a bounded sample" do
      description = connector.describe_table("items")

      expect(description[:name]).to eq("items")
      expect(description[:columns]).to contain_exactly(
        { name: "id", type: "integer", nullable: false },
        { name: "name", type: "text", nullable: true },
        { name: "amount", type: "integer", nullable: false },
        { name: "score", type: "numeric", nullable: false },
        { name: "active", type: "boolean", nullable: false },
        { name: "updated_at", type: "timestamp", nullable: false }
      )
    end

    it "returns empty columns for an unknown table" do
      expect(connector.describe_table("other")[:columns]).to be_empty
    end

    it "discovers the single collection table" do
      expect(connector.discover_schema.map { |table| table[:name] }).to eq([ "items" ])
    end
  end

  describe "#extract (page pagination, I-08 AC 1)" do
    before { stub_catalog }

    it "walks all three pages and matches the source row count" do
      rows = extracted_rows

      expect(rows.size).to eq(25)
      expect(rows.first).to include("id" => 1, "name" => "item 1", "amount" => 10)
      expect(rows.last).to include("id" => 25)
      expect(a_request(:get, %r{http://127\.0\.0\.1:8377/items})).to have_been_made.times(3)
    end

    it "streams in bounded batches (block and enumerator forms)" do
      batch_sizes = []
      connector.extract(table: "items", batch_size: 10) { |batch| batch_sizes << batch.size }

      expect(batch_sizes).to eq([ 10, 10, 5 ])
      expect(connector.extract(table: "items")).to be_an(Enumerator)
    end

    it "respects the total row limit" do
      rows = extracted_rows(limit: 7)

      expect(rows.size).to eq(7)
      expect(rows.last["id"]).to eq(7)
    end

    it "rejects an unknown table" do
      expect { connector.extract(table: "other") { |batch| batch } }
        .to raise_error(described_class::QueryError, /unknown table/)
    end

    it "enforces the row cap" do
      capped = described_class.new(configuration.merge("max_rows" => 5), {}, allowlist: allowlist)

      expect { capped.extract(table: "items") { |batch| batch } }
        .to raise_error(described_class::QueryError, /row cap/)
    ensure
      capped&.close
    end
  end

  describe "#extract (cursor pagination)" do
    let(:configuration) do
      { "base_url" => "http://127.0.0.1:8377", "path" => "/items",
        "pagination" => "cursor", "per_page" => 10 }
    end

    before do
      stub_request(:get, %r{http://127\.0\.0\.1:8377/items})
        .with(query: hash_including("per_page" => "10"))
        .to_return(status: 200, body: { "data" => item_rows(1, 10), "next_cursor" => "c1" }.to_json)
      stub_request(:get, %r{http://127\.0\.0\.1:8377/items})
        .with(query: hash_including("cursor" => "c1"))
        .to_return(status: 200, body: { "data" => item_rows(2, 10, 10), "next_cursor" => "c2" }.to_json)
      stub_request(:get, %r{http://127\.0\.0\.1:8377/items})
        .with(query: hash_including("cursor" => "c2"))
        .to_return(status: 200, body: { "data" => item_rows(3, 5, 20) }.to_json)
    end

    it "follows the next_cursor pointer until it disappears" do
      rows = extracted_rows

      expect(rows.size).to eq(25)
      expect(a_request(:get, %r{http://127\.0\.0\.1:8377/items})).to have_been_made.times(3)
    end
  end

  describe "#extract (next-link pagination)" do
    let(:configuration) do
      { "base_url" => "http://127.0.0.1:8377", "path" => "/items",
        "pagination" => "link", "per_page" => 10 }
    end

    before do
      stub_request(:get, %r{http://127\.0\.0\.1:8377/items}).to_return(
        status: 200,
        body: { "data" => item_rows(1, 10),
                "next_page_url" => "http://127.0.0.1:8377/items?page=2" }.to_json
      )
      stub_request(:get, %r{http://127\.0\.0\.1:8377/items}).with(query: hash_including("page" => "2")).to_return(
        status: 200,
        body: { "data" => item_rows(2, 5, 10) }.to_json
      )
    end

    it "follows same-host next links until they disappear" do
      rows = extracted_rows

      expect(rows.size).to eq(15)
      expect(a_request(:get, %r{http://127\.0\.0\.1:8377/items})).to have_been_made.times(2)
    end

    it "refuses a next link pointing at another host" do
      stub_request(:get, %r{http://127\.0\.0\.1:8377/items}).to_return(
        status: 200,
        body: { "data" => item_rows(1, 2),
                "next_page_url" => "https://evil.example.com/items?page=2" }.to_json
      )

      expect { extracted_rows }
        .to raise_error(described_class::QueryError, /outside the configured API host/)
    end
  end

  describe "rate limiting (I-08 AC 2)" do
    before do
      stub = stub_request(:get, %r{http://127\.0\.0\.1:8377/items})
             .with(query: hash_including("page" => "1"))
      stub.to_return(status: 429, headers: { "Retry-After" => "0" }, body: "")
          .to_return(status: 200, body: { "data" => item_rows(1, 10) }.to_json)
      stub_page(2, item_rows(2, 5, 10))
      allow(connector).to receive(:sleep_retry)
    end

    it "backs off and retries a transient 429" do
      rows = extracted_rows

      expect(rows.size).to eq(15)
      expect(connector).to have_received(:sleep_retry).with(0)
    end

    it "uses exponential backoff when Retry-After is absent" do
      stub_request(:get, %r{http://127\.0\.0\.1:8377/items})
        .with(query: hash_including("page" => "1"))
        .to_return(status: 429, body: "")
        .to_return(status: 200, body: { "data" => item_rows(1, 3) }.to_json)

      extracted_rows

      expect(connector).to have_received(:sleep_retry).with(1.0)
    end

    it "fails terminally after the configured retries on a persistent 429" do
      limited = described_class.new(configuration.merge("max_retries" => 2, "retry_backoff_s" => 0.1),
                                    {}, allowlist: allowlist)
      stub_request(:get, %r{http://127\.0\.0\.1:8377/items}).to_return(status: 429, body: "")
      allow(limited).to receive(:sleep_retry)

      expect { limited.extract(table: "items") { |batch| batch } }
        .to raise_error(described_class::QueryError, /rate limit.*2 retries/)
      expect(a_request(:get, %r{http://127\.0\.0\.1:8377/items})).to have_been_made.times(3)
    ensure
      limited&.close
    end
  end

  describe "incremental extraction (I-08 AC 4)" do
    before { stub_catalog }

    it "fetches only rows newer than the updated_at cursor" do
      rows = extracted_rows(cursor: { column: "updated_at", value: "2026-01-01T00:05:00Z" })

      # item 6 carries updated_at 00:05:00; the comparison is strict (>).
      expect(rows.map { |row| row["id"] }).to eq([ 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25 ])
    end

    it "orders each batch by the cursor column so the checkpoint is the batch maximum" do
      batches = []
      connector.extract(table: "items", cursor: { column: "updated_at", value: "2026-01-01T00:05:00Z" },
                        batch_size: 4) { |batch| batches << batch }

      batches.each do |batch|
        ids = batch.map { |row| row["id"] }
        expect(ids).to eq(ids.sort)
      end
    end

    it "rejects an invalid cursor column" do
      expect { extracted_rows(cursor: { column: "a b", value: 1 }) }.to raise_error(ArgumentError)
    end

    it "fails safely when a row lacks the cursor column" do
      stub_page(1, [ { "id" => 1 } ])

      expect { extracted_rows(cursor: { column: "updated_at", value: "2026-01-01T00:00:00Z" }) }
        .to raise_error(described_class::QueryError, /cursor column/)
    end
  end

  describe "response handling" do
    it "rejects a non-JSON body" do
      stub_page(1, [], body: "<html>not json</html>")

      expect { extracted_rows }.to raise_error(described_class::QueryError, /not valid JSON/)
    end

    it "rejects rows that are not JSON objects" do
      stub_page(1, [], body: { "data" => [ 1, 2 ] }.to_json)

      expect { extracted_rows }.to raise_error(described_class::QueryError, /unexpected row shape/)
    end

    it "rejects an unexpected response envelope" do
      stub_page(1, [], body: { "items" => [] }.to_json)

      expect { extracted_rows }.to raise_error(described_class::QueryError, /unexpected API response shape/)
    end

    it "does not follow redirects" do
      stub_request(:get, %r{http://127\.0\.0\.1:8377/items}).to_return(status: 302, headers: { "Location" => "/elsewhere" })

      expect { connector.test_connection }.to raise_error(described_class::ConnectionError, /redirect/)
    end

    it "enforces the response size cap" do
      capped = described_class.new(configuration.merge("max_response_bytes" => 100), {}, allowlist: allowlist)
      stub_page(1, item_rows(1, 10))

      expect { capped.extract(table: "items") { |batch| batch } }
        .to raise_error(described_class::QueryError, /response size cap/)
    ensure
      capped&.close
    end
  end

  describe "SSRF guard (I-08 AC 5, D-07)" do
    it "refuses a base URL that resolves into a blocked range" do
      metadata = described_class.new(
        { "base_url" => "http://169.254.169.254/latest/meta-data", "path" => "/" },
        {}, allowlist: allowlist
      )

      expect { metadata.test_connection }
        .to raise_error(described_class::ConnectionError, /blocked/)
    ensure
      metadata&.close
    end

    it "refuses a private-range base URL that is not allowlisted" do
      private_source = described_class.new(
        { "base_url" => "http://10.0.0.1:8080/items", "path" => "/" },
        {}, allowlist: allowlist
      )

      expect { private_source.test_connection }.to raise_error(described_class::ConnectionError)
    ensure
      private_source&.close
    end

    it "allows a host the organization explicitly allowlists" do
      stub_page(1, [])

      expect(connector.test_connection).to be(true)
    end
  end
end
