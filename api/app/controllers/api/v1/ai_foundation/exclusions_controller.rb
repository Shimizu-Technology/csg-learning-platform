module Api
  module V1
    module AiFoundation
      class ExclusionsController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_exclusion_staff!

        # GET /api/v1/ai_foundation/exclusions
        def index
          scope = current_school_context.scope(AiLearnerExclusion)
          if scalar_param(:feature_key)
            scope = scope.where(feature_key: parse_feature_key!(scalar_param(:feature_key)))
          end
          unless ActiveModel::Type::Boolean.new.cast(scalar_param(:include_cleared)) == true
            scope = scope.active
          end
          if scalar_param(:user_id)
            target_user_id = parse_positive_integer(params[:user_id])
            scope = target_user_id ? scope.where(user_id: target_user_id) : scope.none
          end

          if current_school_context.instructor?
            scope = scope.where(user_id: instructor_visible_learner_ids)
          end

          rows = scope.order(set_at: :desc, id: :desc).to_a
          render json: { exclusions: rows.map { |row| exclusion_json(row) } }
        end

        # POST /api/v1/ai_foundation/exclusions
        def create
          feature_key = parse_feature_key!(params[:feature_key])
          target_user_id = parse_positive_integer(params[:user_id])
          unless target_user_id
            return render json: { error: "user_id must be a positive integer" }, status: :unprocessable_entity
          end

          audited_cohort = resolve_optional_cohort_for_learner(target_user_id)
          return if performed?

          authorize_target_learner!(target_user_id, cohort: audited_cohort)
          return if performed?

          now = Time.current
          changed = false
          exclusion = AiLearnerExclusion.transaction do
            School.lock("FOR NO KEY UPDATE").find(current_school_context.school_id)
            record = current_school_context.scope(AiLearnerExclusion).lock("FOR UPDATE")
              .find_by(feature_key: feature_key, user_id: target_user_id)

            if record&.active?
              record
            else
              record ||= AiLearnerExclusion.new(
                school_id: current_school_context.school_id,
                feature_key: feature_key,
                user_id: target_user_id
              )
              record.active = true
              record.set_by_user_id = current_user.id
              record.set_at = now
              record.cleared_by_user_id = nil
              record.cleared_at = nil
              record.save!
              changed = true

              AiAuditEvent.create!(
                school_id: current_school_context.school_id,
                feature_key: feature_key,
                event_type: "exclusion_set",
                actor_user_id: current_user.id,
                subject_user_id: target_user_id,
                cohort_id: audited_cohort&.id,
                payload_meta: {
                  "exclusion_id" => record.id,
                  "action" => "set",
                  "set_at" => now.iso8601
                },
                expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
                created_at: now
              )

              record
            end
          end

          render json: { exclusion: exclusion_json(exclusion) }, status: (changed ? :created : :ok)
        rescue ActiveRecord::RecordInvalid => e
          render json: { error: e.message }, status: :unprocessable_entity
        end

        # DELETE /api/v1/ai_foundation/exclusions/:id
        def destroy
          exclusion = current_school_context.scope(AiLearnerExclusion).find(params[:id])
          if current_school_context.instructor? && !instructor_can_teach_learner?(exclusion.user_id)
            return render_forbidden("You are not assigned to teach a cohort for this learner")
          end

          now = Time.current
          AiLearnerExclusion.transaction do
            exclusion.lock!("FOR UPDATE")
            if exclusion.active?
              exclusion.update!(
                active: false,
                cleared_by_user_id: current_user.id,
                cleared_at: now
              )

              AiAuditEvent.create!(
                school_id: current_school_context.school_id,
                feature_key: exclusion.feature_key,
                event_type: "exclusion_cleared",
                actor_user_id: current_user.id,
                subject_user_id: exclusion.user_id,
                payload_meta: {
                  "exclusion_id" => exclusion.id,
                  "action" => "cleared",
                  "cleared_at" => now.iso8601
                },
                expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
                created_at: now
              )
            end
          end

          render json: { exclusion: exclusion_json(exclusion) }
        end

        private

        def require_exclusion_staff!
          context = current_school_context
          return render_forbidden("Staff access required") unless context.staff? && context.for_user?(current_user)
          return if context.admin?
          return if context.assignments_for(current_user).exists?

          render_forbidden("Instructor must be assigned to a cohort in this school")
        end

        def resolve_optional_cohort_for_learner(target_user_id)
          return nil if params[:cohort_id].blank?

          cohort_id = parse_positive_integer(params[:cohort_id])
          unless cohort_id
            render json: { error: "cohort_id must be a positive integer" }, status: :unprocessable_entity
            return nil
          end

          cohort = current_school_context.cohorts.find(cohort_id)
          unless Enrollment.for_school(context: current_school_context).exists?(cohort_id: cohort.id, user_id: target_user_id)
            raise ActiveRecord::RecordNotFound
          end

          cohort
        end

        def authorize_target_learner!(target_user_id, cohort: nil)
          unless target_belongs_to_school?(target_user_id)
            raise ActiveRecord::RecordNotFound
          end
          return if current_school_context.admin?

          allowed = if cohort
            current_user.can_teach_cohort?(cohort, context: current_school_context)
          else
            instructor_can_teach_learner?(target_user_id)
          end
          return if allowed

          render_forbidden("You are not assigned to teach a cohort for this learner")
        end

        def target_belongs_to_school?(target_user_id)
          return false unless User.not_archived.exists?(id: target_user_id)

          current_school_context.memberships.where(user_id: target_user_id, state: %w[active pending]).exists? ||
            Enrollment.for_school(context: current_school_context).exists?(user_id: target_user_id)
        end

        def instructor_visible_learner_ids
          assigned_cohort_ids = current_school_context.assignments_for(current_user).select(:cohort_id)
          Enrollment.for_school(context: current_school_context)
            .where(cohort_id: assigned_cohort_ids)
            .select(:user_id)
        end

        def instructor_can_teach_learner?(target_user_id)
          learner_cohort_ids = Enrollment.for_school(context: current_school_context)
            .where(user_id: target_user_id)
            .select(:cohort_id)
          current_school_context.cohorts.where(id: learner_cohort_ids).any? do |cohort|
            current_user.can_teach_cohort?(cohort, context: current_school_context)
          end
        end

        def exclusion_json(record)
          {
            id: record.id,
            school_id: record.school_id,
            feature_key: record.feature_key,
            user_id: record.user_id,
            active: record.active,
            set_by_user_id: record.set_by_user_id,
            set_at: record.set_at.iso8601,
            cleared_by_user_id: record.cleared_by_user_id,
            cleared_at: record.cleared_at&.iso8601,
            created_at: record.created_at.iso8601,
            updated_at: record.updated_at.iso8601
          }
        end
      end
    end
  end
end
