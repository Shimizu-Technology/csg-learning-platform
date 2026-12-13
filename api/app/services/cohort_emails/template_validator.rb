module CohortEmails
  class TemplateValidator
    DRAFT_PLACEHOLDER = /\{\{[^{}]*\}\}|\[(?:TODO|TBD|INSERT|PLACEHOLDER)\b[^\]]*\]|(?-i:\b(?:TODO|TBD)\b)/i
    MERGE_FIELD = /\{([^{}\r\n]*)\}/
    LITERAL_URL = %r{\b(?:[a-z][a-z\d+.-]*://|(?:javascript|data|file|mailto|tel):|www\.)\S+}i

    def initialize(defaults, catalog: MergeFieldCatalog.new(defaults))
      @roles = defaults.roles
      @catalog = catalog
    end

    def call(template)
      rules = Hash.try_convert(template.rules) || {}
      variants = Array(rules["variants"]).grep(Hash).select { |variant| variant["enabled"] == true }
      fields = Hash.try_convert(rules["fields"]) || {}
      audience = Hash.try_convert(rules["audience"])
      trigger = Hash.try_convert(rules["trigger"]) || {}
      validity = Hash.try_convert(rules["validity"]) || {}
      @errors = []
      @fields = []
      scan("subject", template.subject)
      scan("body", template.body)
      variants.each do |variant|
        %w[subject body].each { |attribute| scan("variants.#{variant['key']}.#{attribute}", variant[attribute]) }
      end
      fields.each do |field, fallback|
        unknown_field("fields.#{field}", field) unless @catalog.include?(field)
        scan("fields.#{field}", fallback, allow_fields: false)
      end
      validate_sender(rules)
      validate_audience(rules, audience, trigger) if audience
      if trigger["kind"].present? && trigger["kind"] != "manual" && rules["late_joiner_policy"] == "catch_up" &&
          validity["kind"] == "first_eligible_day"
        error("rules.validity", "late_joiner_cutoff_required", "Choose an explicit cutoff for late joiners.")
      end

      { validation_errors: @errors, warnings: warnings(rules, trigger, audience) }
    end

    private

    def scan(path, text, allow_fields: true)
      return unless text.is_a?(String)

      if text.match?(DRAFT_PLACEHOLDER)
        error(path, "draft_placeholder", "Replace the unfinished placeholder.")
      end

      remaining = text.gsub(DRAFT_PLACEHOLDER, " ").gsub(MERGE_FIELD) do
        field = Regexp.last_match(1)
        unknown_field(path, field) unless allow_fields && @catalog.include?(field)
        @fields << field
        ""
      end
      if remaining.match?(/[{}]/)
        error(path, "malformed_merge_field", "Put each merge field inside matching braces on one line.")
      end

      if text.match?(MeetingLinks::JOIN_URL)
        error(path, "raw_meeting_link", "Use an in-app class or office-hours field instead of a meeting join URL.")
      elsif text.match?(LITERAL_URL)
        error(path, "unapproved_link", "Use an in-app link field. Public resource URLs require approval for the cohort audience.")
      end
    end

    def validate_sender(rules)
      return if @roles.key?(rules["signer_role_key"])

      error("rules.signer_role_key", "unknown_sender_role", "Choose a sender role from this school.")
    end

    def validate_audience(rules, audience, trigger)
      # A turned-off variant still decides its group, so it counts as a progress condition.
      progress = (@fields & MergeFieldCatalog::PROGRESS_FIELDS.keys).any? || audience["progress_filter"] ||
        Array(rules["variants"]).any?
      error("rules.audience", "empty_audience", "Choose students or staff.") unless audience["students"] || audience["staff"]
      if progress && !audience["students"]
        error("rules.audience", "progress_requires_students", "Progress fields and conditions require a student audience.")
      end
      # Staff have no learner progress, so a progress condition or variant would silently skip them.
      if audience["students"] && audience["staff"] && (audience["progress_filter"] || Array(rules["variants"]).any?)
        error("rules.audience", "progress_excludes_staff", "Staff can’t receive email chosen by learner progress. Turn off Staff, or remove the progress condition and variants.")
      end
      # Event triggers run per learner event without staff fan-out.
      if audience["staff"] && PlanningEntries.event_trigger?(trigger)
        error("rules.audience", "event_trigger_excludes_staff", "Staff can’t receive event-triggered learner emails. Turn off Staff, or choose a fixed-date or manual trigger.")
      end
      if audience["include_pending_students"] && (!audience["students"] || rules["category"] != "required_logistics" || progress)
        error("rules.audience", "pending_student_audience", "Pending students require student logistics without progress fields or conditions.")
      end
    end

    def warnings(rules, trigger, audience)
      return [] unless trigger.values_at("kind", "event") == %w[personal_start first_course_open] && audience&.fetch("students", false) == true

      targets_not_started = AudienceEvaluator.reaches_not_started?(
        "audience" => audience, "variants" => Array(rules["variants"]).grep(Hash)
      )
      return [] unless targets_not_started || @fields.include?("sign_in_link")

      [ {
        path: "rules.trigger.event", code: "first_open_access_help",
        message: "Learners who never open the course will not receive this email from the first course open trigger."
      } ]
    end

    def unknown_field(path, field)
      error(path, "unknown_field", "Unknown field {#{field.truncate(100)}}.")
    end

    def error(path, code, message)
      issue = { path: path, code: code, message: message }
      @errors << issue unless @errors.include?(issue)
    end
  end
end
