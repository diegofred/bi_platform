module Observability
  # H-02 — log redaction (plan §6.3/§8.4: secrets never reach the logs). Two
  # layers, applied at the single choke point (the JSON formatter):
  #
  # * Key-based: values that follow a secret-looking key (password=, token=,
  #   "api_key": ...) are replaced, and URL-embedded credentials
  #   (postgres://user:pass@host) lose their password part.
  # * Value-based: an explicit secrets list (the connector credential values
  #   the D-07 sanitize path already collects) is masked wherever it appears.
  #
  # Rails' parameter filtering (filter_parameter_logging.rb) keeps request
  # parameters out of the logs; this redactor covers everything else that is
  # logged directly.
  class LogRedactor
    MASK = "[REDACTED]"

    SECRET_KEY_PATTERN = /
      ((?:passw(?:ord)?|passwd|secret|token|api_?key|authorization|credentials|crypt|salt)
       ["']?\s*[:=]\s*["']?)
      ([^\s"',&}]+)
    /xi.freeze

    URL_CREDENTIALS_PATTERN = %r{(://[^:/\s]+:)([^@\s/]+)(@)}.freeze

    class << self
      def redact(message, secrets: [])
        text = message.to_s
        text = text.gsub(SECRET_KEY_PATTERN) { "#{Regexp.last_match(1)}#{MASK}" }
        text = text.gsub(URL_CREDENTIALS_PATTERN) { "#{Regexp.last_match(1)}#{MASK}#{Regexp.last_match(3)}" }
        secrets.each { |secret| text = text.gsub(secret.to_s, MASK) if secret.present? }
        text
      end
    end
  end
end
