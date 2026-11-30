module Api
  module V1
    # My work (L-1.2): a learner's own submitted work in one cohort they can
    # read, from MyWork. Learners only; staff read work through Grading and
    # the student page.
    class MyWorksController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      # GET /api/v1/my_work
      def show
        cohort = school_cohorts.find_by(id: params[:cohort_id]) if params[:cohort_id].present?
        if params[:cohort_id].present? && !current_user.can_access_cohort?(cohort, context: current_school_context)
          render_forbidden("Cannot access this cohort")
          return
        end
        return render_forbidden("My work is for learners") if current_school_staff?

        scope = school_enrollments.where(user_id: current_user.id).with_read_access.includes(*CourseOutlinesController::INCLUDES)
        enrollment = cohort ? scope.find_by(cohort_id: cohort.id) : scope.order(:status).first
        return render(json: { error: "No enrollment to show" }, status: :not_found) unless enrollment

        render json: { my_work: MyWork.new(enrollment, context: current_school_context).call }
      end
    end
  end
end
