module Api
  module V1
    module AiFoundation
      class GradingExerciseConfigController < ApplicationController
        UPDATABLE_KEYS = %i[pilot_cohort_id approved_exercise_ids criterion_overrides gate_decision_ref].freeze

        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_config_reader!, only: %i[show]
        before_action :require_ai_platform_owner!, only: %i[update]

        # GET /api/v1/ai_foundation/grading_exercise_config
        def show
          record = current_school_context.scope(AiGradingExerciseConfig).first
          render json: { grading_exercise_config: record && config_json(record) }
        end

        # PUT /api/v1/ai_foundation/grading_exercise_config
        def update
          payload = config_params
          unless UPDATABLE_KEYS.any? { |key| payload.key?(key) }
            return render json: { error: "At least one configuration field is required" }, status: :unprocessable_entity
          end

          parsed = parse_update_params!(payload)
          now = Time.current

          config = AiGradingExerciseConfig.transaction do
            School.lock("FOR NO KEY UPDATE").find(current_school_context.school_id)
            record = current_school_context.scope(AiGradingExerciseConfig).lock("FOR UPDATE").first
            created = record.nil?
            before_snapshot = record ? audit_snapshot(record) : nil

            next_pilot_cohort_id = parsed[:pilot_cohort_provided] ? parsed[:pilot_cohort_id] : record&.pilot_cohort_id
            next_approved_ids = if parsed[:approved_ids_provided]
              parsed[:approved_exercise_ids]
            else
              Array(record&.approved_exercise_ids).map(&:to_i).uniq.sort
            end
            next_overrides = if parsed[:overrides_provided]
              parsed[:criterion_overrides]
            else
              (record&.criterion_overrides || {}).dup
            end
            next_gate_ref = parsed[:gate_ref_provided] ? parsed[:gate_decision_ref] : record&.gate_decision_ref

            enforce_gate_decision_on_expansion!(
              record: record,
              next_approved_ids: next_approved_ids,
              next_overrides: next_overrides,
              next_gate_ref: next_gate_ref
            )

            record ||= AiGradingExerciseConfig.new(
              school_id: current_school_context.school_id,
              config_version: 1
            )
            record.pilot_cohort_id = next_pilot_cohort_id
            record.approved_exercise_ids = next_approved_ids
            record.criterion_overrides = next_overrides
            record.gate_decision_ref = next_gate_ref
            record.updated_by_user_id = current_user.id

            unless record.valid?
              raise ActiveRecord::RecordInvalid, record
            end

            changed_fields = tracked_changed_fields(record, created: created)
            if created || changed_fields.any?
              record.config_version += 1 unless created
              record.save!

              AiAuditEvent.create!(
                school_id: current_school_context.school_id,
                feature_key: "grading",
                event_type: "config_updated",
                actor_user_id: current_user.id,
                cohort_id: record.pilot_cohort_id,
                payload_meta: {
                  "action" => "grading_exercise_config_updated",
                  "config_id" => record.id,
                  "version" => record.config_version,
                  "updated_fields" => changed_fields,
                  "approved_exercise_count" => record.approved_exercise_ids.size,
                  "before" => before_snapshot,
                  "after" => audit_snapshot(record)
                },
                expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
                created_at: now
              )
            end

            record
          end

          render json: { grading_exercise_config: config_json(config) }
        rescue ArgumentError, ActiveRecord::RecordInvalid => e
          render json: { error: e.message }, status: :unprocessable_entity
        end

        private

        def require_config_reader!
          return if PlatformOwner.granted_to?(current_user)

          context = current_school_context
          return render_forbidden("Staff access required") unless context.staff? && context.for_user?(current_user)
          return if context.admin?
          return if context.assignments_for(current_user).exists?

          render_forbidden("Instructor must be assigned to a cohort in this school")
        end

        def config_params
          nested = params[:grading_exercise_config]
          nested.is_a?(ActionController::Parameters) ? nested : params
        end

        def parse_update_params!(payload)
          result = {
            pilot_cohort_provided: payload.key?(:pilot_cohort_id),
            approved_ids_provided: payload.key?(:approved_exercise_ids),
            overrides_provided: payload.key?(:criterion_overrides),
            gate_ref_provided: payload.key?(:gate_decision_ref)
          }

          if result[:pilot_cohort_provided]
            raw_cohort_id = payload[:pilot_cohort_id]
            if raw_cohort_id.nil? || raw_cohort_id == ""
              result[:pilot_cohort_id] = nil
            else
              parsed_cohort_id = parse_positive_integer(raw_cohort_id)
              raise ArgumentError, "pilot_cohort_id must be a positive integer or null" unless parsed_cohort_id

              result[:pilot_cohort_id] = parsed_cohort_id
            end
          end

          if result[:approved_ids_provided]
            raw_ids = payload[:approved_exercise_ids]
            raise ArgumentError, "approved_exercise_ids must be an array of positive integers" unless raw_ids.is_a?(Array)

            parsed_ids = raw_ids.map do |item|
              parsed_id = parse_positive_integer(item)
              raise ArgumentError, "approved_exercise_ids must contain only positive integers" unless parsed_id

              parsed_id
            end
            result[:approved_exercise_ids] = parsed_ids.uniq.sort
          end

          if result[:overrides_provided]
            raw_overrides = payload[:criterion_overrides]
            raw_hash = if raw_overrides.is_a?(ActionController::Parameters)
              raw_overrides.to_unsafe_h
            elsif raw_overrides.is_a?(Hash)
              raw_overrides
            else
              raise ArgumentError, "criterion_overrides must be an object mapping rubric criterion IDs to evidence kinds"
            end

            normalized = {}
            raw_hash.each do |raw_key, raw_val|
              unless raw_val.is_a?(String)
                raise ArgumentError, "criterion_overrides values must be strings (#{AiGradingExerciseConfig::EVIDENCE_KINDS.join(' or ')})"
              end
              normalized[raw_key.to_s] = raw_val
            end
            result[:criterion_overrides] = normalized
          end

          if result[:gate_ref_provided]
            raw_ref = payload[:gate_decision_ref]
            if raw_ref.nil? || (raw_ref.is_a?(String) && raw_ref.strip.empty?)
              result[:gate_decision_ref] = nil
            elsif raw_ref.is_a?(String) || raw_ref.is_a?(Numeric)
              result[:gate_decision_ref] = raw_ref.to_s.strip
            else
              raise ArgumentError, "gate_decision_ref must be a string or null"
            end
          end

          result
        end

        def enforce_gate_decision_on_expansion!(record:, next_approved_ids:, next_overrides:, next_gate_ref:)
          return if record.nil?

          before_ids = Array(record.approved_exercise_ids).map(&:to_i)
          added_exercises = next_approved_ids - before_ids

          before_reflections = record.reflection_criterion_ids
          after_reflections = next_overrides.select { |_, value| value == "reflection" }.keys.sort
          added_reflections = after_reflections - before_reflections

          return unless added_exercises.any? || added_reflections.any?

          previous_ref = record.gate_decision_ref.to_s.strip
          candidate_ref = next_gate_ref.to_s.strip
          return if candidate_ref.present? && candidate_ref != previous_ref

          raise ArgumentError,
            "Expanding approved_exercise_ids or reflection criterion overrides requires a new distinct gate_decision_ref"
        end

        def tracked_changed_fields(record, created:)
          return %w[pilot_cohort_id approved_exercise_ids criterion_overrides gate_decision_ref] if created

          fields = []
          fields << "pilot_cohort_id" if record.will_save_change_to_pilot_cohort_id?
          fields << "approved_exercise_ids" if record.will_save_change_to_approved_exercise_ids?
          fields << "criterion_overrides" if record.will_save_change_to_criterion_overrides?
          fields << "gate_decision_ref" if record.will_save_change_to_gate_decision_ref?
          fields
        end

        def audit_snapshot(record)
          {
            "pilot_cohort_id" => record.pilot_cohort_id,
            "approved_exercise_ids" => Array(record.approved_exercise_ids),
            "criterion_overrides" => record.criterion_overrides.is_a?(Hash) ? record.criterion_overrides : {},
            "config_version" => record.config_version,
            "gate_decision_ref" => record.gate_decision_ref
          }
        end

        def config_json(record)
          {
            id: record.id,
            school_id: record.school_id,
            pilot_cohort_id: record.pilot_cohort_id,
            approved_exercise_ids: record.approved_exercise_ids,
            criterion_overrides: record.criterion_overrides,
            config_version: record.config_version,
            gate_decision_ref: record.gate_decision_ref,
            updated_by_user_id: record.updated_by_user_id,
            created_at: record.created_at.iso8601,
            updated_at: record.updated_at.iso8601
          }
        end
      end
    end
  end
end
