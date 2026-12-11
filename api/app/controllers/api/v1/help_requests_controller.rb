module Api
  module V1
    class HelpRequestsController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :set_help_request, only: [ :show, :update ]
      before_action -> { require_feature!("help_requests", @help_request.cohort) }, only: [ :show, :update ]

      def index
        scope = if current_school_staff?
          school_help_requests.where(cohort_id: school_staff_scope.visible_cohorts.select(:id))
        else
          school_help_requests.where(student_id: current_user.id)
        end
        scope = scope.where(cohort_id: params[:cohort_id]) if params[:cohort_id].present?
        scope = scope.where(student_id: params[:student_id]) if current_school_staff? && params[:student_id].present?
        scope = scope.where(status: params[:status]) if HelpRequest.statuses.key?(params[:status])
        scope = scope.where(context_type: params[:context_type]) if HelpRequest.context_types.key?(params[:context_type])
        unless current_school_staff?
          disabled_ids = school_cohorts.where(id: scope.select(:cohort_id)).select { |cohort| !FeatureSwitches.for(cohort: cohort, school: scoped_school_features)["help_requests"] }.map(&:id)
          scope = scope.where.not(cohort_id: disabled_ids)
        end
        requests = scope.includes(:cohort, :student, :owner, replies: :author).recent_first.limit(100).to_a
        blocks = LearningDestination.help_request_blocks(requests)

        no_store_scoped_staff_response!
        render json: {
          help_requests: requests.map { |request| HelpRequestSerializer.as_json(request, include_student: current_school_staff?, blocks: blocks) }
        }
      end

      def create
        unless current_school_student?
          render_forbidden("Only students can ask for contextual help")
          return
        end

        request = HelpRequest.transaction do
          # A cohort copy (CurriculumCopyForCohort) holds the cohort FOR NO KEY UPDATE
          # while it moves lessons to new ids. Resolving the context under a
          # share lock means a request waiting on it sees the copy's ids.
          school_cohorts.where(id: help_request_params[:cohort_id].to_i).lock("FOR SHARE").pick(:id)
          context = HelpRequestContext.resolve!(
            student: current_user,
            cohort_id: help_request_params[:cohort_id],
            context_type: help_request_params[:context_type],
            context_id: help_request_params[:context_id],
            context_source: help_request_params[:context_source],
            context: current_school_context
          )
          require_feature!("help_requests", context.cohort)
          raise ActiveRecord::Rollback if performed?

          current_user.help_requests.create!(
            cohort: context.cohort,
            context_type: context.context_type,
            context_source: context.context_source,
            context_id: context.context_id,
            context_label: context.label,
            context_path: context.path,
            category: help_request_params[:category],
            urgency: help_request_params[:urgency].presence || "normal",
            message: help_request_params[:message].to_s.strip
          )
        end
        return if performed?

        NotificationDeliveryService.help_request_created(request)

        render json: { help_request: HelpRequestSerializer.as_json(request), created: true }, status: :created
      rescue HelpRequestContext::InvalidContext => error
        render json: { error: error.message }, status: :forbidden
      rescue ActiveRecord::RecordNotUnique
        render_existing_active_request
      rescue ActiveRecord::RecordInvalid => error
        if duplicate_context?(error.record)
          render_existing_active_request
        else
          render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
        end
      end

      def show
        no_store_scoped_staff_response!
        render json: {
          help_request: HelpRequestSerializer.as_json(@help_request, include_student: current_school_staff?, include_follow_up: current_school_staff?,
            viewer: current_user, context: current_school_context)
        }
      end

      def update
        if current_school_staff?
          update_as_staff
        else
          update_as_student
        end
      end

      private

      def set_help_request
        # Replies and their authors in one query each, as the lists load them.
        scope = if current_school_context
          SourceRecordAccess.help_requests(context: current_school_context, user: current_user)
        elsif current_school_staff?
          school_help_requests.where(cohort_id: school_staff_scope.visible_cohorts.select(:id))
        else
          school_help_requests.where(student_id: current_user.id)
        end
        @help_request = scope.includes(:cohort, :student, :owner, replies: :author).find(params[:id])
      end

      def update_as_staff
        if @help_request.status_resolved? || @help_request.status_canceled?
          render json: { error: "Resolved or canceled help requests cannot be changed" }, status: :unprocessable_entity
          return
        end

        case update_params[:status]
        when "acknowledged"
          changed = @help_request.acknowledge!(current_user)
          NotificationDeliveryService.help_request_changed(@help_request) if changed
        when "resolved"
          if update_params[:staff_response].to_s.strip.blank?
            render json: { error: "Add a response before resolving this help request" }, status: :unprocessable_entity
            return
          end

          # Reply & resolve, as sent by installed clients (U-4.7): saved as a reply too.
          changed = @help_request.resolve!(current_user, response: update_params[:staff_response]).present?
          NotificationDeliveryService.help_request_changed(@help_request) if changed
        else
          render json: { error: "Staff can acknowledge or resolve a help request" }, status: :unprocessable_entity
          return
        end

        render json: {
          help_request: HelpRequestSerializer.as_json(reloaded(@help_request), include_student: true, include_follow_up: true, viewer: current_user, context: current_school_context),
          status_changed: changed
        }
      end

      def update_as_student
        enrollment = school_enrollments.where(user_id: current_user.id).active.find_by(cohort_id: @help_request.cohort_id)
        unless enrollment&.guided_help_available?
          render_forbidden("Instructor support is not available for this course")
          return
        end

        unless update_params[:status] == "canceled"
          render json: { error: "Students can only cancel an open help request" }, status: :unprocessable_entity
          return
        end
        unless @help_request.status_open? || @help_request.status_acknowledged?
          render json: { error: "Only active help requests can be canceled" }, status: :unprocessable_entity
          return
        end

        changed = @help_request.cancel!
        NotificationDeliveryService.help_request_canceled(@help_request) if changed
        render json: { help_request: HelpRequestSerializer.as_json(reloaded(@help_request)), status_changed: changed }
      end

      def reloaded(help_request)
        school_help_requests.includes(:cohort, :student, :owner, replies: :author).find(help_request.id)
      end

      def help_request_params
        params.require(:help_request).permit(:cohort_id, :context_type, :context_source, :context_id, :category, :urgency, :message)
      end

      def update_params
        params.require(:help_request).permit(:status, :staff_response)
      end

      def duplicate_context?(record)
        record.is_a?(HelpRequest) && record.errors.details.values.flatten.any? { |detail| detail[:error] == :taken }
      end

      # The asked-about lesson or exercise after a cohort copy's redirect.
      def existing_context_id
        type = { "lesson" => "Lesson", "exercise" => "ContentBlock" }[help_request_params[:context_type].to_s]
        return help_request_params[:context_id] unless type

        scoped_moved_content_id(type, help_request_params[:context_id], cohort_id: help_request_params[:cohort_id])
      end

      def render_existing_active_request
        request = school_help_requests.where(student_id: current_user.id).active_queue.find_by(
          cohort_id: help_request_params[:cohort_id],
          context_type: help_request_params[:context_type],
          context_source: help_request_params[:context_source].presence || "primary",
          context_id: existing_context_id
        )
        unless request
          render json: { error: "A help request is already active for this context" }, status: :conflict
          return
        end

        render json: { help_request: HelpRequestSerializer.as_json(request), created: false }, status: :ok
      end
    end
  end
end
