module CohortEmails
  class MergeFieldCatalog
    BASIC_FIELDS = {
      "first_name" => "First name", "cohort_name" => "Cohort name", "school_name" => "School name",
      "start_date" => "Start date", "instructor_name" => "Instructor name", "sign_in_link" => "Sign-in link",
      "first_lesson_link" => "First lesson link", "office_hours" => "Office hours",
      "sender_name" => "Sender name", "sender_title" => "Sender title",
      "program_lead_name" => "Program lead name", "program_lead_title" => "Program lead title",
      "lead_instructor_name" => "Lead instructor name", "live_start_date" => "Live class start date",
      "class_schedule" => "Class schedule", "live_class_link" => "Live class link"
    }.freeze
    PROGRESS_FIELDS = {
      "released_lessons_count" => "Released lesson count", "completed_lessons_count" => "Completed lesson count"
    }.freeze
    PHASE_FIELDS = /\Aphase\.[a-z0-9][a-z0-9_-]{0,79}\.(?:start_date|end_date|session_link)\z/

    RESOURCE_FIELDS = /\Aresource\.([a-z0-9][a-z0-9_-]{0,79})\.link\z/

    def initialize(defaults)
      @fields = BASIC_FIELDS.merge(PROGRESS_FIELDS)

      defaults.roles.each do |key, role|
        @fields["role.#{key}.name"] = "#{role.fetch('label')} — name"
        @fields["role.#{key}.title"] = "#{role.fetch('label')} — title"
      end

      defaults.aliases.values_at(*SchoolDefaults::PHASE_ALIASES).compact.uniq.each do |key|
        @fields["phase.#{key}.start_date"] = "#{key} — phase start date"
        @fields["phase.#{key}.end_date"] = "#{key} — phase end date"
        @fields["phase.#{key}.session_link"] = "#{key} — phase session link"
      end
    end

    def include?(field)
      @fields.key?(field) || PHASE_FIELDS.match?(field) || RESOURCE_FIELDS.match?(field)
    end

    def items
      @fields.map { |key, label| { key: key, label: label } }
    end
  end
end
