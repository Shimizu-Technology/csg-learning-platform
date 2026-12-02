module Api
  module V1
    class MaintenanceController < ActionController::API
      # GET /api/v1/maintenance — public, read-only maintenance status for web and mobile banners.
      def show
        response.set_header("Cache-Control", "no-store")
        render json: MaintenanceMode.current.status_payload
      end
    end
  end
end
