module Observability
  # H-02 — the error-tracking boundary (plan §3 "error platform"). The
  # recorded decision default keeps the platform choice open: the tracker is
  # an adapter interface with a self-contained default, so introducing a real
  # backend later is one adapter class plus an environment variable, and no
  # call site changes.
  #
  # The default adapter reports into the structured log (with the
  # correlation id the formatter attaches), which satisfies the "unhandled
  # exceptions are reported" acceptance criterion without an external
  # dependency. Reporting is best-effort: a tracker outage must never mask
  # the original error.
  class ErrorTracker
    class NullAdapter
      def report(error, context: {})
        Rails.logger.error(
          "[error_tracker] #{error.class.name}: #{LogRedactor.redact(error.message)} " \
          "context=#{context.map { |k, v| "#{k}=#{v}" }.join(' ')}"
        )
        true
      end
    end

    class << self
      attr_writer :adapter

      def adapter
        @adapter ||= NullAdapter.new
      end

      def report(error, context: {})
        adapter.report(error, context: context)
      rescue StandardError => e
        Rails.logger.warn("[error_tracker] reporting failed: #{e.class}")
        false
      end
    end
  end
end
