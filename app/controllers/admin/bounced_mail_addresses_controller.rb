module Admin
  class BouncedMailAddressesController < BaseController
    before_action :set_bounced_mail_address, only: %i[show destroy]
    load_and_authorize_resource

    # GET /bounced_mail_addresses
    def index
      @q = BouncedMailAddress.all.order(created_at: :desc).ransack(params[:q])
      @bounced_mail_addresses = @q.result.page(params[:page]).per(params[:results_per_page])
      @count = @q.result.count
    end

    # GET /bounced_mail_addresses/1
    def show; end

    # DELETE /bounced_mail_addresses/1
    def destroy
      email = @bounced_mail_address.email
      count, ses_status = BouncedMailAddress::Audit.set(actor: current_admin_user.id_role_username) do
        BouncedMailAddress.remove(email)
      end
      notice = "Removed #{count} bounce record(s) for #{email}."
      case ses_status
      when :removed
        notice += ' AWS SES suppression removed or already absent.'
      when :not_configured
        notice += ' AWS SES is not configured; suppression was not checked.'
      when :failed
        flash[:alert] = "AWS SES suppression removal failed for #{email}; retry using rake email_bounce:remove[#{email}]."
      end
      redirect_to admin_bounced_mail_addresses_url, notice: notice
    end

    private

    # Use callbacks to share common setup or constraints between actions.
    def set_bounced_mail_address
      @bounced_mail_address = BouncedMailAddress.find(params[:id])
    end
  end
end
