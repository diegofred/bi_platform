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
      redirect_to memberships_path, notice: "Member \"#{user.email_address}\" added."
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
      redirect_to memberships_path, notice: "Role updated to \"#{@membership.role}\"."
    else
      redirect_to memberships_path, alert: @membership.errors.full_messages.to_sentence
    end
  end

  def destroy
    authorize @membership
    @membership.destroy!
    record_audit("membership.deleted", @membership, role: @membership.role, member_user_id: @membership.user_id)
    redirect_to memberships_path, notice: "Member removed."
  end

  private

    def set_membership
      # Tenant-scoped lookup: a membership of another organization is 404.
      @membership = Current.organization.memberships.find(params[:id])
    end

    def membership_params
      params.require(:membership).permit(:email_address, :role)
    end
end
