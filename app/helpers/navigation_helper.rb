# Application shell navigation (application-ui-experience): the sidebar's
# grouped entries and the active-section mapping. Links are policy-gated the
# same way page content is — hiding a link never authorizes anything (T-03).
module NavigationHelper
  Entry = Struct.new(:label, :path, :policy_class, :controllers, keyword_init: true)

  def nav_groups
    [
      { label: nil, entries: [ home_entry ] },
      { label: "Data", entries: [ data_sources_entry ] },
      { label: "Modeling", entries: [ datasets_entry ] },
      { label: "Insights", entries: [ reports_entry, dashboards_entry ] },
      { label: nil, entries: [ members_entry ] }
    ]
  end

  def nav_entry_visible?(entry)
    entry.policy_class.nil? || policy(entry.policy_class).index?
  end

  def nav_entry_active?(entry)
    current_page?(entry.path) || entry.controllers.include?(controller_name)
  end

  private

    def home_entry
      Entry.new(label: "Home", path: root_path, policy_class: nil, controllers: %w[home])
    end

    def data_sources_entry
      Entry.new(label: "Data sources", path: data_sources_path, policy_class: DataSource,
                controllers: %w[data_sources data_tables sync_jobs sync_configurations
                                 data_source_uploads])
    end

    def datasets_entry
      Entry.new(label: "Datasets", path: datasets_path, policy_class: Dataset,
                controllers: %w[datasets dimensions metrics dataset_relationships])
    end

    def reports_entry
      Entry.new(label: "Reports", path: reports_path, policy_class: Report,
                controllers: %w[reports])
    end

    def dashboards_entry
      Entry.new(label: "Dashboards", path: dashboards_path, policy_class: Dashboard,
                controllers: %w[dashboards])
    end

    def members_entry
      Entry.new(label: "Members", path: memberships_path, policy_class: Membership,
                controllers: %w[memberships])
    end
end
