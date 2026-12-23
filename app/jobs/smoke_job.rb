class SmokeJob
  include Sidekiq::Job

  def perform
    logger.info "processed"
  end
end
