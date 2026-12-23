require "ipaddr"
require "net/http"
require "openssl"
require "resolv"
require "socket"

module Connectors
  # D-07 — Shared network-security guard for every connector (plan §8.4).
  #
  # One cross-connector control, owned by the connectors epic (not by each
  # adapter): destination validation against SSRF (loopback, link-local —
  # including the cloud metadata endpoint 169.254.169.254 — and private
  # ranges are refused unless the organization explicitly allowlists them),
  # hostnames resolved and pinned to validated addresses (DNS-rebinding
  # defense), TLS verification forced on with no configuration bypass,
  # bounded connect/read timeouts, row/response-size caps, and log
  # redaction so tokens, passwords and connection strings never reach a log.
  #
  # Connectors construct one guard per organization
  # (`ConnectionGuard.new(allowlist: organization.connector_host_allowlist)`)
  # and route every outbound connection through it. There is deliberately no
  # flag to disable any check: the guard fails closed.
  class ConnectionGuard
    BlockedHostError = Class.new(StandardError)
    InvalidTargetError = Class.new(StandardError)
    CapExceededError = Class.new(StandardError)
    TlsVerificationRequiredError = Class.new(StandardError)

    DEFAULT_CONNECT_TIMEOUT_S = 5
    DEFAULT_READ_TIMEOUT_S = 30
    DEFAULT_MAX_ROWS = 1_000_000
    DEFAULT_MAX_RESPONSE_BYTES = 64 * 1024 * 1024
    MAX_PORT = 65_535

    # Non-public ranges refused unless allowlisted (plan §8.4): unspecified,
    # loopback, private, link-local (covers the cloud metadata endpoint
    # 169.254.169.254), and carrier-grade NAT. IPv4-mapped IPv6 addresses
    # are normalized to IPv4 before the check, so ::ffff:10.0.0.1 is caught.
    BLOCKED_RANGES = [
      IPAddr.new("0.0.0.0/8"),
      IPAddr.new("127.0.0.0/8"),
      IPAddr.new("10.0.0.0/8"),
      IPAddr.new("172.16.0.0/12"),
      IPAddr.new("192.168.0.0/16"),
      IPAddr.new("169.254.0.0/16"),
      IPAddr.new("100.64.0.0/10"),
      IPAddr.new("::1/128"),
      IPAddr.new("fc00::/7"),
      IPAddr.new("fe80::/10")
    ].freeze

    # Unquoted hostname shape accepted for allowlist entries and validated by
    # Organization#connector_host_allowlist.
    HOSTNAME_RE =
      /\A[a-z0-9](?:[a-z0-9_-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9_-]{0,61}[a-z0-9])?)*\.?\z/

    # Verification-related option keys that must never be overridable.
    TLS_VERIFICATION_KEYS = %i[verify verify_mode ssl_verify_mode verify_callback insecure].freeze

    REDACTED = "[REDACTED]"

    CONNECTION_STRING_RE =
      %r{((?:postgres(?:ql)?|mysql2?|mongodb(?:\+srv)?|https?|rediss?)://)[^:\s/@]+:[^@\s/]+@}i
    SECRET_ASSIGNMENT_RE = /\b(password|passwd|pwd|token|secret|api_?key|access_key)\b\s*[:=]\s*\S+/i
    BEARER_RE = /\b(bearer)\s+[A-Za-z0-9._~+\/-]+/i

    attr_reader :allowlist, :max_rows, :max_response_bytes, :connect_timeout_s, :read_timeout_s

    def initialize(allowlist: [], max_rows: DEFAULT_MAX_ROWS, max_response_bytes: DEFAULT_MAX_RESPONSE_BYTES,
                   connect_timeout_s: DEFAULT_CONNECT_TIMEOUT_S, read_timeout_s: DEFAULT_READ_TIMEOUT_S)
      @allowlist = normalize_allowlist(allowlist)
      @max_rows = Integer(max_rows)
      @max_response_bytes = Integer(max_response_bytes)
      @connect_timeout_s = Integer(connect_timeout_s)
      @read_timeout_s = Integer(read_timeout_s)
    end

    # Validates host + port and returns the pinned, validated IP address to
    # connect to (never the hostname — a hostname could re-resolve to a
    # blocked address between validation and connection). Raises
    # BlockedHostError for non-public targets that are not allowlisted and
    # InvalidTargetError for malformed hosts/ports or unresolvable hosts.
    def validate_target!(host, port)
      validate_port!(port)
      raise InvalidTargetError, "host is blank" if host.blank?

      hostname = host.to_s.strip.downcase
      addresses = resolve(hostname)
      raise InvalidTargetError, "host #{hostname} does not resolve" if addresses.empty?
      return addresses.first.to_s if allowlisted?(hostname, addresses)

      blocked = addresses.find { |ip| blocked?(ip) }
      if blocked
        raise BlockedHostError,
              "connection to #{hostname} refused: target resolves into a blocked " \
              "(loopback, link-local, private or metadata) range"
      end

      addresses.first.to_s
    end

    # A guarded Net::HTTP connection: target validated and pinned, timeouts
    # bounded, TLS verification forced on when use_ssl. Callers must set the
    # Host header themselves when the original hostname differs from the
    # pinned IP.
    def http_connection(host, port, use_ssl: false)
      pinned_ip = validate_target!(host, port)
      http = Net::HTTP.new(pinned_ip, port)
      http.use_ssl = use_ssl
      apply_tls_options!(http) if use_ssl
      http.open_timeout = connect_timeout_s
      http.read_timeout = read_timeout_s
      http
    end

    # TLS options with verification permanently on (plan §8.4: "validar
    # certificados TLS; no desactivar la verificación"). Any attempt to
    # configure verification off — however spelled — is rejected, not
    # silently ignored, so a bypass can never creep in through a caller.
    def tls_options(overrides = {})
      overrides = overrides.transform_keys(&:to_sym)
      tampered = overrides.keys & TLS_VERIFICATION_KEYS
      if tampered.any?
        raise TlsVerificationRequiredError,
              "TLS verification cannot be disabled (attempted keys: #{tampered.join(", ")})"
      end

      { verify: true, verify_mode: OpenSSL::SSL::VERIFY_PEER }.merge(overrides)
    end

    def check_row_count!(count)
      return if count <= max_rows

      raise CapExceededError, "row cap exceeded: #{count} rows > #{max_rows}"
    end

    def check_response_size!(bytes)
      return if bytes <= max_response_bytes

      raise CapExceededError, "response size cap exceeded: #{bytes} bytes > #{max_response_bytes}"
    end

    # Removes secret material from a message before it is logged or shown:
    # caller-declared secret values first, then structural patterns
    # (user:password@ connection strings, password=/token= assignments,
    # Bearer tokens). Connectors must pass every error message and log line
    # through this before it leaves the connector layer.
    def self.sanitize(message, secrets: [])
      text = message.to_s.dup
      Array(secrets).map(&:to_s).each do |secret|
        next if secret.empty?

        text.gsub!(secret, REDACTED)
      end
      text.gsub!(CONNECTION_STRING_RE) { "#{Regexp.last_match(1)}#{REDACTED}:#{REDACTED}@" }
      text.gsub!(SECRET_ASSIGNMENT_RE) { "#{Regexp.last_match(1)}=#{REDACTED}" }
      text.gsub!(BEARER_RE) { "#{Regexp.last_match(1)} #{REDACTED}" }
      text
    end

    private

    def validate_port!(port)
      port = Integer(port)
      return port if port.between?(1, MAX_PORT)

      raise InvalidTargetError, "port out of range: #{port}"
    rescue TypeError, ArgumentError
      raise InvalidTargetError, "invalid port: #{port.inspect}"
    end

    # Resolves a hostname to every address it publishes (hosts file + DNS,
    # bounded by the connect timeout). IP literals skip resolution.
    def resolve(hostname)
      return [ normalize_ip(hostname) ] if ip_literal?(hostname)

      addresses = Resolv::Hosts.new.getaddresses(hostname)
      Resolv::DNS.open do |dns|
        dns.timeouts = [ connect_timeout_s ]
        addresses += dns.getresources(hostname, Resolv::DNS::Resource::IN::A).map(&:address)
        addresses += dns.getresources(hostname, Resolv::DNS::Resource::IN::AAAA).map(&:address)
      end
      raise InvalidTargetError, "host #{hostname} does not resolve" if addresses.empty?

      addresses.map { |address| normalize_ip(address) }.uniq
    rescue Resolv::ResolvError, IPAddr::InvalidAddressError
      raise InvalidTargetError, "host #{hostname} does not resolve"
    end

    def ip_literal?(value)
      IPAddr.new(value)
      true
    rescue IPAddr::InvalidAddressError
      false
    end

    def normalize_ip(address)
      ip = IPAddr.new(address.to_s)
      # IPv4-mapped IPv6 (::ffff:a.b.c.d) is normalized to its IPv4 form so
      # the blocked-range check cannot be bypassed through the mapped form.
      return IPAddr.new(ip.to_i & 0xFFFFFFFF, Socket::AF_INET) if ip.ipv6? && ip.ipv4_mapped?

      ip
    end

    def blocked?(ip)
      BLOCKED_RANGES.any? do |range|
        range.include?(ip)
      rescue IPAddr::Error
        false
      end
    end

    def normalize_allowlist(entries)
      Array(entries).map { |entry| entry.to_s.strip.downcase }.reject(&:empty?).uniq.map do |entry|
        begin
          IPAddr.new(entry)
        rescue IPAddr::InvalidAddressError
          entry
        end
      end
    end

    def allowlisted?(hostname, addresses)
      return true if allowlist.include?(hostname)

      addresses.any? do |ip|
        allowlist.any? do |entry|
          entry.is_a?(IPAddr) && (entry == ip || entry.include?(ip))
        end
      end
    end

    def apply_tls_options!(http)
      options = tls_options
      http.verify_mode = options[:verify_mode]
      http.ca_file = options[:ca_file] if options[:ca_file]
    end
  end
end
