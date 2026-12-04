# Learner deadlines use the same assigned-content and close-time calculation as
# Learn. Keep the source projection separate from the calendar wire format.
class CalendarDeadlineFeed
  Event = Data.define(:uid, :starts_at, :changed_at, :title, :url)
  PRELOAD = SubmissionWindowContext::PRELOAD.map do |entry|
    entry == { learner_extensions: :granted_by } ? :learner_extensions : entry
  end.freeze
  LIMIT = 1_000

  def initialize(access, enrollments, at:)
    @access = access
    @enrollments = enrollments
    @at = at.utc
    @window = (@at - 30.days)..(@at + 366.days)
    @zone = access.school.time_zone
    @school_features = FeatureSwitches.for_setting(SchoolSetting.find_by(school_id: access.context.school_id),
      school_id: access.context.school_id, school_slug: access.context.school_slug)
  end

  def events
    ActiveRecord::Associations::Preloader.new(records: @enrollments, associations: PRELOAD).call
    SchoolContext::Request.set(context: @access.context) do
      @enrollments.flat_map { |enrollment| deadlines(enrollment) }
        .sort_by { |event| [ event.starts_at < @at ? 1 : 0, (event.starts_at - @at).abs, event.uid ] }
        .first(LIMIT)
    end
  end

  private

  def deadlines(enrollment)
    # A paused enrollment normally has a frozen library. Leave legacy repair
    # to the authenticated learning surfaces if that snapshot is missing.
    return [] if enrollment.paused? && enrollment.paused_lesson_ids.nil?

    content = AssignedLearningContent.new(enrollment, zone: @zone)
    context = SubmissionWindowContext.new(enrollment, content: content, school: @school_features, zone: @zone)
    windows = enrollment.cohort.cohort_module_submission_windows
      .select { |window| @access.context.owns?(window) && window.curriculum_id == enrollment.curriculum_id }
      .index_by { |window| [ window.module_id, window.week_number ] }
    url = nil

    content.modules.flat_map do |mod|
      events = {}
      content.lessons_for(mod).each do |lesson|
        next if lesson.completion_blocks.empty?

        starts_at = context.close_at(lesson)
        next unless starts_at && @window.cover?(starts_at)

        week = SubmissionWindowStatus.week_number_for_release_day(lesson.release_day)
        window = windows[[ mod.id, week ]]
        key, title, changed_at = source(context, lesson, mod, window, starts_at)
        uid = deadline_uid(enrollment, key)
        url ||= destination(enrollment)
        event = Event.new(uid: uid, starts_at: starts_at, changed_at: changed_at, title: title, url: url)
        previous = events[uid]
        events[uid] = event if previous.nil? || previous.changed_at < event.changed_at
      end
      events.values
    end
  end

  def source(context, lesson, mod, window, starts_at)
    enrollment = context.enrollment
    plan = enrollment.learning_plan
    extensions = enrollment.learner_extensions
    final_grants = extensions.select { |extension| extension.scope == "final" }
    lesson_grants = extensions.select { |extension| extension.scope == "lesson" && extension.lesson_id == lesson.id }
    week = SubmissionWindowStatus.week_number_for_release_day(lesson.release_day)
    week_grants = extensions.select do |extension|
      extension.scope == "module" && extension.module_id == mod.id && extension.week_number == week
    end
    personal_final = window.nil? || (enrollment.cohort.personal_pace? && plan&.active? && plan.learner_pace? &&
      FeatureSwitches.enabled?("learning_plans", cohort: enrollment.cohort, school: @school_features))

    if personal_final
      grants = final_grants + lesson_grants + week_grants
      revision = [ plan.updated_at, lesson.updated_at, *grants.map(&:updated_at) ].max
      return [ "plan:#{plan.id}", "#{lesson.title} due", revision ]
    end

    lesson_grants += final_grants if final_grants.any? && context.final_lesson&.id == lesson.id
    week_close = [ window.submissions_close_at, *week_grants.select(&:effective?).map(&:submissions_close_at) ].max
    revision = [ window.updated_at, mod.updated_at, *week_grants.map(&:updated_at), *lesson_grants.map(&:updated_at) ].max

    if starts_at > week_close
      return [ "lesson-extension:#{lesson_grants.map(&:id).min}", "#{lesson.title} due", [ revision, lesson.updated_at ].max ]
    end

    [ "window:#{window.id}", "#{mod.name} · Week #{week} submissions due", revision ]
  end

  def deadline_uid(enrollment, key)
    lineage = [ "calendar-deadline", @access.context.school_id, enrollment.cohort_id, enrollment.id, key ].join(":")
    digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, lineage)
    "#{digest}@learning-calendar"
  end

  def destination(enrollment)
    path = SchoolBranding.notification_path("/cohorts/#{enrollment.cohort_id}", @access.context.school_slug)
    FrontendUrlResolver.safe_deep_link(path)
  end
end
