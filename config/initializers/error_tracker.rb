# H-02 — error-tracker selection (recorded decision default: adapter behind
# an interface, platform choice not blocking). The default is the
# self-contained Observability::ErrorTracker::NullAdapter, which reports
# into the structured log. Setting ERROR_TRACKER_ADAPTER to a class name
# (e.g. "MyErrorTrackerAdapter" responding to report(error, context:))
# swaps the backend without touching any call site.
Rails.application.config.after_initialize do
  custom = ENV["ERROR_TRACKER_ADAPTER"].presence
  if custom
    Observability::ErrorTracker.adapter = custom.constantize.new
  else
    Observability::ErrorTracker.adapter # materialize the default
  end
end
