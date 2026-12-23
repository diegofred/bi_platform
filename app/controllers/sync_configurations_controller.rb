# I-01 — Per-table sync strategy configuration (plan §7.2: sync_strategy,
# sync_configuration, primary_key_metadata). Nested under the data source so
# every lookup is tenant-scoped through Current.organization (plan §6.3);
# authorization reuses the DataTable policy — configuring sync is data
# modeling work, so Analyst+ may act and Viewers are denied (plan §6.2).
class SyncConfigurationsController < ApplicationController
  before_action :set_data_source
  before_action :set_data_table

  after_action :verify_authorized

  def edit
    authorize @data_table
  end

  def update
    authorize @data_table

    if @data_table.update(data_table_params)
      redirect_to data_source_data_tables_path(@data_source),
                  notice: "Sync configuration for \"#{@data_table.table_name}\" saved."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  private

    # Tenant-scoped lookup: a source of another organization is 404.
    def set_data_source
      @data_source = Current.organization.data_sources.find(params[:data_source_id])
    end

    # The table must belong to the scoped source, so a foreign id is 404.
    # The nested singular route carries the table id as :data_table_id.
    def set_data_table
      @data_table = @data_source.data_tables.find(params[:data_table_id])
    end

    # The primary key arrives as a checkbox array; the hidden empty marker
    # makes "uncheck everything" submittable, and the marker itself is
    # dropped here so only real column names reach the model validation.
    def data_table_params
      permitted = params.require(:data_table).permit(
        :sync_strategy,
        primary_key_metadata: [],
        sync_configuration: [ :cursor_column ]
      )
      permitted[:primary_key_metadata] = permitted[:primary_key_metadata].to_a.reject(&:blank?) if
        permitted.key?(:primary_key_metadata)
      permitted
    end
end
