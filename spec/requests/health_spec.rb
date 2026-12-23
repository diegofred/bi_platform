require 'rails_helper'

RSpec.describe 'Health check', type: :request do
  describe 'GET /up' do
    it 'returns 200 with PostgreSQL and Redis connectivity confirmed' do
      get '/up'

      expect(response.parsed_body).to eq(
        'status' => 'ok', 'postgresql' => 'ok', 'redis' => 'ok'
      )
    end
  end
end
