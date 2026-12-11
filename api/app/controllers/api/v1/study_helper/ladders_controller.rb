module Api
  module V1
    module StudyHelper
      # Staff see where a learner is on the hint ladder for each exercise in a
      # cohort, and reset it: the learner's threads on the exercise go back to
      # the first step and their example budget is restored. School admins,
      # or staff who teach the cohort. The learner must be on the cohort's
      # roster. Only counts and steps are shown here, never conversation text.
      # Each reset is audited (ladder_reset).
      class LaddersController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_ladder_staff!

        # GET /api/v1/study_helper/ladders?cohort_id=&user_id=
        def index
          cohort, learner = authorize_learner!
          return if performed?

          threads = StudyHelperThread.live.learner_visible.where(school_id: cohort.school_id, cohort_id: cohort.id, user_id: learner.id)
          counters = StudyHelperExerciseCounter.unexpired.where(school_id: cohort.school_id, cohort_id: cohort.id, user_id: learner.id).index_by(&:content_block_id)
          blocks = ContentBlock.where(id: threads.select(:content_block_id), curriculum_id: cohort.curriculum_id).includes(:lesson).index_by(&:id)
          by_block = threads.order(last_message_at: :desc, id: :desc).to_a.group_by(&:content_block_id)
          ladders = by_block.filter_map do |block_id, block_threads|
            block = blocks[block_id]
            block && ladder_json(block, block_threads, counters[block_id])
          end

          render json: { ladders: ladders }
        end

        # POST /api/v1/study_helper/ladder_resets
        # { cohort_id, user_id, content_block_id }
        def reset
          cohort, learner = authorize_learner!
          return if performed?

          block_id = parse_positive_integer(params[:content_block_id])
          block = block_id && ContentBlock.find_by(id: block_id, school_id: cohort.school_id, curriculum_id: cohort.curriculum_id)
          raise ActiveRecord::RecordNotFound unless block

          ::StudyHelper::TurnRecorder.reset_ladder!(context: current_school_context, cohort: cohort, user: learner, block: block, actor: current_user)
          threads = StudyHelperThread.live.learner_visible.where(school_id: cohort.school_id, cohort_id: cohort.id, user_id: learner.id, content_block_id: block.id)
            .order(last_message_at: :desc, id: :desc).to_a
          counter = StudyHelperExerciseCounter.unexpired.find_by(school_id: cohort.school_id, cohort_id: cohort.id, user_id: learner.id, content_block_id: block.id)

          render json: { ladder: ladder_json(block, threads, counter) }
        end

        private

        def require_ladder_staff!
          context = current_school_context
          render_forbidden("Staff access required") unless context.staff? && context.for_user?(current_user)
        end

        # The cohort must be this school's and one the viewer teaches (any,
        # for admins); the learner must be on its roster.
        def authorize_learner!
          cohort_id = parse_positive_integer(params[:cohort_id])
          user_id = parse_positive_integer(params[:user_id])
          cohort = cohort_id && current_school_context.cohorts.find_by(id: cohort_id)
          raise ActiveRecord::RecordNotFound unless cohort && user_id
          return render_forbidden("You are not assigned to teach this cohort") unless current_user.can_teach_cohort?(cohort, context: current_school_context)

          enrolled = Enrollment.roster_for_school(context: current_school_context).exists?(cohort_id: cohort.id, user_id: user_id)
          raise ActiveRecord::RecordNotFound unless enrolled

          [ cohort, User.find(user_id) ]
        end

        # threads: the learner's learner-visible threads on the block, newest
        # first. The step is the latest thread's, where the next message on
        # it continues.
        def ladder_json(block, threads, counter)
          {
            content_block_id: block.id,
            exercise_title: block.title,
            lesson_id: block.lesson_id,
            lesson_title: block.lesson.title,
            thread_count: threads.size,
            ladder_step: threads.first&.ladder_step || ::StudyHelper::Ladder::ASK,
            highest_step: threads.map(&:highest_step).max || ::StudyHelper::Ladder::ASK,
            examples_used: counter&.examples_used || 0,
            example_budget: StudyHelperExerciseCounter::EXAMPLE_BUDGET,
            last_message_at: threads.first&.last_message_at&.iso8601,
            ladder_reset_at: counter&.ladder_reset_at&.iso8601
          }
        end
      end
    end
  end
end
