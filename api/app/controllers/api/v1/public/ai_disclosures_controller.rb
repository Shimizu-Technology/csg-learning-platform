module Api
  module V1
    module Public
      class AiDisclosuresController < ApplicationController
        # GET /api/v1/public/ai_disclosures
        # Public read-only endpoint with optional authentication. Never returns
        # 401 for signed-out visitors; never accepts arbitrary school_id params.
        def index
          response.headers["Cache-Control"] = "private, no-store"
          response.headers["Vary"] = "Authorization, Origin, X-School-Slug"

          authenticated, school = Ai::PublicDisclosures.resolve_authenticated_school(
            authorization_header: request.headers["Authorization"],
            school_selector: school_selector
          )

          unless authenticated
            school = Ai::PublicDisclosures.resolve_signed_out_school(
              origin: request.headers["Origin"],
              forwarded_host: request.headers["X-Forwarded-Host"],
              request_host: request.host,
              host_param: params[:host].is_a?(String) ? params[:host] : nil
            )
          end

          render json: {
            disclosures: Ai::PublicDisclosures.for_school(school: school)
          }
        end
      end
    end
  end
end
