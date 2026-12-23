require "rails_helper"
require "stringio"

RSpec.describe Connectors::ConnectionGuard do
  subject(:guard) do
    described_class.new(
      allowlist: allowlist,
      max_rows: 100,
      max_response_bytes: 1024,
      connect_timeout_s: 1,
      read_timeout_s: 1
    )
  end

  let(:allowlist) { [] }

  describe "#validate_target!" do
    %w[
      127.0.0.1
      127.8.8.8
      10.1.2.3
      172.16.0.9
      172.31.255.255
      192.168.1.10
      169.254.169.254
      0.0.0.0
      ::1
      fe80::1
      fd12::1
      ::ffff:10.0.0.1
      ::ffff:127.0.0.1
    ].each do |host|
      it "refuses the blocked host #{host} (D-07 AC 1)" do
        expect { guard.validate_target!(host, 5432) }
          .to raise_error(described_class::BlockedHostError)
      end
    end

    it "allows a public IP literal and pins it as the connect address" do
      expect(guard.validate_target!("93.184.216.34", 443)).to eq("93.184.216.34")
    end

    it "allows a public IPv6 literal" do
      expect(guard.validate_target!("2606:4700:4700::1111", 443)).to eq("2606:4700:4700::1111")
    end

    it "refuses a hostname that resolves into a blocked range (SSRF via DNS)" do
      allow(guard).to receive(:resolve).with("internal.example")
                                       .and_return([ IPAddr.new("10.0.0.5") ])

      expect { guard.validate_target!("internal.example", 5432) }
        .to raise_error(described_class::BlockedHostError)
    end

    it "refuses a hostname when ANY resolved address is blocked (rebinding defense)" do
      allow(guard).to receive(:resolve).with("rebinding.example").and_return(
        [ IPAddr.new("93.184.216.34"), IPAddr.new("10.0.0.5") ]
      )

      expect { guard.validate_target!("rebinding.example", 5432) }
        .to raise_error(described_class::BlockedHostError)
    end

    it "refuses a host that does not resolve" do
      allow(guard).to receive(:resolve).with("nope.example").and_return([])

      expect { guard.validate_target!("nope.example", 5432) }
        .to raise_error(described_class::InvalidTargetError, /does not resolve/)
    end

    it "refuses a blank host" do
      expect { guard.validate_target!("", 5432) }
        .to raise_error(described_class::InvalidTargetError, /blank/)
    end

    [ 0, 65_536, -1, "not-a-port", nil ].each do |port|
      it "refuses the invalid port #{port.inspect}" do
        expect { guard.validate_target!("93.184.216.34", port) }
          .to raise_error(described_class::InvalidTargetError)
      end
    end

    it "accepts a numeric-string port" do
      expect(guard.validate_target!("93.184.216.34", "5432")).to eq("93.184.216.34")
    end

    context "when the org allowlists the host explicitly" do
      let(:allowlist) { %w[127.0.0.1 db.internal.example] }

      it "allows an allowlisted blocked host" do
        expect(guard.validate_target!("127.0.0.1", 5432)).to eq("127.0.0.1")
      end

      it "allows an allowlisted hostname that resolves into a private range" do
        allow(guard).to receive(:resolve).with("db.internal.example")
                                         .and_return([ IPAddr.new("10.0.0.5") ])

        expect(guard.validate_target!("db.internal.example", 3306)).to eq("10.0.0.5")
      end

      it "still refuses a blocked host that is not allowlisted" do
        expect { guard.validate_target!("10.1.2.3", 5432) }
          .to raise_error(described_class::BlockedHostError)
      end
    end

    context "when the org allowlists a network (CIDR)" do
      let(:allowlist) { %w[10.0.0.0/8] }

      it "allows hosts inside the allowlisted network" do
        expect(guard.validate_target!("10.1.2.3", 5432)).to eq("10.1.2.3")
      end

      it "still refuses hosts outside it" do
        expect { guard.validate_target!("192.168.0.1", 5432) }
          .to raise_error(described_class::BlockedHostError)
      end
    end

    it "matches allowlist hostnames case-insensitively" do
      strict = described_class.new(allowlist: [ "DB.INTERNAL.EXAMPLE" ])
      allow(strict).to receive(:resolve).with("db.internal.example")
                                        .and_return([ IPAddr.new("10.0.0.5") ])

      expect(strict.validate_target!("db.internal.example", 3306)).to eq("10.0.0.5")
    end
  end

  describe "#tls_options" do
    it "always reports TLS verification as enabled" do
      expect(guard.tls_options).to eq(verify: true, verify_mode: OpenSSL::SSL::VERIFY_PEER)
    end

    it "rejects any attempt to disable verification via configuration (D-07 AC 2)" do
      [ "verify_mode" => "VERIFY_NONE", verify: false,
       ssl_verify_mode: OpenSSL::SSL::VERIFY_NONE, verify_callback: "evil", insecure: true ]
        .each do |override|
        expect { guard.tls_options(override) }
          .to raise_error(described_class::TlsVerificationRequiredError)
      end
    end

    it "allows unrelated TLS options while keeping verification on" do
      options = guard.tls_options(ca_file: "/path/to/ca.pem")

      expect(options[:verify_mode]).to eq(OpenSSL::SSL::VERIFY_PEER)
      expect(options[:ca_file]).to eq("/path/to/ca.pem")
    end
  end

  describe "caps" do
    it "accepts usage within the configured caps" do
      expect { guard.check_row_count!(100) }.not_to raise_error
      expect { guard.check_response_size!(1024) }.not_to raise_error
    end

    it "raises CapExceededError over the row cap (D-07 AC 3)" do
      expect { guard.check_row_count!(101) }
        .to raise_error(described_class::CapExceededError, /row cap/)
    end

    it "raises CapExceededError over the response size cap (D-07 AC 3)" do
      expect { guard.check_response_size!(1025) }
        .to raise_error(described_class::CapExceededError, /size cap/)
    end
  end

  describe ".sanitize" do
    it "removes caller-declared secret values" do
      sanitized = described_class.sanitize("auth failed for pw-hunter2 on db", secrets: [ "pw-hunter2" ])

      expect(sanitized).not_to include("pw-hunter2")
      expect(sanitized).to include(described_class::REDACTED)
    end

    it "redacts user:password@ connection strings" do
      sanitized = described_class.sanitize(
        "could not connect to postgres://bi_reader:s3cr3t-pw@db.example:5432/analytics"
      )

      expect(sanitized).not_to include("s3cr3t-pw")
      expect(sanitized).not_to include("bi_reader:s3cr3t-pw")
      expect(sanitized).to include("postgres://#{described_class::REDACTED}:#{described_class::REDACTED}@")
    end

    it "redacts password/token assignments and Bearer tokens" do
      sanitized = described_class.sanitize(
        'error: password=hunter2 token=abc123 Authorization: Bearer eyJhbGciOiJIUzI1.x.y'
      )

      expect(sanitized).not_to include("hunter2")
      expect(sanitized).not_to include("abc123")
      expect(sanitized).not_to include("eyJhbGciOiJIUzI1")
    end

    it "leaves messages without secret material intact" do
      expect(described_class.sanitize("connection ok")).to eq("connection ok")
    end

    it "proven end-to-end: a sanitized error logged through Rails contains no secret (D-07 AC 4)" do
      io = StringIO.new
      original_logger = Rails.logger
      Rails.logger = Logger.new(io)

      secret = "sup3r-secret-pw"
      raw = "connect failed: mysql://bi_reader:#{secret}@db.internal:3306/bi password=#{secret}"
      Rails.logger.error(described_class.sanitize(raw, secrets: [ secret ]))

      expect(io.string).not_to include(secret)
    ensure
      Rails.logger = original_logger
    end
  end

  # Integration against fake local endpoints (loopback allowlisted for the
  # test org — the same path a real allowlisted internal source would take).
  describe "#http_connection against a fake endpoint" do
    let(:allowlist) { %w[127.0.0.1] }

    it "enforces the read timeout against a slow endpoint (D-07 AC 3)" do
      server, _port, server_thread = fake_server(accept_then_sleep: 30)
      http = guard.http_connection("127.0.0.1", server.addr[1])

      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { http.get("/") }.to raise_error(Net::ReadTimeout)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start

      expect(elapsed).to be < 5
    ensure
      server_thread&.kill
      server_thread&.join(1)
      server&.close
    end

    it "enforces the response size cap against a large endpoint (D-07 AC 3)" do
      server, _port, server_thread = fake_server(payload_bytes: 20_000)
      http = guard.http_connection("127.0.0.1", server.addr[1])

      bytes = 0
      expect do
        http.get("/") { |chunk| guard.check_response_size!(bytes += chunk.bytesize) }
      end.to raise_error(described_class::CapExceededError, /size cap/)
    ensure
      server_thread&.kill
      server_thread&.join(1)
      server&.close
    end

    it "aborts the TLS connection when the certificate cannot be verified (D-07 AC 2)" do
      server, port, server_thread = fake_tls_server
      http = guard.http_connection("127.0.0.1", port, use_ssl: true)

      # The fake endpoint presents a self-signed certificate; forced
      # verification must abort the connection, and no configuration can
      # turn the check off (tls_options raises on any attempt).
      expect { http.get("/") }.to raise_error(OpenSSL::SSL::SSLError)
    ensure
      server_thread&.kill
      server_thread&.join(1)
      server&.close
    end

    it "refuses a target that is not allowlisted even for a local fake endpoint" do
      open_guard = described_class.new(allowlist: [])

      expect { open_guard.http_connection("127.0.0.1", 8080) }
        .to raise_error(described_class::BlockedHostError)
    end

    private

    def fake_server(accept_then_sleep: nil, payload_bytes: nil)
      server = TCPServer.new("127.0.0.1", 0)
      thread = Thread.new do
        loop do
          client = server.accept
          if accept_then_sleep
            sleep accept_then_sleep
          else
            client.write("HTTP/1.1 200 OK\r\nContent-Length: #{payload_bytes}\r\n\r\n#{'x' * payload_bytes}")
          end
          client.close
        rescue StandardError
          break
        end
      end
      [ server, server.addr[1], thread ]
    end

    def fake_tls_server
      key = OpenSSL::PKey::RSA.new(2048)
      cert = OpenSSL::X509::Certificate.new
      cert.subject = cert.issuer = OpenSSL::X509::Name.parse("CN=localhost")
      cert.not_before = Time.now - 60
      cert.not_after = Time.now + 3600
      cert.public_key = key.public_key
      cert.serial = 1
      cert.version = 2
      cert.sign(key, OpenSSL::Digest.new("SHA256"))

      server = TCPServer.new("127.0.0.1", 0)
      context = OpenSSL::SSL::SSLContext.new
      context.cert = cert
      context.key = key
      tls_server = OpenSSL::SSL::SSLServer.new(server, context)
      thread = Thread.new do
        loop do
          tls_server.accept&.close
        rescue StandardError
          break
        end
      end
      [ server, server.addr[1], thread ]
    end
  end
end
