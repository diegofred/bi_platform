require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
# require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
require "action_cable/engine"
# require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module BiPlatform
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Background jobs run on Sidekiq (plan §22.2); Redis is configured in
    # config/initializers/sidekiq.rb.
    config.active_job.queue_adapter = :sidekiq

    # H-02 — request observability (plan §21.3): the correlation middleware
    # runs just inside ActionDispatch::RequestId (which has already resolved
    # the request id) and inside ActionDispatch::Executor (so the Current
    # context it writes is reset around each request); the error reporter
    # wraps the rest of the stack so unhandled exceptions are reported
    # before they escape. The stack is configured before the initializers
    # run, when the app/ constants are not autoloadable yet, so the two
    # files are required here (the middleware classes only touch other app
    # constants at call time).
    require_relative "../app/middleware/correlation_id_middleware"
    require_relative "../app/middleware/error_reporter_middleware"
    config.middleware.insert_after ActionDispatch::RequestId, CorrelationIdMiddleware
    config.middleware.insert_after CorrelationIdMiddleware, ErrorReporterMiddleware

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # Don't generate system test files.
    config.generators.system_tests = nil
  end
end
