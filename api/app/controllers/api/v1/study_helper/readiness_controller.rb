module Api
  module V1
    module StudyHelper
      # Staff set or clear a learner's study helper readiness at this school.
      # School admins, or staff who teach a cohort the learner is enrolled in
      # here. Each real change is audited (readiness_set, readiness_cleared).
      class ReadinessController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_readiness_staff!

        # PUT /api/v1/study_helper/readiness/:user_id
        # { status: "adult" | "minor_family_notified", family_notified_on: "YYYY-MM-DD", cohort_id: optional }
        def update
          target_user_id = parse_positive_integer(params[:user_id])
          raise ActiveRecord::RecordNotFound unless target_user_id

          audited_cohort = authorize_target_learner!(target_user_id)
          return if performed?

          status = params[:status]
          unless StudyHelperReadiness::STATUSES.include?(status)
            return render json: { error: "status must be adult or minor_family_notified" }, status: :unprocessable_entity
          end
          family_notified_on = nil
          if status == "minor_family_notified"
            family_notified_on = parse_notified_on(params[:family_notified_on])
            return if performed?
          elsif params[:family_notified_on].present?
            return render json: { error: "family_notified_on is only for 13-17 learners" }, status: :unprocessable_entity
          end

          readiness = StudyHelperReadiness.set!(
            school_id: current_school_context.school_id,
            user_id: target_user_id,
            status: status,
            family_notified_on: family_notified_on,
            actor: current_user,
            cohort: audited_cohort
          )

          render json: { readiness: readiness_json(readiness) }
        rescue ActiveRecord::RecordInvalid => e
          render json: { error: e.message }, status: :unprocessable_entity
        end

        # DELETE /api/v1/study_helper/readiness/:user_id
        def destroy
          target_user_id = parse_positive_integer(params[:user_id])
          raise ActiveRecord::RecordNotFound unless target_user_id

          audited_cohort = authorize_target_learner!(target_user_id)
          return if performed?

          StudyHelperReadiness.clear!(
            school_id: current_school_context.school_id,
            user_id: target_user_id,
            actor: current_user,
            cohort: audited_cohort
          )

          render json: { readiness: nil }
        end

        private

        def require_readiness_staff!
          context = current_school_context
          render_forbidden("Staff access required") unless context.staff? && context.for_user?(current_user)
        end

        # The learner must be on this school's roster (an active or pending
        # student, the same set the cohort roster lists). Admins may act on any
        # such learner; other staff only on a learner in a cohort they teach.
        # Returns the cohort to record on the audit row, when one was named.
        def authorize_target_learner!(target_user_id)
          enrollments = Enrollment.roster_for_school(context: current_school_context).where(user_id: target_user_id)
          raise ActiveRecord::RecordNotFound unless User.not_archived.exists?(id: target_user_id) && enrollments.exists?

          cohort = nil
          if params[:cohort_id].present?
            cohort_id = parse_positive_integer(params[:cohort_id])
            raise ActiveRecord::RecordNotFound unless cohort_id && enrollments.exists?(cohort_id: cohort_id)

            cohort = current_school_context.cohorts.find(cohort_id)
          end
          return cohort if current_school_context.admin?

          candidates = cohort ? [ cohort ] : current_school_context.cohorts.where(id: enrollments.select(:cohort_id)).to_a
          return cohort if candidates.any? { |candidate| current_user.can_teach_cohort?(candidate, context: current_school_context) }

          render_forbidden("You are not assigned to teach a cohort for this learner")
          nil
        end

        def parse_notified_on(value)
          date = value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/) ? Date.iso8601(value) : nil
          today = Time.current.in_time_zone(current_school.time_zone).to_date
          if date.nil?
            render json: { error: "family_notified_on must be a date (YYYY-MM-DD)" }, status: :unprocessable_entity
          elsif date > today
            render json: { error: "family_notified_on can't be in the future" }, status: :unprocessable_entity
          end
          date
        rescue Date::Error
          render json: { error: "family_notified_on must be a date (YYYY-MM-DD)" }, status: :unprocessable_entity
          nil
        end

        def readiness_json(record)
          {
            user_id: record.user_id,
            status: record.status,
            family_notified_on: record.family_notified_on&.iso8601,
            set_by_user_id: record.set_by_user_id,
            updated_at: record.updated_at.iso8601
          }
        end
      end
    end
  end
end
