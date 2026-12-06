module Api
  module V1
    module AiFoundation
      class GradingExerciseConfigController < ApplicationController
        class ConfigParamError < StandardError; end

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
            before_ids = record ? Array(record.approved_exercise_ids).map(&:to_i) : []
            before_formats = record ? record.approved_exercise_formats : {}
            before_public_overrides = record ? record.public_criterion_overrides : {}
            before_reflections = record ? record.reflection_criterion_ids : []
            before_pilot_cohort_id = record&.pilot_cohort_id
            before_gate_ref = record&.gate_decision_ref
            used_gate_refs = record ? record.used_gate_decision_refs : []

            next_pilot_cohort_id = parsed[:pilot_cohort_provided] ? parsed[:pilot_cohort_id] : before_pilot_cohort_id
            next_approved_ids = if parsed[:approved_ids_provided]
              parsed[:approved_exercise_ids]
            else
              before_ids.uniq.sort
            end
            next_overrides = if parsed[:overrides_provided]
              parsed[:criterion_overrides]
            else
              before_public_overrides.dup
            end
            next_gate_ref = parsed[:gate_ref_provided] ? parsed[:gate_decision_ref] : before_gate_ref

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

            enforce_gate_decision_on_expansion!(
              created: created,
              record: record,
              before_ids: before_ids,
              before_formats: before_formats,
              before_reflections: before_reflections,
              before_pilot_cohort_id: before_pilot_cohort_id,
              used_gate_refs: used_gate_refs
            )

            changed_fields = tracked_changed_fields(
              record,
              created: created,
              before_ids: before_ids,
              before_formats: before_formats,
              before_public_overrides: before_public_overrides,
              before_pilot_cohort_id: before_pilot_cohort_id,
              before_gate_ref: before_gate_ref
            )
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
        rescue ConfigParamError, ActiveRecord::RecordInvalid => e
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
              raise ConfigParamError, "pilot_cohort_id must be a positive integer or null" unless parsed_cohort_id

              result[:pilot_cohort_id] = parsed_cohort_id
            end
          end

          if result[:approved_ids_provided]
            raw_ids = payload[:approved_exercise_ids]
            raise ConfigParamError, "approved_exercise_ids must be an array of positive integers" unless raw_ids.is_a?(Array)

            parsed_ids = raw_ids.map do |item|
              parsed_id = parse_positive_integer(item)
              raise ConfigParamError, "approved_exercise_ids must contain only positive integers" unless parsed_id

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
              raise ConfigParamError, "criterion_overrides must be an object mapping rubric criterion IDs to evidence kinds"
            end

            normalized = {}
            raw_hash.each do |raw_key, raw_val|
              key = raw_key.to_s
              unless AiGradingExerciseConfig::CRITERION_KEY_FORMAT.match?(key)
                raise ConfigParamError, "criterion_overrides keys must be positive integer criterion IDs"
              end
              unless raw_val.is_a?(String)
                raise ConfigParamError, "criterion_overrides values must be strings (#{AiGradingExerciseConfig::EVIDENCE_KINDS.join(' or ')})"
              end
              normalized[key] = raw_val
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
              raise ConfigParamError, "gate_decision_ref must be a string or null"
            end
          end

          result
        end

        def enforce_gate_decision_on_expansion!(created:, record:, before_ids:, before_formats:, before_reflections:, before_pilot_cohort_id:, used_gate_refs:)
          after_reflections = record.reflection_criterion_ids
          candidate_ref = AiGradingExerciseConfig.normalize_gate_ref(record.gate_decision_ref)

          if created
            return unless after_reflections.any?
            return if candidate_ref.present?

            raise ConfigParamError, "Declaring reflection criterion overrides requires a non-blank gate_decision_ref"
          end

          added_exercises = record.approved_exercise_ids - before_ids
          added_reflections = after_reflections - before_reflections
          after_formats = record.approved_exercise_formats
          format_changed = (record.approved_exercise_ids & before_ids).any? do |id|
            id_str = id.to_s
            before_formats[id_str].blank? || after_formats[id_str] != before_formats[id_str]
          end
          pilot_cohort_changed = record.pilot_cohort_id.present? && record.pilot_cohort_id != before_pilot_cohort_id

          return unless added_exercises.any? || added_reflections.any? || format_changed || pilot_cohort_changed
          return if candidate_ref.present? && !used_gate_refs.include?(candidate_ref)

          raise ConfigParamError,
            "Expanding approved_exercise_ids, reflection criterion overrides, exercise formats, or changing pilot_cohort_id requires a new unused gate_decision_ref"
        end

        def tracked_changed_fields(record, created:, before_ids:, before_formats:, before_public_overrides:, before_pilot_cohort_id:, before_gate_ref:)
          if created
            return %w[pilot_cohort_id approved_exercise_ids approved_exercise_formats criterion_overrides gate_decision_ref]
          end

          fields = []
          fields << "pilot_cohort_id" if record.pilot_cohort_id != before_pilot_cohort_id
          fields << "approved_exercise_ids" if record.approved_exercise_ids != before_ids
          fields << "approved_exercise_formats" if record.approved_exercise_formats != before_formats
          fields << "criterion_overrides" if record.public_criterion_overrides != before_public_overrides
          fields << "gate_decision_ref" if record.gate_decision_ref != before_gate_ref
          fields
        end

        def audit_snapshot(record)
          {
            "pilot_cohort_id" => record.pilot_cohort_id,
            "approved_exercise_ids" => Array(record.approved_exercise_ids),
            "approved_exercise_formats" => record.approved_exercise_formats,
            "criterion_overrides" => record.public_criterion_overrides,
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
            approved_exercise_formats: record.approved_exercise_formats,
            criterion_overrides: record.public_criterion_overrides,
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
