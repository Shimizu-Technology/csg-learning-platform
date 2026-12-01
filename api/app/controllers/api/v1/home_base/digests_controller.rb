module Api
  module V1
    module HomeBase
      # Deliberately isolated from Clerk's user/session authentication.
      class DigestsController < ActionController::API
        def show
          response.headers["Cache-Control"] = "no-store"
          response.headers["Vary"] = "Authorization"
          bearer = request.headers["Authorization"].to_s.match(/\ABearer ([^\s]+)\z/)
          token = HomeBaseToken.authenticate(bearer&.captures&.first)
          unless token
            render json: { error: "Unauthorized" }, status: :unauthorized
            return
          end

          if SchoolContext.enabled?
            render json: { error: "School access is unavailable for this action", code: "school_action_unavailable" }, status: :forbidden
            return
          end

          digest = HomeBaseDigest.new(token.user).call
          if MaintenanceMode.enabled?
            response.set_header("X-Maintenance-Mode", "true")
          else
            token.update_column(:last_used_at, Time.current)
          end
          render json: digest
        end
      end
    end
  end
end
