class MembershipsController < ApplicationController
  before_action :set_membership, only: %i[ update destroy ]

  after_action :verify_authorized, except: :index
  after_action :verify_policy_scoped, only: :index

  def index
    authorize Membership
    @memberships = policy_scope(Current.organization.memberships.includes(:user).order(:created_at))
  end

  def create
    authorize Membership
    authorize Membership, :grant_owner? if membership_params[:role] == "owner"

    email_address = membership_params[:email_address]
    user = User.find_by(email_address:)
    invited = user.nil?
    user ||= User.create!(email_address:, password: SecureRandom.base58(16))

    membership = Current.organization.memberships.new(
      user:,
      role: membership_params[:role],
      status: invited ? "invited" : "active"
    )

    if membership.save
      record_audit("membership.created", membership, role: membership.role, member_user_id: user.id,
                                                    invited: invited)
      respond_membership_change(membership, :append,
                                notice: "Member \"#{user.email_address}\" added.")
    else
      redirect_to memberships_path, alert: membership.errors.full_messages.to_sentence
    end
  rescue ActiveRecord::RecordInvalid => e
    redirect_to memberships_path, alert: e.record.errors.full_messages.to_sentence
  end

  def update
    authorize @membership
    authorize @membership, :change_to_owner? if membership_params[:role] == "owner"

    if @membership.update(role: membership_params[:role])
      record_audit("membership.role_changed", @membership, role: @membership.role,
                                                           previous_role: @membership.role_before_last_save,
                                                           member_user_id: @membership.user_id)
      respond_membership_change(@membership, :replace,
                                notice: "Role updated to \"#{@membership.role}\".")
    else
      redirect_to memberships_path, alert: @membership.errors.full_messages.to_sentence
    end
  end

  def destroy
    authorize @membership
    # The last-owner guard (model) can refuse the destruction; present its
    # stable message instead of raising.
    @membership.destroy
    return redirect_to memberships_path, alert: @membership.errors.full_messages.to_sentence unless @membership.destroyed?

    record_audit("membership.deleted", @membership, role: @membership.role, member_user_id: @membership.user_id)
    respond_membership_change(@membership, :remove, notice: "Member removed.")
  end

  private

    # application-ui-experience: a form marked data-turbo-stream receives a
    # stream response that updates the member list in place (append the new
    # row, replace the changed row, remove the deleted row) and confirms
    # with a toast; plain HTML submissions keep the redirect + flash path.
    def respond_membership_change(membership, action, notice:)
      respond_to do |format|
        format.html { redirect_to memberships_path, notice: }
        format.turbo_stream do
          row_stream =
            case action
            when :append
              turbo_stream.append("members-table-body", membership_row_html(membership))
            when :replace
              turbo_stream.replace("membership_#{membership.id}", membership_row_html(membership))
            else
              turbo_stream.remove("membership_#{membership.id}")
            end
          render turbo_stream: [
            row_stream,
            turbo_stream.append("toasts", partial: "shared/ui/toast",
                                          locals: { kind: "notice", message: notice })
          ]
        end
      end
    end

    def membership_row_html(membership)
      render_to_string(partial: "memberships/row", locals: { membership: membership })
    end

    def set_membership
      # Tenant-scoped lookup: a membership of another organization is 404.
      @membership = Current.organization.memberships.find(params[:id])
    end

    def membership_params
      params.require(:membership).permit(:email_address, :role)
    end
end
