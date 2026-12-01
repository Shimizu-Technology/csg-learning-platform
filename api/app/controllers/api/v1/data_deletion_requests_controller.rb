module Api
  module V1
    # Deleting an account removes the person from every school, so asking is
    # account-level: any signed-in person files their own request without
    # choosing a school. Processing is platform work. Once schools are active
    # only the platform owner (PLATFORM_OWNER_USER_ID) sees and handles the
    # queue, never a school admin. Flag-off keeps CSG's admin path.
    class DataDeletionRequestsController < ApplicationController
      self.school_access = :account

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_deletion_operator!, only: [ :index, :show, :update ]

      def index
        requests = DataDeletionRequest.includes(:user, :resolved_by).recent_first.limit(200)
        render json: { data_deletion_requests: requests.map { |request| request_json(request) } }
      end

      # GET /api/v1/data_deletion_requests/:id — one request, for a Safety link
      # (an admin alert) to a request that isn't in the list being shown.
      def show
        render json: { data_deletion_request: request_json(DataDeletionRequest.includes(:user, :resolved_by).find(params[:id])) }
      end

      def create
        request = current_user.data_deletion_requests.where(status: %i[pending processing]).first
        unless request
          request = current_user.data_deletion_requests.create!
          AdminAlertJob.perform_later("DataDeletionRequest", request.id)
        end
        render json: { data_deletion_request: request_json(request) }, status: :created
      rescue ActiveRecord::RecordNotUnique
        # Keep repeated taps/retries idempotent even when two requests race.
        request = current_user.data_deletion_requests.where(status: %i[pending processing]).first!
        render json: { data_deletion_request: request_json(request) }, status: :created
      end

      def update
        request = DataDeletionRequest.find(params[:id])
        status = update_params[:status].to_s
        unless %w[processing completed declined].include?(status)
          render json: { errors: [ "Status must be processing, completed, or declined" ] }, status: :unprocessable_entity
          return
        end

        attributes = {
          status: status,
          resolved_by: current_user,
          resolved_at: %w[completed declined].include?(status) ? Time.current : nil
        }
        attributes[:retention_note] = update_params[:retention_note] if update_params.key?(:retention_note)
        request.update!(attributes)
        render json: { data_deletion_request: request_json(request) }
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      private

      def require_deletion_operator!
        SchoolContext.enabled? ? require_platform_owner! : require_admin!
      end

      def update_params
        params.require(:data_deletion_request).permit(:status, :retention_note)
      end

      def request_json(request)
        {
          id: request.id,
          status: request.status,
          retention_note: request.retention_note,
          created_at: request.created_at,
          resolved_at: request.resolved_at,
          user: { id: request.user.id, full_name: request.user.full_name, email: request.user.email },
          resolved_by: request.resolved_by && { id: request.resolved_by.id, full_name: request.resolved_by.full_name }
        }
      end
    end
  end
end
