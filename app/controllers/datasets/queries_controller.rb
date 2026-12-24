# Q-06 — the HTTP boundary of the Query Engine (plan §15): a dataset-scoped
# run endpoint the report builder (R-02) and dashboards (R-06) consume. The
# controller holds no engine logic — it authorizes, bounds the payload,
# validates the definition through Q-01 and delegates execution to the Q-04
# executor (which re-checks authorization and records the execution).
#
# Error contract (§15.2: stable code + safe message, consistent JSON shape):
#   400 missing_query | 403 forbidden / dataset_not_authorized |
#   409 dataset_stale / dataset_not_materialized |
#   413 payload_too_large | 422 invalid_query / dataset_mismatch /
#       query_timeout / query_failed / connection_failed |
#   429 rate_limited
# No SQL text, identifiers or credentials ever reach the response.
class Datasets::QueriesController < ApplicationController
  include QueryConcurrencyLimit
  after_action :verify_authorized

  # Q-06 AC 4 — rate-limiting hook on the query endpoint (plan §15.2),
  # H-03: the budget holder is the authenticated user (falling back to the
  # IP when unauthenticated, which cannot reach this action anyway). The
  # limits are the uniform env-configurable defaults of RateLimits; the
  # count lives in Rails.cache and is inert only under a non-counting
  # cache store (the test null store). Rack-attack adds the per-IP outer
  # throttle and QueryConcurrencyLimit the per-org concurrency cap.
  before_action :enforce_query_rate_limit, only: :create
  around_action :enforce_query_concurrency, only: :create

  def create
    authorize dataset, :show?

    payload = query_payload
    return if payload.nil?
    return if payload_too_large?(payload)

    validation = QueryEngine::Validator.validate(payload, organization: Current.organization)
    return render_invalid(validation) unless validation.valid?

    definition = validation.definition
    unless definition.dataset == dataset.slug
      return render_error(:dataset_mismatch,
                          "the query definition must target dataset \"#{dataset.slug}\"",
                          :unprocessable_entity)
    end

    result = QueryEngine::Executor.execute_definition(
      definition, organization: Current.organization, user: Current.user,
      authorizer: QueryEngine::PolicyAuthorizer.new(Current.user)
    )
    render json: result_json(result)
  rescue QueryEngine::ExecutionError => e
    render json: { error: { code: e.code.to_s, message: e.message } },
           status: execution_status(e.code)
  end

  private

  def dataset
    # Tenant-scoped lookup (T-02): a dataset of another organization is 404.
    @dataset ||= Current.organization.datasets.find(params[:dataset_id])
  end

  # Strong-params boundary: the definition must arrive under :query as an
  # object or a JSON string; its contents are then allowlisted by the Q-01
  # validator (known fields, §11.3 operators, size bounds) — never trusted.
  def query_payload
    raw = params.require(:query)
    raw.is_a?(String) ? raw : raw.to_unsafe_h
  rescue ActionController::ParameterMissing
    render_error(:missing_query, "the request must carry a query definition", :bad_request)
    nil
  end

  # AC 3 — the HTTP layer answers an oversized payload with 413 before any
  # parsing; the validator keeps the same bound for service-level callers.
  def payload_too_large?(payload)
    size = payload.is_a?(String) ? payload.bytesize : payload.to_json.bytesize
    return false unless size > QueryEngine::Validator::MAX_PAYLOAD_BYTES

    render_error(:payload_too_large,
                 "the query payload exceeds the maximum size of #{QueryEngine::Validator::MAX_PAYLOAD_BYTES} bytes",
                 :payload_too_large)
    true
  end

  def render_invalid(validation)
    render json: {
      error: {
        code: "invalid_query",
        message: "the query definition is invalid",
        details: validation.errors.map { |issue| { code: issue.code.to_s, message: issue.message } }
      }
    }, status: :unprocessable_entity
  end

  def execution_status(code)
    case code
    when :dataset_not_authorized then :forbidden
    when :dataset_stale, :dataset_not_materialized then :conflict
    else :unprocessable_entity
    end
  end

  def enforce_query_rate_limit
    key = "query_rate_limit:#{Current.user&.id || request.remote_ip}"
    count = Rails.cache.increment(key, 1, expires_in: RateLimits::QUERY_WINDOW_SECONDS.seconds)
    rate_limited if count && count > RateLimits::QUERY_PER_USER
  end

  def rate_limited
    render json: { error: { code: "rate_limited", message: "too many queries, try again later" } },
           status: :too_many_requests
  end

  def render_error(code, message, status)
    render json: { error: { code: code.to_s, message: message } }, status: status
  end

  # The Q-04 normalized result (ResultFormatter shape) plus the execution
  # record's safe attributes. Query output only — no secrets can appear here.
  def result_json(result)
    {
      columns: result.columns,
      rows: result.rows,
      row_count: result.row_count,
      truncated: result.truncated,
      duration_ms: result.duration_ms,
      cache_hit: result.execution.cache_hit,
      query_execution_id: result.execution.id
    }
  end
end
