# H-02 — shared helpers for the metric-emission specs: capture the
# Observability::Metrics notification events published while a block runs.
def capture_metric_events
  events = []
  subscriber = ActiveSupport::Notifications.subscribe(Observability::Metrics::EVENT_NAME) do |*, payload|
    events << payload
  end
  yield
  events
ensure
  ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
end

def metric_event(events, name)
  events.find { |event| event[:metric] == name }
end
