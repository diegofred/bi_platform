FactoryBot.define do
  factory :dashboard do
    organization
    sequence(:name) { |n| "Dashboard #{n}" }
    description { "Composed view" }
    visibility { "members" }
  end

  factory :dashboard_widget do
    dashboard
    # The widget's report always belongs to the dashboard's organization
    # (the model validation and the composite foreign key both enforce
    # this).
    report { association :report, organization: dashboard.organization }
    position { 0 }
    width { 6 }
    height { 4 }
  end

  # R-05 — a dashboard with placed widgets: real report records of the
  # dashboard's own organization plus the §13.2 layout referencing their
  # record ids (two side-by-side 6x4 widgets on a 12-column grid by
  # default).
  trait :with_widgets do
    transient { widget_count { 2 } }

    after(:create) do |dashboard, evaluator|
      reports = create_list(:report, evaluator.widget_count, organization: dashboard.organization)
      widgets = reports.each_with_index.map do |report, index|
        create(:dashboard_widget, dashboard: dashboard, report: report, position: index)
      end
      dashboard.update!(layout: {
        "columns" => Dashboard::DEFAULT_COLUMNS,
        "widgets" => widgets.each_with_index.map do |widget, index|
          { "id" => widget.id, "x" => (index % 2) * 6, "y" => (index / 2) * 4,
            "width" => 6, "height" => 4 }
        end
      })
    end
  end
end
