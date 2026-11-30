module Api
  module V1
    class LessonAssignmentsController < ApplicationController
      include CohortSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!
      before_action :set_enrollment, only: [ :index, :create ]
      before_action :set_lesson_assignment, only: [ :show, :update, :destroy ]
      before_action :authorize_enrollment_cohort!

      def index
        assignments = @enrollment.teaching_assignment_scope(LessonAssignment, context: current_school_context).includes(:lesson)
        render json: {
          lesson_assignments: assignments.map { |assignment| lesson_assignment_json(assignment) }
        }
      end

      def show
        render json: { lesson_assignment: lesson_assignment_json(@lesson_assignment) }
      end

      def create
        with_school_teaching_write(@enrollment) do
          assignment = @enrollment.lesson_assignments.new(resolved_lesson_assignment_params(@enrollment))

          if assignment.save
            render json: { lesson_assignment: lesson_assignment_json(assignment) }, status: :created
          else
            render json: { errors: assignment.errors.full_messages }, status: :unprocessable_entity
          end
        end
      end

      def update
        with_school_teaching_write(@lesson_assignment.enrollment) do
          if @lesson_assignment.update(resolved_lesson_assignment_params(@lesson_assignment.enrollment))
            render json: { lesson_assignment: lesson_assignment_json(@lesson_assignment) }
          else
            render json: { errors: @lesson_assignment.errors.full_messages }, status: :unprocessable_entity
          end
        end
      end

      def destroy
        with_school_teaching_write(@lesson_assignment.enrollment) do
          @lesson_assignment.destroy
          head :no_content
        end
      end

      private

      def set_enrollment
        @enrollment = enrollment_scope.find(params[:enrollment_id])
      end

      def set_lesson_assignment
        assignments = current_school_context ? current_school_context.scope(LessonAssignment).where(enrollment_id: enrollment_scope.select(:id)) : LessonAssignment.all
        @lesson_assignment = assignments.find(params[:id])
      end

      def authorize_enrollment_cohort!
        require_cohort_access!((@enrollment || @lesson_assignment.enrollment).cohort, teacher: true)
      end

      def lesson_assignment_params
        params.permit(:lesson_id, :unlocked, :unlock_date_override)
      end

      # A page loaded before "Make a copy for this cohort" sends the shared
      # lesson's id; the override belongs on the cohort's copy.
      def resolved_lesson_assignment_params(enrollment)
        permitted = lesson_assignment_params
        return permitted unless permitted.key?(:lesson_id)

        id = if current_school_context
          scoped_assignment_target(enrollment, Lesson, permitted[:lesson_id], :teaching_lessons)
        else
          MovedContent.id_for(current_user, "Lesson", permitted[:lesson_id], cohort_id: enrollment.cohort_id)
        end
        permitted.merge(lesson_id: id)
      end

      def lesson_assignment_json(assignment)
        {
          id: assignment.id,
          enrollment_id: assignment.enrollment_id,
          lesson_id: assignment.lesson_id,
          lesson_title: assignment.lesson.title,
          unlocked: assignment.unlocked,
          unlock_date_override: assignment.unlock_date_override,
          created_at: assignment.created_at,
          updated_at: assignment.updated_at
        }
      end
    end
  end
end
