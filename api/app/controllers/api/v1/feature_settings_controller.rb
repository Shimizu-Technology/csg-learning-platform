module Api
  module V1
    class FeatureSettingsController < ApplicationController
      class RolloutRestricted < StandardError; end
      private_constant :RolloutRestricted

      # Turning calendar subscriptions back on while links are paused needs an
      # explicit choice: restore them or revoke them all.
      class PausedCalendarLinksChoiceRequired < StandardError
        attr_reader :count

        def initialize(count)
          @count = count
          super("#{count} private calendar #{count == 1 ? 'link was' : 'links were'} paused. Choose whether to restore them or revoke them all.")
        end
      end
      private_constant :PausedCalendarLinksChoiceRequired

      PAUSED_CALENDAR_LINK_CHOICES = %w[restore revoke].freeze

      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :authorize_feature_settings!
      before_action :require_school_settings_storage!

      def show
        render json: with_paused_calendar_links(payload)
      end

      def changes
        scope = FeatureSwitchChange.includes(:actor, :cohort).order(created_at: :desc, id: :desc)
        if (context = current_school_context)
          scope = context.scope(FeatureSwitchChange).merge(scope)
          scope = scope.where(cohort_id: nil).or(scope.where(cohort_id: context.cohorts.select(:id)))
        elsif FeatureSwitchChange.column_names.include?("school_id")
          scope = scope.where(school_id: [ nil, School::CSG_ID ])
        end
        scope = scope.where(cohort_id: cohort.id) if cohort
        rows = scope.limit(50).to_a
        render json: {
          changes: rows.map { |row| change_json(row) }
        }
      end

      def update
        features = params.fetch(:features, ActionController::Parameters.new).to_unsafe_h.slice(*FeatureSwitches::KEYS)
        features.delete("voice_dictation") unless current_school_context
        if cohort && features.keys.intersect?(FeatureSwitches::NON_OVERRIDABLE_AT_COHORT)
          raise ArgumentError, "School-only features cannot be overridden for a cohort"
        end
        context = current_school_context
        if !context && features.key?("public_recording_links")
          raise ArgumentError, "Recording links require an activated school"
        end
        if !context && features.delete("calendar_subscriptions") == true
          raise ArgumentError, "School-only features require an activated school"
        end
        if !context && features.key?("learning_skip_dates")
          FeatureSwitches.validate!(features.slice("learning_skip_dates"))
          if features.delete("learning_skip_dates") == true
            raise ArgumentError, "School-only features require an activated school"
          end
        end
        if !context && features.key?("class_templates")
          raise ArgumentError, "Class templates can only be configured for an active school"
        end
        if owner_enable_restricted?(features, context, current_school_features: scoped_school_features) && !PlatformOwner.granted_to?(current_user)
          return render_forbidden("Not available for schools yet.", code: "feature_rollout_restricted")
        end
        FeatureSwitches.validate!(features)

        cohort_email_switch = CohortEmails::Gate::SWITCH
        cohort_email_requested = features.key?(cohort_email_switch)
        cohort_email_enabled = features.delete(cohort_email_switch)
        if !SchoolContext.enabled? && (features.keys & FeatureSwitches::SCHOOL_ONLY).any? { |key| features[key] == true }
          raise ArgumentError, "School-only features require an activated school"
        end
        FeatureSwitches::SCHOOL_ONLY.each { |key| features.delete(key) } unless SchoolContext.enabled?
        attendance_keys = cohort ? AttendanceSettings::COHORT_KEYS : AttendanceSettings::SCHOOL_KEYS
        attendance = params.permit(*attendance_keys).to_h
        if attendance_keys.any? { |key| params.key?(key) && !attendance.key?(key) }
          raise ArgumentError, "Attendance settings must be scalar values"
        end
        AttendanceSettings.validate!(attendance)
        ai_switch_requested = features.keys.intersect?(Ai::Features::SWITCH_KEYS.values)
        result = SchoolSetting.transaction do
          School.lock("FOR NO KEY UPDATE").find(context.school_id) if context && !cohort && (cohort_email_requested || ai_switch_requested)
          record = cohort || SchoolSetting.find_or_create_for_context!(context)
          record.with_lock(cohort_email_requested ? "FOR NO KEY UPDATE" : "FOR UPDATE") do
            school = cohort ? settings_for_payload : record
            before = payload(school)
            if !cohort && owner_enable_restricted?(features, context, current_school_features: before[:features]) &&
                !PlatformOwner.granted_to?(current_user)
              raise RolloutRestricted
            end
            if cohort && features["voice_dictation"] == true && !before[:defaults]["voice_dictation"]
              raise ArgumentError, "Turn on voice dictation for the school before enabling it for a class."
            end
            if cohort
              validate_ai_cohort_opt_in!(features, before: before, context: context)
            else
              validate_ai_school_enable!(features, before: before, context: context)
              resolve_paused_calendar_links!(features, before: before, context: context)
            end
            record.review_response_time = params[:review_response_time].presence if params.key?(:review_response_time)
            if cohort
              cohort.review_offer = params[:review_offer] if params.key?(:review_offer)
              settings = cohort.settings.to_h.merge(attendance)
              if params.key?(:features)
                previous = settings["features"].to_h
                retained = current_school_context&.instructor? ? previous : previous.slice("voice_dictation", *Ai::Features::SWITCH_KEYS.values)
                settings["features"] = retained.merge(features).compact
              end
              cohort.update!(settings: settings)
            else
              record.school_id = context.school_id if context
              mode = params[:public_catalog_mode] || record.public_catalog_mode
              stored = record.features.to_h
              if params.key?(:features)
                retained = [ SchoolSetting::LEARNER_WORK_EXPORT_WINDOW_KEY, *AttendanceSettings::SCHOOL_KEYS ]
                retained += FeatureSwitches::SCHOOL_ONLY - features.keys
                stored = stored.slice(*retained).merge(features.compact)
              end
              if cohort_email_requested
                CohortEmails::Gate.validate_switch_change!(cohort_email_enabled, context: context, setting: record, actor: current_user)
                raise SchoolContext::Denied unless context.memberships.active.where(role: "admin")
                  .joins(:user).merge(User.not_archived).exists?(id: context.membership_id, user_id: current_user.id)
                stored[cohort_email_switch] = cohort_email_enabled
              end
              record.features = stored.merge(attendance).compact
              record.update!(public_catalog_mode: mode)
              CohortEmails::SchoolDisableHandler.after_settings_write!(record, actor: current_user) if cohort_email_requested
            end
            after = payload(school)
            history = audit_scope(context)
            history.create!(actor: current_user, cohort: cohort, before: before, after: after)
            after
          end
        end
        render json: with_paused_calendar_links(result)
      rescue PausedCalendarLinksChoiceRequired => e
        render json: { error: e.message, code: "paused_calendar_links_choice_required", paused_calendar_links: e.count },
          status: :conflict
      rescue RolloutRestricted
        render_forbidden("Not available for schools yet.", code: "feature_rollout_restricted")
      rescue Ai::CohortOptInGate::RejectedError => e
        render json: { error: e.message, reasons: e.reasons, blocks: e.blocks }, status: :unprocessable_entity
      rescue ArgumentError, ActiveRecord::RecordInvalid => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      private

      def authorize_feature_settings!
        context = current_school_context
        if context&.instructor? && params[:cohort_id].present? && action_name != "changes"
          context.assignments_for(current_user).find_by!(cohort_id: cohort.id)
          return if action_name == "show"

          submitted = params[:features]
          return if submitted.is_a?(ActionController::Parameters) &&
            submitted.keys == [ "voice_dictation" ] &&
            !params.keys.intersect?([ "review_response_time", "review_offer", "public_catalog_mode", *AttendanceSettings::COHORT_KEYS ])

          return render_forbidden("Only voice dictation can be changed by instructors.")
        end

        require_admin!
      end

      def owner_enable_restricted?(features, context, current_school_features: scoped_school_features)
        ai_keys = Ai::Features::SWITCH_KEYS.values
        non_ai_keys = FeatureSwitches::OWNER_ENABLE_ONLY - ai_keys
        non_ai_keys -= [ "voice_dictation" ] if cohort || context&.school_id == School::CSG_ID
        return true if non_ai_keys.any? { |key| features[key] == true }
        return false if cohort

        ai_keys.any? { |key| features[key] == true && current_school_features[key] != true }
      end

      # Runs under the school setting lock, before the switch is saved. Links
      # cannot be issued while the switch is off, so the count cannot grow here.
      def resolve_paused_calendar_links!(features, before:, context:)
        return unless context && features["calendar_subscriptions"] == true && before[:features]["calendar_subscriptions"] != true

        paused = CalendarSubscription.active_for_school(context: context).count
        return if paused.zero?

        choice = params[:paused_calendar_links]
        raise PausedCalendarLinksChoiceRequired.new(paused) unless PAUSED_CALENDAR_LINK_CHOICES.include?(choice)
        return if choice == "restore"

        revoked = CalendarSubscription.revoke_paused_for_school!(context: context)
        return if revoked.zero?

        SchoolAuditLedger.record!(school_id: context.school_id, action: "calendar_subscriptions.paused_links_revoked",
          subject_type: "School", subject_id: context.school_id, details: { "count" => revoked })
      end

      # The owner needs the paused link count before turning the switch back on.
      def with_paused_calendar_links(data)
        context = current_school_context
        return data if cohort || !context || data.dig(:features, "calendar_subscriptions") == true

        paused = CalendarSubscription.active_for_school(context: context).count
        paused.zero? ? data : data.merge(paused_calendar_links: paused)
      end

      def validate_ai_school_enable!(features, before:, context:)
        Ai::Features::SWITCH_KEYS.each do |feature_key, switch_key|
          next unless features[switch_key] == true && before[:features][switch_key] != true

          unless context
            raise ArgumentError, "AI features require an active school context."
          end
          unless AiFeatureApproval.for_school_feature(context.school_id, feature_key).active.exists?
            raise ArgumentError, "An active approval for #{feature_key} is required before enabling #{switch_key} for this school."
          end
        end
      end

      def validate_ai_cohort_opt_in!(features, before:, context:)
        Ai::Features::SWITCH_KEYS.each do |feature_key, switch_key|
          next unless features[switch_key] == true && before[:overrides][switch_key] != true

          unless context
            raise ArgumentError, "AI features require an active school context."
          end
          unless before[:defaults][switch_key] == true
            raise ArgumentError, "Turn on #{switch_key} for the school before opting a cohort in."
          end
          Ai::CohortOptInGate.validate!(
            feature_key: feature_key,
            cohort: cohort,
            school_id: context.school_id,
            actor: current_user
          )
        end
      end

      def audit_scope(context)
        return context.scope(FeatureSwitchChange) if context
        return FeatureSwitchChange unless FeatureSwitchChange.column_names.include?("school_id") && School.csg

        FeatureSwitchChange.where(school_id: School::CSG_ID)
      end

      def require_school_settings_storage!
        return unless current_school_context

        # Resolve a requested cohort from the selected school before checking
        # settings availability, so foreign and missing IDs share a 404.
        cohort
        return if SchoolSetting.column_names.include?("school_id") && FeatureSwitchChange.column_names.include?("school_id")

        render json: { error: "School settings storage is unavailable", code: "school_settings_unavailable" },
          status: :service_unavailable
      end

      def cohort
        return if params[:cohort_id].blank?

        @cohort ||= if current_school_context
          current_school_context.cohorts.find(params[:cohort_id])
        else
          Cohort.legacy_csg.find(params[:cohort_id])
        end
      end

      def settings_for_payload
        current_school_setting || SchoolSetting.new
      end

      def payload(school = settings_for_payload)
        defaults = FeatureSwitches.for_setting(school)
        review = cohort&.course_review(setting: school)
        review_work_block = cohort&.course_review_work_block(context: current_school_context)
        { review_response_time: review ? review[:instructor_response_target] : school.review_response_time,
          review_offer: review&.fetch(:review_offer),
          review_response_time_override: cohort&.review_response_time,
          review_response_time_default: school.review_response_time,
          **(cohort ? {
            course_review_work_marked: review_work_block.present?,
            course_review_work_block: review_work_block && CourseReviewWorkMark::Conflict.block_payload(review_work_block)
          } : {}),
          features: FeatureSwitches.for(cohort: cohort, school: defaults), defaults: defaults,
          overrides: (cohort&.settings&.dig("features") || {}).slice(*FeatureSwitches::KEYS).except(*FeatureSwitches::NON_OVERRIDABLE_AT_COHORT),
          cohort: cohort && { id: cohort.id, name: cohort.name }, public_catalog_mode: school.public_catalog_mode,
          **attendance_settings_payload(school, defaults) }
      end

      def attendance_settings_payload(school, defaults)
        default_threshold = AttendanceSettings.school_threshold(school)
        if cohort
          { attendance_absence_threshold: cohort.settings.to_h[AttendanceSettings::THRESHOLD],
            attendance_absence_threshold_default: default_threshold,
            attendance_lates_per_absence: AttendanceSettings.lates_per_absence(cohort),
            attendance_inherited: defaults["attendance"] == true && cohort.course_delivery == "program" }
        else
          { attendance_absence_threshold: school.features.to_h[AttendanceSettings::THRESHOLD],
            attendance_absence_threshold_default: AttendanceSettings::DEFAULT_THRESHOLD,
            attendance_notify_observers: AttendanceSettings.notify_observers?(school) }
        end
      end

      def change_json(row)
        before_data = row.before.is_a?(Hash) ? row.before : {}
        after_data = row.after.is_a?(Hash) ? row.after : {}
        scoped_key = row.cohort_id.present? ? "overrides" : "features"
        before_map = before_data[scoped_key].is_a?(Hash) ? before_data[scoped_key] : {}
        after_map = after_data[scoped_key].is_a?(Hash) ? after_data[scoped_key] : {}
        diff = []
        FeatureSwitches::KEYS.each do |key|
          old_val = before_map[key]
          new_val = after_map[key]
          next if old_val == new_val

          diff << { key: key, from: old_val, to: new_val }
        end
        if row.cohort_id.nil? && before_data["public_catalog_mode"] != after_data["public_catalog_mode"]
          diff << { key: "public_catalog_mode", from: before_data["public_catalog_mode"], to: after_data["public_catalog_mode"] }
        end
        (AttendanceSettings::COHORT_KEYS | AttendanceSettings::SCHOOL_KEYS).each do |key|
          next if before_data[key] == after_data[key]

          diff << { key: key, from: before_data[key], to: after_data[key] }
        end
        %w[public_checkout_enabled checkout_test_student_id offering_price_verified].each do |key|
          next if before_data[key] == after_data[key]

          from, to = [ before_data[key], after_data[key] ]
          if key == "checkout_test_student_id"
            from, to = from&.to_s, to&.to_s
          end
          diff << { key: key, from: from, to: to }
        end
        if before_data["review_offer"] != after_data["review_offer"]
          diff << { key: "review_offer", from: before_data["review_offer"], to: after_data["review_offer"] }
        end
        before_review = row.cohort_id.present? ? before_data["review_response_time_override"] : before_data["review_response_time"]
        after_review = row.cohort_id.present? ? after_data["review_response_time_override"] : after_data["review_response_time"]
        if before_review != after_review
          diff << { key: "review_response_time", from: before_review, to: after_review }
        end
        {
          id: row.id,
          created_at: row.created_at,
          actor: row.actor && { id: row.actor.id, full_name: row.actor.full_name, email: row.actor.email },
          cohort: row.cohort && { id: row.cohort.id, name: row.cohort.name },
          diff: diff
        }
      end
    end
  end
end
