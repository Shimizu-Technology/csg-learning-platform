class EnrollmentCapabilities
  def self.for(enrollment, features: FeatureSwitches.for(cohort: enrollment.cohort), blocked_support: nil, context: nil, include_question_period: false, now: Time.current)
    can_submit = enrollment.active?
    support_mode = if enrollment.guided_help_available?
      "guided_help"
    elsif course_questions_available?(enrollment, blocked_support: blocked_support, context: context)
      "course_question"
    else
      "none"
    end

    {
      live_support: !enrollment.cohort.self_paced?,
      features: FeatureSwitches.for_client(features),
      can_submit: can_submit,
      read_only: !can_submit,
      support_mode: features["help_requests"] ? support_mode : "none",
      support_expires_at: enrollment.support_expires_at,
      **(include_question_period ? question_period(enrollment, features: features, now: now) : {}),
      access_expires_at: enrollment.access_expires_at,
      support_instructor_id: context && !enrollment.cohort.valid_support_instructor? ? nil : enrollment.cohort.support_instructor_id
    }
  end

  def self.question_period(enrollment, features:, now: Time.current)
    return {} unless enrollment.cohort.self_paced? && features["help_requests"]
    # Before the first open, a deadline kept from earlier terms isn't final: opening sets this course's.
    opens_later = enrollment.active? && !enrollment.first_opened_at
    return { support_expires_at: enrollment.support_expires_at } if enrollment.support_expires_at && !opens_later
    return {} unless opens_later

    { support_expires_at: nil, support_expires_if_opened_now: enrollment.support_end_from(now) }
  end

  def self.course_questions_available?(enrollment, blocked_support: nil, context: nil)
    cohort = enrollment.cohort
    instructor = cohort.support_instructor
    return false unless cohort.self_paced? && enrollment.instructor_support_active?
    return false unless context ? cohort.valid_support_instructor? : instructor&.staff? && !instructor.archived?
    return false if cohort.completed? || cohort.archived? || cohort.workspace&.archived?
    return false if blocked_support.nil? ? UserBlock.between(enrollment.user_id, [ instructor.id ]).exists? : blocked_support

    true
  end
end
