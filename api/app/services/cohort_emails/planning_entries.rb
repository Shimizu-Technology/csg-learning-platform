module CohortEmails
  class PlanningEntries
    LIVE = %w[planned active].freeze
    DIRECT_TRIGGER_KINDS = {
      "first_enrollment" => "first_enrollment",
      "certificate_issued" => "certificate_issued"
    }.freeze
    PERSONAL_START_TRIGGER_KINDS = {
      "purchase_fulfillment" => "purchase_fulfilled",
      "first_course_open" => "first_course_open"
    }.freeze
    EVENT_TRIGGER_KINDS = (DIRECT_TRIGGER_KINDS.keys + [ "personal_start" ]).freeze
    TRIGGER_KINDS = DIRECT_TRIGGER_KINDS.merge(PERSONAL_START_TRIGGER_KINDS).freeze
    class ConcurrentMaterialization < StandardError; end

    def self.trigger_hash(entry)
      return unless entry.is_a?(Hash)

      trigger = if entry.key?("rules")
        rules = entry["rules"]
        rules["trigger"] if rules.is_a?(Hash)
      elsif entry.key?("trigger")
        entry["trigger"]
      else
        entry
      end
      trigger if trigger.is_a?(Hash)
    end

    def self.event_trigger?(entry)
      trigger = trigger_hash(entry)
      trigger.present? && EVENT_TRIGGER_KINDS.include?(trigger["kind"])
    end

    def self.trigger_event_kind(entry)
      trigger = trigger_hash(entry)
      return unless trigger

      if trigger["kind"] == "personal_start"
        PERSONAL_START_TRIGGER_KINDS[trigger["event"]]
      else
        DIRECT_TRIGGER_KINDS[trigger["kind"]]
      end
    end

    def initialize(cohort, revision, now:)
      @cohort, @revision, @now = cohort, revision, now
      @entries = revision.schedule_snapshot.fetch("entries", []).sort_by { |entry| entry.fetch("sequence_entry_key") }
    end

    def fixed_work
      fixed = @entries.select { |entry| !entry["review_required"] && fixed?(entry) && in_horizon?(entry) }
      rows = existing(fixed).index_by { |row| [ row.template_key, row.occurrence_key ] }
      fixed.filter_map do |entry|
        row = rows[identity(entry).values_at(:template_key, :occurrence_key)]
        policy = EnrollmentPolicy.new(entry, cohort: @cohort, now: @now)
        next if policy.cutoff_at && policy.cutoff_at <= @now
        next if row && (!live?(row) || fanout_done?(row, entry))

        entry
      end
    end

    def for_trigger(trigger)
      if trigger.kind == "first_enrollment"
        eligible = @entries.reject { |entry| fixed?(entry) && entry["review_required"] }
        outside = eligible.select { |entry| fixed?(entry) && !in_horizon?(entry) }
        materialized = existing(outside).where(source_kind: "fixed_schedule", state: LIVE, schedule_revision_id: @revision.id)
          .pluck(:template_key, :occurrence_key).to_set
        eligible.select do |entry|
          if fixed?(entry)
            entry_identity = identity(entry)
            in_horizon?(entry) || materialized.include?(entry_identity.values_at(:template_key, :occurrence_key))
          else
            self.class.trigger_event_kind(entry) == trigger.kind && trigger.capture_seq >= entry.fetch("first_approved_seq")
          end
        end
      else
        @entries.select do |entry|
          !fixed?(entry) &&
            self.class.trigger_event_kind(entry) == trigger.kind &&
            trigger.capture_seq >= entry.fetch("first_approved_seq")
        end
      end
    end

    # Confirmed manual occasions of this revision with fan-out still to do.
    def manual_work
      students = "initial_fanout_completed_at IS NULL AND message_snapshot #>> '{rules,audience,students}' = 'true'"
      staff = "staff_fanout_completed_at IS NULL AND message_snapshot #>> '{rules,audience,staff}' = 'true'"
      scope.where(source_kind: "manual", schedule_revision_id: @revision.id, activation_version: @revision.activation_version, state: LIVE)
        .where("expires_at IS NULL OR expires_at > ?", @now).where("(#{students}) OR (#{staff})")
    end

    def without_delivery(entries, user_id, keys)
      rows = existing(entries).index_by { |row| [ row.template_key, row.occurrence_key ] }
      deliveries = CohortEmailRecipientDelivery.where(school_id: @cohort.school_id, occurrence_id: rows.values.map(&:id))
      delivered = deliveries.where(recipient_user_id: user_id).or(deliveries.where(recipient_key: keys)).pluck(:occurrence_id).to_set
      entries.reject do |entry|
        row = rows[identity(entry).values_at(:template_key, :occurrence_key)]
        row && (!live?(row) || delivered.include?(row.id))
      end
    end

    def lock_existing(entries, trigger: nil, mode:)
      existing(entries, trigger:).order(:id).lock(mode).index_by { |row| [ row.template_key, row.occurrence_key ] }
    end

    def occurrence_for(entry, rows, trigger: nil)
      event = trigger unless fixed?(entry)
      keys = identity(entry, trigger: event)
      row_key = keys.values_at(:template_key, :occurrence_key)
      return rows[row_key] if rows.key?(row_key)

      policy = EnrollmentPolicy.new(entry, cohort: @cohort, now: @now)
      cutoff = policy.cutoff_at
      return if cutoff && cutoff <= @now

      inserted = scope.insert(keys.merge(schedule_revision_id: @revision.id, template_version_id: entry.fetch("template_version_id"),
        sequence_entry_key: entry.fetch("sequence_entry_key"), source_kind: event ? "event_trigger" : "fixed_schedule",
        source_key: event ? event.source_key : entry.fetch("sequence_entry_key"), activation_version: @revision.activation_version,
        anchor_date: policy.target, scheduled_at: event ? event.occurred_at : TimelineDates.fixed_planning_at(policy.target),
        expires_at: cutoff, message_snapshot: entry, state: entry["review_required"] ? "review_required" : "active"), returning: %w[id])
      raise ConcurrentMaterialization if inserted.empty?

      rows[row_key] = scope.find(inserted.rows.sole.sole)
    end

    def live?(row)
      row && row.schedule_revision_id == @revision.id && row.activation_version == @revision.activation_version &&
        row.state.in?(LIVE) && !row.resolved_separately? && (!row.expires_at || @now < row.expires_at)
    end

    def held_for_review?(row)
      row && row.schedule_revision_id == @revision.id && row.activation_version == @revision.activation_version &&
        row.state == "review_required" && !row.resolved_separately? && (!row.expires_at || @now < row.expires_at)
    end

    private

    def fixed?(entry) = entry["target_date"] && TimelineDates::FIXED.include?(entry.dig("rules", "trigger", "kind"))

    def in_horizon?(entry) = TimelineDates.fixed_planning_at(Date.iso8601(entry.fetch("target_date"))) <= @now + 48.hours

    def fanout_done?(row, entry)
      audience = entry.fetch("rules").fetch("audience")
      (!audience["students"] || row.initial_fanout_completed_at) && (!audience["staff"] || row.staff_fanout_completed_at)
    end

    def scope = CohortEmailOccurrence.where(school_id: @cohort.school_id, cohort_id: @cohort.id)

    def identity(entry, trigger: nil)
      key = "entry:#{entry.fetch('sequence_entry_key')}"
      key += ":trigger:#{trigger.id}" if trigger
      { template_key: entry.fetch("template_key"), occurrence_key: key }
    end

    def existing(entries, trigger: nil)
      return scope.none if entries.empty?

      keys = entries.map { |entry| identity(entry, trigger: fixed?(entry) ? nil : trigger).values_at(:template_key, :occurrence_key) }
      scope.where([ :template_key, :occurrence_key ] => keys)
    end
  end
end
