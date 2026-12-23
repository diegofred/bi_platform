class HealthController < ActionController::Base
  # Verifies connectivity to PostgreSQL and Redis; returns 200 only when both
  # respond, 503 otherwise (plan §22.3 health checks).
  def show
    check_postgresql
    check_redis
    render json: { status: "ok", postgresql: "ok", redis: "ok" }, status: :ok
  rescue StandardError => e
    render json: { status: "unavailable", error: e.class.name }, status: :service_unavailable
  end

  private

  def check_postgresql
    ActiveRecord::Base.connection.execute("SELECT 1")
  end

  def check_redis
    Sidekiq.redis { |conn| conn.call("PING") }
  end
end
