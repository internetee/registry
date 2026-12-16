module Admin
  class BouncedMailAddressLogsController < BaseController
    load_and_authorize_resource class: 'BouncedMailAddress::Log'

    def index
      @q = BouncedMailAddress::Log.order(created_at: :desc, id: :desc).ransack(params[:q])
      @logs = @q.result.page(params[:page]).per(params[:results_per_page])
    end
  end
end
