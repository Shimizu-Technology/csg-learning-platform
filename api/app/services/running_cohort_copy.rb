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
    @needed = []
  end

  def call
    raise AuthoringCloneService::Invalid, "Choose an active cohort to copy" unless @source.active?
    if @source.curriculum.archived?
      raise AuthoringCloneService::Invalid, "Choose a cohort with an active or draft curriculum"
    end

    dates = ClassTemplateCohortSetup.requested_dates(@attributes, school_id: @school_id)
    start_date, end_date = dates.values_at("start_date", "end_date")
    days = (start_date - @source.start_date).to_i
    staff = confirmed_staff
    extraction = ClassTemplateChatProvisioner.definitions_from_cohort(@source)
    settings = reusable_settings
    content_defaults, schedules = module_setup(days)
    phases = phase_setup(days)
    sessions = session_setup(days)
    cohort = @context.cohorts.create!(
      school_id: @school_id, curriculum_id: @source.curriculum_id,
      class_template_id: @source.class_template_id,
      name: @attributes.fetch("name").strip, start_date:, end_date:,
      course_delivery: @source.course_delivery, cohort_type: @source.cohort_type, status: :upcoming,
      guided_access_ends_on: @source.guided_access_ends_on&.+(days),
      guided_support_ends_on: @source.guided_support_ends_on&.+(days),
      guided_access_months: @source.guided_access_months, guided_support_weeks: @source.guided_support_weeks,
      public_checkout_enabled: false, settings:, content_defaults:,
      class_setup_snapshot: {
        "source" => template_source,
        "time_zone" => @zone, "dates" => dates,
        "applied_defaults" => {
          "phases" => phases, "module_start_dates" => schedules,
          "attendance" => settings.except("features"), "reminders" => settings.fetch("features")
        }.merge(template_chat_defaults(extraction)).merge(template_email_defaults),
        "confirmed_staff" => staff.index_by { |member| member.user_id.to_s }.transform_values(&:id),
        "meetings" => meetings_defaults, "setup_needed" => @needed
      }
    )

    staff.select(&:instructor?).each do |member|
      cohort.cohort_instructor_assignments.create!(user_id: member.user_id)
    end
    schedules.each { |id, date| cohort.cohort_module_schedules.create!(module_id: id, start_date: date) }
    sessions.each do |attributes|
      cohort.cohort_setup_session_drafts.create!(school_id: @school_id, created_by: @actor, **attributes)
    end
    chat = ClassTemplateChatProvisioner.new(cohort: cohort, definitions: extraction, context: @context).call
    [ cohort, chat.issues ]
  end

  private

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

    source.slice("template_key", "version").merge("name" => ClassTemplateDefaults.strip_links(source["name"]) || "Class template")
  end

  def template_chat_defaults(extraction)
    # Ordinary cohorts continue to use their live channel definitions on
    # later copies. Keep pinned definitions for template-derived cohorts.
    return {} unless @snapshot.dig("applied_defaults", "chat").is_a?(Array)

    { "chat" => extraction.definitions }
  end

  # A copy starts from the class template's email defaults, not the source
  # cohort's approved schedule. Its own draft, review and signers come later.
  def template_email_defaults
    defaults = @snapshot.dig("applied_defaults", "cohort_email")
    return {} unless defaults.is_a?(Hash) || @source.class_template_id || @snapshot["source"].present?
    return {} unless ClassTemplateEmailDefaults.enabled?(@school_id)

    { "cohort_email" => defaults.is_a?(Hash) ? defaults.deep_dup : { "sequence" => [] } }
  end

  def module_setup(days)
    source_schedules = @context.scope(@source.cohort_module_schedules).index_by(&:module_id)
    selections = {}
    schedules = {}
    @source.teaching_modules(context: @context).reorder(:id).each do |mod|
      id = mod.id.to_s
      assigned = @source.content_defaults.nil? || @source.content_defaults.dig(id, "assigned") == true
      selections[id] = { assigned:, unlocked: false, unlock_date_override: nil }

      if (date = source_schedules[mod.id]&.start_date)
        schedules[id] = mod.next_start_date_on_or_after(date + days)
      elsif assigned && !@source.self_paced?
        name = ClassTemplateDefaults.strip_links(mod.name) || "Module"
        needs_setup("module:#{id}", "#{name} release schedule")
      end
    end
    [ selections, schedules ]
  end

  def phase_setup(days)
    Array(@snapshot.dig("applied_defaults", "phases")).map do |row|
      key = row.fetch("key")
      label = ClassTemplateDefaults.strip_links(row.fetch("label")) || "Phase"
      start_date = row["start_date"] && Date.iso8601(row["start_date"]) + days
      end_date = row["end_date"] && Date.iso8601(row["end_date"]) + days
      needs_setup("phase:#{key}:start", "#{label} start") unless start_date
      needs_setup("phase:#{key}:end", "#{label} end") if row["end"] && !end_date

      row.slice("key", "start", "end", "module_ids").merge("label" => label, "start_date" => start_date, "end_date" => end_date)
    end
  end

  def session_setup(days)
    zone = ActiveSupport::TimeZone[@zone]
    drafts = @context.scope(@source.cohort_setup_session_drafts).includes(:activated_event).order(:id)
      .reject { |draft| draft.activated_event && !draft.activated_event.active? }
    events = @context.scope(@source.office_hours).active.where.not(id: drafts.filter_map(&:activated_event_id)).order(:id)
    (drafts + events).map.with_index do |session, index|
      schedule = session.try(:activated_event) || session
      local = schedule.starts_at&.in_time_zone(zone)
      starts_at = ClassTemplateDates.session_time(zone, local.to_date + days, local.hour, local.min, local.sec + local.subsec) if local
      title = ClassTemplateDefaults.strip_links(session.title)&.truncate(120) ||
        (session.event_kind == "live_class" ? "Live class" : "Office hours")
      needs_setup("session:#{index}", "#{title} date and time") unless starts_at
      {
        event_kind: session.event_kind, title:, description: ClassTemplateDefaults.strip_links(session.description),
        recurrence: schedule.recurrence, starts_at:,
        ends_at: starts_at && schedule.ends_at && starts_at + (schedule.ends_at - schedule.starts_at)
      }
    end
  end

  def needs_setup(key, label)
    @needed << { "key" => key, "label" => label }
  end
end
