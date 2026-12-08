class ClassTemplateCohortSetup
  # The school lock is shared with staff membership and cohort mutations.
  def self.require_enabled!(context)
    unless context&.admin? && FeatureSwitches.for_school_id(context.school_id)["class_templates"]
      raise SchoolContext::Denied.new("Class templates are unavailable for the selected school", code: "class_templates_unavailable")
    end
  end

  def self.eligible_staff(context)
    context.memberships.active.where(role: %w[admin instructor])
      .joins(:user).merge(User.not_archived)
      .where.not(user_id: DataDeletionRequest.status_completed.select(:user_id))
  end

  def self.summary(cohort, chat_issues: nil)
    snapshot = cohort.class_setup_snapshot
    return unless snapshot

    workspace = Workspace.find_by(school_id: cohort.school_id, cohort_id: cohort.id)
    workspace_channels = workspace ? workspace.channels.where(school_id: cohort.school_id).ordered.to_a : []
    active_channels = workspace_channels.select(&:active?)
    chat_issues ||= ClassTemplateChatProvisioner.review_issues(
      cohort: cohort,
      workspace: workspace,
      channels: workspace ? workspace_channels : nil
    )
    setup_needed = snapshot.fetch("setup_needed").dup
    if cohort.self_paced?
      setup_needed.reject! do |entry|
        key = entry.fetch("key")
        key.start_with?("module:") && cohort.content_defaults.to_h.dig(key.delete_prefix("module:"), "assigned")
      end
    end
    existing_keys = setup_needed.pluck("key").to_set
    chat_issues.each do |issue|
      key = issue.fetch("key")
      next if existing_keys.include?(key)

      existing_keys << key
      setup_needed << { "key" => key, "label" => chat_issue_needed_label(issue) }
    end

    email = snapshot.dig("applied_defaults", "cohort_email")
    email = nil unless email.is_a?(Hash) && Array(email["sequence"]).any? &&
      ClassTemplateEmailDefaults.enabled?(cohort.school_id)

    {
      source: snapshot.fetch("source"), time_zone: snapshot.fetch("time_zone"),
      setup_needed: setup_needed, phases: snapshot.fetch("applied_defaults").fetch("phases"),
      attendance: cohort.settings.slice(*AttendanceSettings::COHORT_KEYS),
      reminders: cohort.settings.fetch("features", {}).slice("learner_nudges"),
      meetings: snapshot["meetings"],
      sessions: CohortSetupSessionDraft.where(school_id: cohort.school_id, cohort_id: cohort.id).order(:id)
        .as_json(only: CohortSetupSessionDraft::SUMMARY_FIELDS),
      chat: {
        channels: active_channels.as_json(only: %i[id name visibility position]),
        issues: chat_issues
      }
    }.merge(email ? { email: { emails: Array(email["sequence"]).size } } : {})
  end

  def self.chat_issue_needed_label(issue)
    return "Class chat conversations" if %w[missing_defaults not_provisioned].include?(issue["code"])

    "Class chat: #{issue.fetch('label')}"
  end
  private_class_method :chat_issue_needed_label

  def self.parse_date(value, label)
    return if value.nil? || value == ""

    raise Date::Error unless value.is_a?(String) && /\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z/.match?(value)

    Date.iso8601(value)
  rescue Date::Error
    raise AuthoringCloneService::Invalid, "#{label} must be a valid calendar date"
  end

  def self.requested_dates(attributes, school_id:)
    start = parse_date(attributes["start_date"], "Start date")
    unless start && start > LearningCalendar.today(school_id:)
      raise AuthoringCloneService::Invalid, "Choose a future start date in the school calendar"
    end

    finish = parse_date(attributes["end_date"], "End date")
    raise AuthoringCloneService::Invalid, "End date must be on or after the start date" if finish && finish < start

    { "start_date" => start, "end_date" => finish }
  end

  def initialize(template:, curriculum:, actor:, attributes:, context:)
    @template = template
    @curriculum = curriculum
    @actor = actor
    @attributes = attributes
    @context = context
    @defaults = template.defaults
    @needed = []
  end

  def call
    @zone = LearningCalendar.time_zone(school_id: @context.school_id)
    @modules = @context.scope(@curriculum.modules).index_by { |mod| mod.id.to_s }
    dates = requested_dates
    @dates = ClassTemplateDates.new(defaults: @defaults, dates: dates, modules: @modules, zone: @zone)
    roster = confirmed_staff
    end_date = @dates.resolve("end_date")
    if !end_date && (@defaults["require_end_date"] || @defaults["end"])
      needs_setup("end_date", "Cohort end date")
    end
    content_defaults, schedules = module_setup
    phases = phase_setup
    sessions = session_setup
    meetings = @defaults["meetings"]&.merge("timezone" => @zone)
    snapshot = {
      "source" => { "template_key" => @template.template_key, "version" => @template.version, "name" => @template.name },
      "time_zone" => @zone, "dates" => dates.merge("end_date" => end_date),
      "applied_defaults" => @defaults.except("sessions", "meetings", "checklist").merge("phases" => phases, "module_start_dates" => schedules),
      "confirmed_staff" => roster.transform_values(&:id),
      "meetings" => meetings, "setup_needed" => @needed
    }
    cohort = @context.cohorts.create!(
      school_id: @context.school_id, curriculum: @curriculum, class_template_id: @template.id,
      name: @attributes.fetch("name").strip, course_delivery: @defaults.fetch("course_delivery"),
      start_date: dates.fetch("start_date"), end_date: end_date, cohort_type: :custom, status: :upcoming,
      public_checkout_enabled: false, content_defaults: content_defaults,
      settings: @defaults.fetch("attendance").merge("features" => @defaults.fetch("reminders")),
      class_setup_snapshot: snapshot
    )
    sessions.each { |row| CohortSetupSessionDraft.create!(**row, school_id: cohort.school_id, cohort: cohort, created_by: @actor) }
    schedules.each { |mod_id, start_date| cohort.cohort_module_schedules.create!(module_id: mod_id, start_date: start_date) }
    roster.values.uniq.each do |member|
      cohort.cohort_instructor_assignments.create!(user_id: member.user_id) if member.instructor?
    end
    ClassTemplateChatProvisioner.new(cohort: cohort, definitions: @defaults.fetch("chat"), context: @context).call
    cohort
  end

  private

  def requested_dates
    dates = self.class.requested_dates(@attributes, school_id: @context.school_id)
    overrides = mapping("dates", @defaults.fetch("date_inputs"))
    named = @defaults.fetch("date_inputs").to_h do |row|
      key, label = row.values_at("key", "label")
      date = self.class.parse_date(overrides[key], label)
      needs_setup("date:#{key}", label) if date.nil? && row["required"]
      [ "date:#{key}", date ]
    end
    named.merge(dates)
  end

  def confirmed_staff
    roles = @defaults.fetch("roles")
    ids = mapping("staff", roles)
    unless [ nil, true, false ].include?(@attributes["staff_confirmed"]) &&
        (ids.empty? || @attributes["staff_confirmed"] == true) &&
        ids.values.all? { |id| id.is_a?(Integer) && id.between?(1, 2**63 - 1) }
      raise AuthoringCloneService::Invalid, "Confirm the current staff selected for this cohort"
    end

    staff = self.class.eligible_staff(@context).where(user_id: ids.values).index_by(&:user_id)
    unless (ids.values - staff.keys).empty?
      raise AuthoringCloneService::Invalid, "A selected staff member is unavailable in this school"
    end

    roles.each do |role|
      needs_setup("staff:#{role.fetch('key')}", role.fetch("label")) if role["required"] && !ids.key?(role.fetch("key"))
    end
    ids.transform_values { |id| staff.fetch(id) }
  end

  def mapping(field, definitions)
    values = @attributes.fetch(field, {})
    unless values.is_a?(Hash) && (values.keys - definitions.pluck("key")).empty?
      raise AuthoringCloneService::Invalid, "Choose #{field} defined on this template"
    end

    values
  end

  def module_setup
    selections = {}
    starts = {}
    @defaults.fetch("modules").each do |row|
      id = row.fetch("module_id").to_s
      next unless row["assigned"]

      date = @dates.resolve("module:#{id}:start")
      unless date
        needs_setup("module:#{id}", "#{row.fetch('name')} release schedule")
        next
      end

      selections[id] = { assigned: true, unlocked: false, unlock_date_override: nil }
      starts[id] = date
    end
    [ selections, starts ]
  end

  def phase_setup
    @defaults.fetch("phases").map do |row|
      key = row.fetch("key")
      start = @dates.resolve("phase:#{key}:start")
      finish = @dates.resolve("phase:#{key}:end")
      needs_setup("phase:#{key}:start", "#{row.fetch('label')} start") unless start
      needs_setup("phase:#{key}:end", "#{row.fetch('label')} end") if row["end"] && !finish
      row.merge("start_date" => start, "end_date" => finish)
    end
  end

  def session_setup
    @defaults.fetch("sessions").each_with_index.map do |row, index|
      starts_at = @dates.session_time(@dates.rebase(row["date"]), row.fetch("local_time"))
      needs_setup("session:#{index}", "#{row.fetch('title')} date and time") unless starts_at
      row.slice("event_kind", "title", "description", "recurrence").symbolize_keys.merge(
        starts_at: starts_at, ends_at: starts_at && starts_at + row.fetch("duration_minutes").minutes
      )
    end
  end

  def needs_setup(key, label)
    @needed << { "key" => key, "label" => label }
  end
end
