module Api
  module V1
    class KnowledgeCheckAttemptsController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      def create
        unless current_school_student?
          render_forbidden("Only students can record retrieval-check evidence")
          return
        end

        knowledge_check = school_knowledge_checks.find(scoped_moved_content_id("KnowledgeCheck", params[:knowledge_check_id]))
        scoped_authorize_content_block_write!(knowledge_check.content_block)
        return if performed?
        require_feature!("knowledge_checks", @learning_write_enrollment&.cohort)
        return if performed?

        selected_option = Integer(params.require(:selected_option))
        attempt = nil
        progress = nil
        with_learning_write_guard(@learning_write_enrollment, prelock_completion_actors: []) do |prelocked|
          return unless scoped_recheck_content_block_write!(knowledge_check.content_block, @learning_write_enrollment)

          KnowledgeCheckAttempt.transaction do
            attempt = knowledge_check.attempts.create!(
              user: current_user,
              enrollment: @learning_write_enrollment,
              selected_option: selected_option,
              correct: knowledge_check.correct_option?(selected_option)
            )
            if attempt.correct?
              progress = current_user.progresses.find_or_initialize_by(
                enrollment: @learning_write_enrollment, content_block: knowledge_check.content_block
              )
              progress.update!(status: :completed)
              CourseCompletion.evaluate!(@learning_write_enrollment, locked: true, prelocked:)
            end
          end
        end

        render json: {
          knowledge_check: knowledge_check_json(knowledge_check, attempt),
          progress: progress ? { status: progress.status, completed_at: progress.completed_at } : nil
        }, status: :created
      rescue ArgumentError, ActionController::ParameterMissing => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      private

      def knowledge_check_json(check, attempt)
        attempts = check.attempts.where(enrollment: @learning_write_enrollment)
        attempts = current_school_context.scope(attempts) if current_school_context
        {
          id: check.id,
          prompt: check.prompt,
          options: check.options,
          objective_code: check.learning_objective&.code,
          attempt_count: attempts.count,
          latest_attempt: {
            id: attempt.id,
            selected_option: attempt.selected_option,
            correct: attempt.correct,
            correct_option: check.correct_option,
            explanation: check.explanation,
            created_at: attempt.created_at
          }
        }
      end
    end
  end
end
