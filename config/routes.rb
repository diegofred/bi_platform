Rails.application.routes.draw do
  resource :session
  resource :registration, only: %i[ new create ]
  resources :passwords, param: :token
  resources :organizations, only: %i[ new create ]
  resource :tenant_context, only: %i[ show create ]
  resources :memberships, only: %i[ index create update destroy ]
  resources :data_sources do
    member do
      post :test_connection
      post :discover_schema
    end
    resources :data_tables, only: %i[ index update ] do
      resource :sync_configuration, only: %i[ edit update ], controller: "sync_configurations"
    end
  end
  resources :datasets do
    # S-05 — preview (sample rows) and validate (schema/field results) per §15.
    member do
      post :preview
      post :validate
    end
    # S-02 — semantic field management (dimensions/metrics of a dataset).
    resources :dimensions, only: %i[index create update destroy]
    resources :metrics, only: %i[index create update destroy]
    # S-05 — relationship management for the modeling UI (S-03 model).
    resources :dataset_relationships, only: %i[create destroy]
    # Q-06 — the engine's HTTP boundary: run a validated definition against
    # this dataset (R-02 preview, R-06 widgets consume it).
    resources :queries, only: %i[ create ], controller: "datasets/queries"
  end
  # R-01 — the persisted, executable analysis unit: CRUD per §15 plus the
  # run endpoint executing the stored definition through the Q-06 engine
  # path, plus the R-08 CSV export (§15): the export flow lives in its own
  # controller (Reports::ExportsController).
  resources :reports do
    member do
      post :run
      post :export, to: "reports/exports#create"
    end
  end
  # R-05 — the dashboard data model's CRUD surface per §15 plus the
  # duplicate endpoint; the builder/read-mode UI lands with R-06.
  resources :dashboards do
    member do
      post :duplicate
    end
  end
  # I-06 — CSV upload for csv-adapter sources (file ingestion is never
  # processed in-request; the controller only validates, stores and enqueues).
  post "data_sources/:data_source_id/upload" => "data_source_uploads#create",
       as: :data_source_upload
  # I-10 — sync operations: trigger a sync for a source (optionally scoped to
  # explicit table ids) and list its sync jobs with status/counters/duration.
  post "data_sources/:data_source_id/sync" => "sync_jobs#create", as: :data_source_sync
  get "data_sources/:data_source_id/sync_jobs" => "sync_jobs#index", as: :data_source_sync_jobs
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Health status on /up: 200 only when PostgreSQL and Redis both respond.
  get "up" => "health#show", as: :rails_health_check

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  # Placeholder landing page; protected until T-* epics replace it with real
  # surfaces (F-03 acceptance criterion 4).
  root "home#show"
end
