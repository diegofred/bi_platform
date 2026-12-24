require "rails_helper"

RSpec.describe CorrelationIdMiddleware do
  let(:app) { ->(_env) { [ 200, {}, [ Current.correlation_id ] ] } }
  let(:middleware) { described_class.new(app) }

  it "sets the Current correlation id from the resolved request id" do
    status, _headers, body = middleware.call({ "action_dispatch.request_id" => "req-abc" })

    expect(status).to eq(200)
    expect(body.first).to eq("req-abc")
  end

  it "generates a fresh id when the env carries none" do
    _status, _headers, body = middleware.call({})

    expect(body.first).to be_present
    expect(body.first).not_to eq("req-abc")
  end
end
