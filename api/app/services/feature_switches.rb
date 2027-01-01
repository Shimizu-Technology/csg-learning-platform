class FeatureSwitches
  # `student_experience_v2` is the redesigned student experience (W8): Learn's
  # course outline first, then Today, the lesson page and first run. It defaults
  # on for new cohorts and self-paced courses; cohorts already running when it
  # shipped have an Off override (migration 20261118020000). Web reads it with
  # `useStudentExperience`, mobile with `studentExperienceV2`.
  # Every switch must declare a boolean default here. Existing switches retain
  # their shipped defaults; add future switches as false until rollout is intended.
  DEFAULTS = {
    "private_meetings" => true,
    "office_hours" => true,
    "recordings" => true,
    "public_recording_links" => false,
    "class_channels" => true,
    "self_paced_peer_space" => false,
    "knowledge_checks" => true,
    "help_requests" => true,
    "github_sync" => true,
    "github_app" => false,
    "github_webhooks" => false,
    # X-6.6 hourly GitHub reconciliation & staged webhook replay.
    "github_reconciliation" => false,
    # X-6.8 reliable Redo GitHub issues: durable outbox scoped by enrollment and binding.
    "github_issue_delivery_v2" => false,
    # X-6.4 / AS-11 pure grade suggestions from verified exercise check policies.
    "github_grade_suggestions" => false,
    "announcements" => true,
    "interventions" => true,
    "learning_plans" => true,
    "student_experience_v2" => true,
    # W9.3 learner reminders: the school switch and an explicit cohort opt-in.
    "learner_nudges" => false,
    "certificates" => false,
    "grade_progress_csv" => false,
    "attendance" => false,
    "voice_dictation" => false,
    "cohort_emails" => false,
    "calendar_subscriptions" => false,
    "class_templates" => false,
    "learning_skip_dates" => false,
    "ai_grading_assistant" => false,
    "ai_study_helper" => false
  }.freeze
  # Switches a cohort only gets by opting in itself, with the school switch on:
  # a cohort that inherits gets Off even when the school default is On.
  COHORT_OPT_IN = %w[github_app github_webhooks github_reconciliation github_issue_delivery_v2 github_grade_suggestions self_paced_peer_space learner_nudges certificates grade_progress_csv ai_grading_assistant ai_study_helper].freeze
  # These switches require an activated school. Voice dictation supports a class opt-out;
  # AI switches require explicit school approval + platform-owner school enablement + cohort opt-in.
  SCHOOL_ONLY = %w[public_recording_links voice_dictation cohort_emails calendar_subscriptions class_templates learning_skip_dates ai_grading_assistant ai_study_helper].freeze
  NON_OVERRIDABLE_AT_COHORT = (SCHOOL_ONLY - %w[voice_dictation ai_grading_assistant ai_study_helper]).freeze
  KEYS = DEFAULTS.keys.freeze

  # Remove calendar_subscriptions after the edge-log check and private calendar phase gate.
  # Remove class_templates at the class setup phase gate.
  # Remove learning_skip_dates from this list at the rollout decision.
  OWNER_ENABLE_ONLY = %w[public_recording_links calendar_subscriptions class_templates learning_skip_dates voice_dictation ai_grading_assistant ai_study_helper].freeze

  # Pass `school:` (from .school) when resolving many cohorts, to read the school setting once.
  def self.for(cohort: nil, school: nil)
    defaults = school || self.school
    overrides = (cohort&.settings&.dig("features") || {}).slice(*KEYS).except(*NON_OVERRIDABLE_AT_COHORT).compact
    resolved = defaults.merge(overrides)
    resolved["voice_dictation"] = defaults["voice_dictation"] == true && overrides["voice_dictation"] != false if cohort
    if cohort && !overrides.key?("attendance")
      resolved["attendance"] = defaults["attendance"] == true && cohort.course_delivery == "program"
    end
    # Opt-in switches require both school activation and an explicit cohort opt-in.
    COHORT_OPT_IN.each { |key| resolved[key] = defaults[key] == true && overrides[key] == true } if cohort
    resolved
  end

  def self.enabled?(key, cohort: nil, school: nil)
    self.for(cohort: cohort, school: school)[key.to_s] == true
  end

  # Server-only switches never appear in learner/client payloads (session, dashboard,
  # cohorts), even when enabled at the school or cohort level. Admin feature_settings
  # endpoints read FeatureSwitches.for directly and still expose them for management.
  SERVER_ONLY = %w[github_webhooks github_reconciliation github_issue_delivery_v2 github_grade_suggestions grade_progress_csv ai_grading_assistant ai_study_helper].freeze

  # Disabled opt-in switches added after the baseline stay implicit in existing
  # client payloads. The management endpoint still includes explicit defaults and overrides.
  IMPLICIT_OFF_FOR_CLIENT = %w[public_recording_links certificates attendance cohort_emails calendar_subscriptions class_templates learning_skip_dates].freeze

  def self.for_client(features, scoped_session: false)
    hidden = SERVER_ONLY + IMPLICIT_OFF_FOR_CLIENT.reject { |key| features[key] == true }
    hidden += [ "voice_dictation" ] unless scoped_session
    features.except(*hidden)
  end

  # Preview/audit callers must not lazily create a settings row.
  def self.school(read_only: false)
    context = SchoolContext.current
    return for_setting(SchoolSetting.for_context(context)) if context

    setting = if read_only
      if SchoolSetting::RequestCache.enabled
        SchoolSetting::RequestCache.school_setting || SchoolSetting.find_by(id: 1).tap do |found|
          SchoolSetting::RequestCache.school_setting = found if found
        end
      else
        SchoolSetting.find_by(id: 1)
      end
    else
      SchoolSetting.current
    end
    for_setting(setting)
  end

  def self.for_setting(setting, school_id: SchoolContext.current&.school_id, school_slug: SchoolContext.current&.school_slug)
    overrides = (setting&.features || {}).slice(*KEYS)
    explicit_school_slug = school_slug
    if overrides["cohort_emails"] == true
      if school_slug.nil? && SchoolContext.enabled?
        owner_id = school_id || setting.school_id
        school_slug = School.where(id: owner_id).pick(:slug) if owner_id
      end
      overrides.delete("cohort_emails") unless SchoolContext.active_slugs.include?(school_slug)
    end
    return DEFAULTS.merge(overrides.except(*SCHOOL_ONLY)) unless SchoolContext.enabled?

    overrides.delete("public_recording_links") unless SchoolContext.active_slugs.include?(explicit_school_slug)
    overrides.delete("class_templates") unless SchoolContext.active_slugs.include?(school_slug)
    overrides.delete("learning_skip_dates") unless SchoolContext.active_slugs.include?(explicit_school_slug)
    unless SchoolContext.active_slugs.include?(explicit_school_slug)
      overrides.delete("ai_grading_assistant")
      overrides.delete("ai_study_helper")
    end

    voice_default = school_id == School::CSG_ID
    DEFAULTS.merge("voice_dictation" => voice_default).merge(overrides)
  end

  def self.for_school_id(school_id)
    context = SchoolContext.current
    school_slug = context&.school_id == school_id ? context&.school_slug : School.where(id: school_id).pick(:slug) if SchoolContext.enabled? && school_id
    for_setting(SchoolSetting.for_school_id(school_id), school_id: school_id, school_slug: school_slug)
  end

  def self.validate!(features)
    unless features.is_a?(Hash) && (features.keys - KEYS).empty? && features.values.all? { |v| [ true, false, nil ].include?(v) }
      raise ArgumentError, "Features must contain known switches with on, off, or inherit values"
    end
  end
end
