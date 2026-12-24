module Observability
  # H-02 — the §21.2 operational metrics baseline. One emitter, one transport:
  # every metric is published as an ActiveSupport::Notifications event
  # (`metric.observability`) so a subscriber (test harness, future exporter)
  # can consume them, and mirrored as one structured log line so they are
  # visible wherever the logs go. No per-feature metric logic: call sites only
  # `Metrics.record(name, value:, labels:)`.
  module Metrics
    EVENT_NAME = "metric.observability"

    module_function

    # value is a numeric gauge/counter sample; labels carry the dimensions the
    # plan names (source, organization, status, ...). Never raises: a metric
    # failure must not break the operation it observes.
    def record(name, value:, labels: {})
      payload = {
        metric: name.to_s,
        value: value.is_a?(Numeric) ? value : value.to_f,
        labels: labels.each_with_object({}) { |(k, v), h| h[k.to_s] = v.to_s }
      }
      ActiveSupport::Notifications.instrument(EVENT_NAME, payload)
      Rails.logger.info("[metric] #{format(payload)}")
      nil
    rescue StandardError => e
      Rails.logger.warn("[metric] emission failed: #{e.class}")
      nil
    end

    def format(payload)
      line = +"metric=#{payload[:metric]} value=#{payload[:value]}"
      payload[:labels].each { |key, value| line << " #{key}=#{value}" }
      line
    end
  end
end
