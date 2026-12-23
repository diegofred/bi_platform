# D-06 — Browsing UI for a data source's discovered tables (plan §7.2) and
# the selection handoff to ingestion (I-01 consumes `selected_for_ingestion`).
# Nested under the data source so every lookup is tenant-scoped through
# Current.organization (plan §6.3); authorization is per DataTable (Analyst+).
class DataTablesController < ApplicationController
  before_action :set_data_source
  before_action :set_data_table, only: :update

  after_action :verify_authorized
  after_action :verify_policy_scoped, only: :index

  def index
    authorize DataTable
    @data_tables = policy_scope(@data_source.data_tables.order(:table_name))
  end

  def update
    authorize @data_table

    if @data_table.update(data_table_params)
      redirect_to data_source_data_tables_path(@data_source),
                  notice: "Table \"#{@data_table.table_name}\" updated."
    else
      @data_tables = policy_scope(@data_source.data_tables.order(:table_name))
      render :index, status: :unprocessable_entity
    end
  end

  private

    # Tenant-scoped lookup: a source of another organization is 404.
    def set_data_source
      @data_source = Current.organization.data_sources.find(params[:data_source_id])
    end

    # The table must belong to the scoped source, so a foreign id is 404.
    def set_data_table
      @data_table = @data_source.data_tables.find(params[:id])
    end

    def data_table_params
      params.require(:data_table).permit(:selected_for_ingestion, :display_name)
    end
end
