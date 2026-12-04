module CohortEmails
  class TemplateValidator
    DRAFT_PLACEHOLDER = /\{\{[^{}]*\}\}|\[(?:TODO|TBD|INSERT|PLACEHOLDER)\b[^\]]*\]|\b(?:TODO|TBD)\b/i
    MERGE_FIELD = /\{([^{}\n]*)\}/
    LITERAL_URL = %r{\b(?:[a-z][a-z\d+.-]*://|(?:javascript|data|file|mailto|tel):|www\.)\S+}i
    RAW_MEETING_LINK = %r{\b(?:zoom\.us/j/|meet\.google\.com/|teams\.microsoft\.com/l/meetup-join|webex\.com/meet)}i

    def initialize(defaults, catalog: MergeFieldCatalog.new(defaults))
      @roles = defaults.roles
      @catalog = catalog
    end

    def call(template)
      rules = template.rules
      @errors = []
      @fields = []
      scan("subject", template.subject)
      scan("body", template.body)
      rules.fetch("variants").each do |variant|
        %w[subject body].each { |attribute| scan("variants.#{variant.fetch('key')}.#{attribute}", variant.fetch(attribute)) }
      end
      rules.fetch("fields").each do |field, fallback|
        unknown_field("fields.#{field}", field) unless @catalog.include?(field)
        scan("fields.#{field}", fallback, allow_fields: false)
      end
      validate_sender(rules)
      validate_audience(rules)
      if rules["late_joiner_policy"] == "catch_up" && rules.dig("validity", "kind") == "first_eligible_day"
        error("rules.validity", "late_joiner_cutoff_required", "Choose an explicit cutoff for late joiners.")
      end

      @errors
    end

    private

    def scan(path, text, allow_fields: true)
      if text.match?(DRAFT_PLACEHOLDER)
        error(path, "draft_placeholder", "Replace the unfinished placeholder.")
      end

      @fields.concat(text.gsub(DRAFT_PLACEHOLDER, "").scan(MERGE_FIELD).flatten.map do |field|
        unknown_field(path, field) unless allow_fields && @catalog.include?(field)
        field
      end)

      if text.match?(RAW_MEETING_LINK)
        error(path, "raw_meeting_link", "Use an in-app class or office-hours field instead of a meeting join URL.")
      elsif text.match?(LITERAL_URL)
        error(path, "unapproved_link", "Use an in-app link field. Public resource URLs require approval for the cohort audience.")
      end
    end

    def validate_sender(rules)
      return if @roles.key?(rules["signer_role_key"])

      error("rules.signer_role_key", "unknown_sender_role", "Choose a sender role from this school.")
    end

    def validate_audience(rules)
      audience = rules.fetch("audience")
      has_variants = rules.fetch("variants").any? { |variant| variant["enabled"] }
      progress = (@fields & MergeFieldCatalog::PROGRESS_FIELDS.keys).any? || audience["progress_filter"] || has_variants
      error("rules.audience", "empty_audience", "Choose students or staff.") unless audience["students"] || audience["staff"]
      if progress && !audience["students"]
        error("rules.audience", "progress_requires_students", "Progress fields and conditions require a student audience.")
      end
      if audience["include_pending_students"] && (!audience["students"] || rules["category"] != "required_logistics" || progress)
        error("rules.audience", "pending_student_audience", "Pending students require student logistics without progress fields or conditions.")
      end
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
