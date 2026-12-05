module CohortEmails
  class SetupChecklist
    def initialize(cohort, context:, setting:)
      @cohort, @context, @setting = cohort, context, setting
    end

    def call
      school = School.find(@context.school_id)
      gate = Gate.new(school, @setting)
      builder = TimelineBuilder.new(@cohort, school:, setting: @setting, context: @context)
      timeline = builder.call
      entries = timeline.fetch(:entries)
      errors = timeline.fetch(:validation_errors)
      {
        configured: entries.any? && entries.all? { |entry| entry[:template] },
        signers_ready: entries.any? { |entry| entry[:template] } ? builder.signers_ready? : nil,
        sender_ready: gate.sender_ready?,
        reply_to_configured: gate.reply_to_configured?,
        schedule: schedule_status(timeline),
        review_blocked: errors.any?,
        required_timing_issues: entries.count { |entry| required_timing_issue?(entry) },
        open_delivery_issues: open_delivery_issues,
        personal_rules: @cohort.self_paced? ? personal_rules(entries) : []
      }.compact
    end

    private

    def schedule_status(timeline)
      return "needs_reapproval" if timeline[:needs_reapproval]
      return "approved" if timeline.dig(:last_approval, :active)

      "needs_review"
    end

    def required_timing_issue?(entry)
      entry[:category] == "required_logistics" && entry.fetch(:warnings).any? { |warning| warning[:code] == "no_eligible_tick" }
    end

    def open_delivery_issues
      return unless @context.admin?

      @context.scope(CohortEmailAttentionItem.open).where(cohort_id: @cohort.id).count
    end

    def personal_rules(entries)
      entries.filter_map do |entry|
        trigger = entry[:trigger]
        next unless trigger&.fetch("kind") == "personal_start"

        { key: entry.fetch(:key), name: entry.dig(:template, :name), event: trigger.fetch("event"),
          offset_days: trigger.fetch("offset_days"), recipient_local: entry.fetch(:recipient_local) }
      end
    end
  end
end
