module Api
  module V1
    module StudyHelper
      # Owner-only: mark a cohort as a study helper test cohort and set its
      # lower daily message limit. Audited once, as test_cohort_set.
      class TestCohortsController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_ai_platform_owner!

        # GET /api/v1/study_helper/test_cohorts
        def index
          rows = current_school_context.scope(StudyHelperTestCohort).order(:cohort_id).to_a
          render json: { test_cohorts: rows.map { |row| test_cohort_json(row.cohort_id, row) } }
        end

        # PUT /api/v1/study_helper/test_cohorts/:cohort_id
        # { enabled: true|false, daily_limit_override: 1..30 | null }
        # Replaces the cohort's setting; an omitted override clears it.
        def update
          cohort = current_school_context.cohorts.find(params[:cohort_id])
          enabled = params[:enabled]
          unless enabled == true || enabled == false
            return render json: { error: "enabled must be true or false" }, status: :unprocessable_entity
          end

          override = nil
          unless params[:daily_limit_override].nil?
            override = parse_positive_integer(params[:daily_limit_override])
            unless override && override <= ::StudyHelper::Limits::DAILY_LIMIT
              return render json: {
                error: "daily_limit_override must be a whole number from 1 to #{::StudyHelper::Limits::DAILY_LIMIT}"
              }, status: :unprocessable_entity
            end
          end
          if override && !enabled
            return render json: {
              error: "A daily limit override can only be set on a test cohort",
              code: "not_test_cohort"
            }, status: :unprocessable_entity
          end

          now = Time.current
          record = StudyHelperTestCohort.transaction do
            School.lock("FOR NO KEY UPDATE").find(current_school_context.school_id)
            row = current_school_context.scope(StudyHelperTestCohort).lock("FOR UPDATE").find_by(cohort_id: cohort.id)
            previous_enabled = row.present?
            previous_override = row&.daily_limit_override

            if enabled
              row ||= StudyHelperTestCohort.new(school_id: current_school_context.school_id, cohort_id: cohort.id)
              if row.new_record? || row.daily_limit_override != override
                row.daily_limit_override = override
                row.set_by_user_id = current_user.id
                row.save!
              end
            elsif row
              row.destroy!
              row = nil
            end

            if previous_enabled != enabled || previous_override != override
              AiAuditEvent.create!(
                school_id: current_school_context.school_id,
                feature_key: ::StudyHelper::Limits::FEATURE_KEY,
                event_type: "test_cohort_set",
                actor_user_id: current_user.id,
                cohort_id: cohort.id,
                payload_meta: {
                  "enabled" => enabled,
                  "previous_enabled" => previous_enabled,
                  "daily_limit_override" => override,
                  "previous_daily_limit_override" => previous_override
                },
                expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
                created_at: now
              )
            end

            row
          end

          render json: { test_cohort: test_cohort_json(cohort.id, record) }
        rescue ActiveRecord::RecordInvalid => e
          render json: { error: e.message }, status: :unprocessable_entity
        end

        private

        def test_cohort_json(cohort_id, record)
          {
            cohort_id: cohort_id,
            enabled: record.present?,
            daily_limit_override: record&.daily_limit_override,
            daily_limit: record&.daily_limit_override || ::StudyHelper::Limits::DAILY_LIMIT,
            set_by_user_id: record&.set_by_user_id,
            updated_at: record&.updated_at&.iso8601
          }
        end
      end
    end
  end
end
