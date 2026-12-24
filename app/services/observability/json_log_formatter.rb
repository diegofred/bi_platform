module Observability
  # H-02 — the structured JSON log formatter (plan §21.3: every operation
  # carries a correlation identifier). One line of JSON per log record, with
  # the correlation id resolved from the Current context (set per request by
  # CorrelationIdMiddleware and per job by the ApplicationJob/Sidekiq
  # propagation), and every message passed through the LogRedactor before it
  # leaves the process.
  class JsonLogFormatter < Logger::Formatter
    # Tagging support: Rails' loggers delegate push_tags/pop_tags to their
    # formatter, so the JSON formatter must answer the same API; tags are
    # carried as a JSON field instead of a text prefix.
    include ActiveSupport::TaggedLogging::Formatter

    def call(severity, time, progname, message)
      payload = {
        severity: severity,
        timestamp: time.utc.iso8601(3),
        message: Observability::LogRedactor.redact(message_text(message)),
        correlation_id: Current.correlation_id
      }.compact
      payload[:tags] = current_tags if current_tags.present?
      payload[:progname] = progname if progname.present? && progname != severity

      "#{ActiveSupport::JSON.encode(payload)}\n"
    end

    private

    def message_text(message)
      return "#{message.class}: #{message.message}" if message.is_a?(Exception)

      message.to_s
    end
  end
end
