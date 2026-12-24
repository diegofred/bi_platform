# H-02 — structured logging baseline (plan §21.3): every log record leaves
# the process as one JSON line carrying the correlation id, and every
# message is redacted by Observability::LogRedactor before it is written.
# The formatter is installed on each broadcast target of the Rails logger
# (Rails 8 uses a BroadcastLogger), after the framework has built it.
Rails.application.config.after_initialize do
  targets = Rails.logger.respond_to?(:broadcasts) ? Rails.logger.broadcasts : [ Rails.logger ]
  targets.each { |logger| logger.formatter = Observability::JsonLogFormatter.new }
end

# H-02 — the correlation and error-reporting middleware are registered in
# config/application.rb: the middleware stack is compiled and frozen before
# after_initialize runs, and the app/ constants are not autoloadable during
# plain initializers — string class names there resolve lazily at compile
# time. This initializer only installs the JSON formatter.
