module CohortEmails
  class EnrollmentPolicy
    def self.pending_allowed?(cohort, rules, target:, template:)
      start = cohort.start_date
      audience = rules.fetch("audience")
      template && start && target && target < start && audience["students"] && audience["include_pending_students"] == true &&
        rules["category"] == "required_logistics" && !AudienceEvaluator.progress_rules?(rules) &&
        [ template.subject, template.body ].none? do |text|
          (text.scan(TemplateValidator::MERGE_FIELD).flatten & MergeFieldCatalog::PROGRESS_FIELDS.keys).any?
        end
    end

    def initialize(entry, cohort:, now:)
      @entry, @cohort, @now = entry, cohort, now
      @target = Date.iso8601(entry["target_date"]) if entry["target_date"]
      @cutoff = Date.iso8601(entry["cutoff_date"]) if entry["cutoff_date"]
      @window = WindowCalculator.new(school_zone: entry.fetch("school_time_zone"), window: entry.fetch("send_window"),
        quiet_window: cohort.quiet_window)
    end

    attr_reader :target

    def cutoff_at = @window.school_cutoff(@cutoff)

    def timing(user:, learner:, joined_at:, approved_at:, catch_up:, pending: false)
      cutoff = cutoff_at
      return if cutoff && [ @now, joined_at ].compact.max >= cutoff

      recipient_local = learner && @entry.dig("rules", "recipient_local_send_window")
      profile_zone = @window.profile_zone(user&.time_zone) if recipient_local
      zone = profile_zone || @window.school_zone
      if target
        nominal = @window.plan(target:, cutoff: @cutoff, zone:)
        nominal_tick = nominal[:next_eligible_at]
        ordinary = nominal_tick && nominal_tick >= approved_at && (!joined_at || joined_at < nominal_tick)
        return unless ordinary || (catch_up && target_for_catch_up?)

        result = ordinary ? nominal : @window.plan(target:, cutoff: @cutoff, zone:, from: [ @now, joined_at ].compact.max)
      else
        offset_days = @entry.dig("rules", "trigger", "offset_days") || 0
        result = @window.plan(target: nil, cutoff: @cutoff, zone:, event_at: joined_at, offset_days:)
      end
      return unless result

      tick, cutoff = result.values_at(:next_eligible_at, :resolved_cutoff_at)
      return unless tick && cutoff && [ @now, joined_at ].compact.max < cutoff
      if pending
        start_at = @window.school_cutoff(@cohort.start_date - 1)
        return if [ @now, tick ].max >= start_at

        result[:resolved_cutoff_at] = [ cutoff, start_at ].min
      end

      result.fetch(:dispatch_timing).merge!("school_fallback" => !!(recipient_local && !profile_zone),
        "school_zone" => @window.school_zone.identifier)
      result
    end

    # Frozen zone and cutoff metadata for a recipient whose allowed window has
    # no eligible hourly tick before cutoff. Never produces a dispatchable tick.
    def untimeable_timing(user:, learner:, joined_at:)
      cutoff = cutoff_at
      return if cutoff && [ @now, joined_at ].compact.max >= cutoff

      recipient_local = learner && @entry.dig("rules", "recipient_local_send_window")
      profile_zone = @window.profile_zone(user&.time_zone) if recipient_local
      zone = profile_zone || @window.school_zone
      offset_days = @entry.dig("rules", "trigger", "offset_days") || 0
      result = @window.plan(target: nil, cutoff: @cutoff, zone:, event_at: joined_at, offset_days:)
      return unless result

      result.fetch(:dispatch_timing).merge!("school_fallback" => !!(recipient_local && !profile_zone),
        "school_zone" => @window.school_zone.identifier)
      result.merge(next_eligible_at: nil)
    end

    private

    def target_for_catch_up?
      @cutoff && @entry.dig("rules", "late_joiner_policy") == "catch_up"
    end
  end
end
