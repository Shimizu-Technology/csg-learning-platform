# Copies configuration into a new cohort. The caller holds the school,
# curriculum and source cohort locks and commits the retry receipt with it.
class RunningCohortCopy
  def initialize(source:, actor:, attributes:, context:)
    @source = source
    @actor = actor
    @attributes = attributes
    @context = context
    @school_id = context.school_id
    @zone = LearningCalendar.time_zone(school_id: @school_id)
    @snapshot = source.class_setup_snapshot.to_h
  end

  def call
    raise AuthoringCloneService::Invalid, "Choose an active cohort to copy" unless @source.active?
    if @source.curriculum.archived?
      raise AuthoringCloneService::Invalid, "Choose a cohort with an active or draft curriculum"
    end

    start_date, end_date = requested_dates
    staff = confirmed_staff
    extraction = chat_definitions
    settings = reusable_settings
    cohort = @context.cohorts.create!(
      school_id: @school_id, curriculum_id: @source.curriculum_id,
      class_template_id: @source.class_template_id,
      name: @attributes.fetch("name").strip, start_date:, end_date:,
      course_delivery: @source.course_delivery, cohort_type: @source.cohort_type, status: :upcoming,
      public_checkout_enabled: false, settings:,
      class_setup_snapshot: {
        "source" => template_source,
        "time_zone" => @zone, "dates" => { "start_date" => start_date, "end_date" => end_date },
        "applied_defaults" => {
          "phases" => [], "attendance" => settings.except("features"), "reminders" => settings.fetch("features")
        }.merge(template_chat_defaults(extraction)),
        "confirmed_staff" => staff.index_by { |member| member.user_id.to_s }.transform_values(&:id),
        "meetings" => meetings_defaults, "setup_needed" => []
      }
    )

    staff.select(&:instructor?).each do |member|
      cohort.cohort_instructor_assignments.create!(user_id: member.user_id)
    end
    copy_sessions(cohort, (start_date - @source.start_date).to_i)
    chat = ClassTemplateChatProvisioner.new(cohort: cohort, definitions: extraction, context: @context).call
    [ cohort, chat.issues ]
  end

  private

  def requested_dates
    start = ClassTemplateCohortSetup.parse_date(@attributes["start_date"], "Start date")
    unless start && start > LearningCalendar.today(school_id: @school_id)
      raise AuthoringCloneService::Invalid, "Choose a future start date in the school calendar"
    end

    finish = ClassTemplateCohortSetup.parse_date(@attributes["end_date"], "End date")
    raise AuthoringCloneService::Invalid, "End date must be on or after the start date" if finish && finish < start

    [ start, finish ]
  end

  def confirmed_staff
    ids = @attributes["staff_ids"]
    unless @attributes["staff_confirmed"] == true && ids.is_a?(Array) &&
        ids.all? { |id| id.is_a?(Integer) && id.between?(1, 2**63 - 1) }
      raise AuthoringCloneService::Invalid, "Confirm the staff selected for the new cohort"
    end

    staff = ClassTemplateCohortSetup.eligible_staff(@context).where(user_id: ids).order(:id).to_a
    unless (ids - staff.map(&:user_id)).empty?
      raise AuthoringCloneService::Invalid, "A selected staff member is unavailable in this school"
    end

    staff
  end

  def reusable_settings
    settings = @source.settings
    threshold = settings[AttendanceSettings::THRESHOLD]
    lates = AttendanceSettings.lates_per_absence(@source)
    reminders = settings["features"].to_h.slice("learner_nudges").select { |_, value| [ true, false ].include?(value) }
    {
      AttendanceSettings::THRESHOLD => AttendanceSettings.valid_threshold?(threshold) ? threshold : nil,
      AttendanceSettings::LATES => lates, "features" => reminders
    }.compact
  end

  def meetings_defaults
    fields = ClassTemplateDefaults::MEETINGS.keys
    config = @context.scope(PrivateMeetingConfig).find_by(cohort_id: @source.id)
    values = config ? config.attributes.slice(*fields) : @snapshot["meetings"]&.slice(*fields)
    values&.merge("timezone" => @zone)
  end

  def template_source
    source = @snapshot["source"]
    return unless source

    source.slice("template_key", "version").merge("name" => remove_links(source["name"]) || "Class template")
  end

  def chat_definitions
    extraction = ClassTemplateChatProvisioner.definitions_from_cohort(@source)
    definitions = extraction.definitions.map do |definition|
      definition.merge("label" => remove_links(definition["label"]), "description" => remove_links(definition["description"]))
    end
    issues = extraction.issues.map do |issue|
      issue.merge("label" => remove_links(issue["label"]) || "Class chat", "reason" => remove_links(issue["reason"]))
    end
    ClassTemplateChatProvisioner::Extraction.new(definitions: definitions, issues: issues)
  end

  def template_chat_defaults(extraction)
    # Ordinary cohorts continue to use their live channel definitions on
    # later copies. Keep pinned definitions for template-derived cohorts.
    return {} unless @snapshot.dig("applied_defaults", "chat").is_a?(Array)

    { "chat" => extraction.definitions }
  end

  def copy_sessions(cohort, days)
    drafts = @context.scope(@source.cohort_setup_session_drafts).order(:id).to_a
    events = @context.scope(@source.office_hours).active.where.not(id: drafts.filter_map(&:activated_event_id)).order(:id)
    (drafts + events).each do |session|
      starts_at = session.starts_at&.in_time_zone(@zone)&.advance(days: days)
      cohort.cohort_setup_session_drafts.create!(
        school_id: @school_id, created_by: @actor, event_kind: session.event_kind,
        title: remove_links(session.title)&.truncate(120) || (session.event_kind == "live_class" ? "Live class" : "Office hours"),
        description: remove_links(session.description), recurrence: session.recurrence,
        starts_at: starts_at, ends_at: starts_at && starts_at + (session.ends_at - session.starts_at)
      )
    end
  end

  def remove_links(text)
    text&.gsub(%r{(?:[a-z][a-z0-9+.-]*://|\bwww\.)[^\s<>"']+}i, "")&.strip.presence
  end
end
