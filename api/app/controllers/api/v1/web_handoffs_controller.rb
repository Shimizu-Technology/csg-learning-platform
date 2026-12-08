module Api
  module V1
    class WebHandoffsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      def create
        destination = params[:destination].to_s
        destination_path = destination.split(/[?#]/, 2).first
        # The owner's alert route reads a conversation at any school, so the
        # school checks below don't apply to it; nobody else may open it.
        if WebHandoffDestination.owner_only?(destination)
          return render_forbidden("Platform owner access is required for this destination") unless PlatformOwner.granted_to?(current_user)

          return render_handoff(destination)
        end
        unless WebHandoffDestination.supported?(destination)
          render json: { error: "Unsupported web destination" }, status: :unprocessable_entity
          return
        end
        if WebHandoffDestination::POLICY.fetch("admin_only_paths").include?(destination_path) && !current_school_admin?
          render_forbidden("Admin access is required for this destination")
          return
        end
        if destination_path.start_with?("/admin") && !current_school_staff?
          render_forbidden("Staff access is required for this destination")
          return
        end

        if current_school_context && !SchoolContext.unambiguous_csg?(current_user)
          render_forbidden("Web handoff is unavailable for this school selection", code: "school_handoff_unavailable")
          return
        end

        render_handoff(destination)
      end

      private

      def render_handoff(destination)
        redirect_url = "#{FrontendUrlResolver.resolve.delete_suffix('/')}#{destination}"
        result = ClerkWebHandoffService.new.create(user: current_user, redirect_url: redirect_url)
        if result[:success]
          render json: { url: result[:url] }
        else
          render json: { error: result[:error] }, status: :service_unavailable
        end
      end
    end
  end
end
