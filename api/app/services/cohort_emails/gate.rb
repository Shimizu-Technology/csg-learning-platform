module CohortEmails
  class Gate
    SWITCH = "cohort_emails".freeze

    def initialize(school, setting)
      @school = school
      @setting = setting
    end

    def self.require_active_school!(context)
      return if context && SchoolContext.active_slugs.include?(context.school_slug)

      raise SchoolContext::Denied.new("Cohort email requires an active school", code: "cohort_email_unavailable")
    end

    def self.require_owner!(actor)
      return if PlatformOwner.granted_to?(actor)

      raise SchoolContext::Denied.new("Only the platform owner can configure or turn on cohort email", code: "platform_owner_required")
    end

    # The caller authorizes school access and holds the school settings row lock.
    def self.validate_switch_change!(enabled, context:, setting:, actor:)
      require_active_school!(context)
      raise ArgumentError, "Choose on or off for cohort email" unless [ true, false ].include?(enabled)
      return unless enabled

      require_owner!(actor)
      gate = new(School.find(context.school_id), setting)
      raise ArgumentError, "Cohort email requires a verified school sender" unless gate.sender_ready?
      raise ArgumentError, "Confirm a Reply-To address before turning on cohort email" unless gate.reply_to_configured?
    end

    def enabled?
      SchoolContext.active_slugs.include?(@school.slug) && switched_on? && sender_ready? && reply_to_configured?
    end

    def switched_on?
      @setting&.features&.[](SWITCH) == true
    end

    def sender_ready?
      header = SchoolBranding.for_school(@school).email_sender
      return false if header.blank? || header.match?(/[\r\n]/)

      SchoolSetting.valid_cohort_email_address?(SchoolBranding.mailbox(header))
    rescue Mail::Field::ParseError
      false
    end

    def reply_to_configured?
      return false unless @setting&.has_attribute?(:cohort_email_reply_to)

      SchoolSetting.valid_cohort_email_address?(@setting.cohort_email_reply_to)
    end
  end
end
