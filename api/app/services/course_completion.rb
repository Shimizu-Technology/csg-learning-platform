class CourseCompletion
  class Unavailable < StandardError; end

  def self.enabled?(enrollment, features: nil)
    (features || FeatureSwitches.for(cohort: enrollment.cohort))["certificates"] == true
  end

  # Whether issuing a certificate for this enrollment would record a cohort email trigger: the
  # school captures triggers and the cohort issues certificates. Learner writes prelock only then.
  # Certificates need the cohort's own opt-in, read first from the loaded cohort, so a cohort
  # without certificates costs no query. Otherwise this reads the school's request-cached
  # settings. Recording rechecks the switch uncached under the locks.
  def self.certificate_trigger_possible?(enrollment)
    return false unless SchoolContext.enabled? && enrollment.school_id
    return false unless enrollment.cohort&.settings&.dig("features", "certificates") == true

    if SchoolContext.current&.school_id == enrollment.school_id
      features = FeatureSwitches.for(cohort: enrollment.cohort)
      features[CohortEmails::Gate::SWITCH] == true && features["certificates"] == true
    else
      CohortEmails::TriggerRecorder.capture_enabled?(enrollment.school_id) && enabled?(enrollment)
    end
  end

  # `locked: true` is for a caller that already holds this enrollment's row lock in the current
  # transaction; locking here after it would invert the order. `prelocked:` says whether that
  # caller also took the User and Cohort locks with_completion_locks takes, first and in that
  # order (batch grading, or a guarded learning write that was prelocked). Only then is a
  # certificate trigger recorded. Without a prelock, issuance is unchanged and records no trigger.
  # A locked caller's enrollment is re-read first (`reread: false` skips it, as batch grading
  # always has), so the cohort's certificate opt-in and its submission windows are read fresh.
  def self.evaluate!(enrollment, actor: nil, locked: false, prelocked: false, reread: true)
    return unless enrollment && enabled?(enrollment)

    evaluate = lambda do
      return if enrollment.dropped? || enrollment.paused? || !enabled?(enrollment)
      return unless LearnerProgress.new(enrollment).course_completed?

      mark_completed!(enrollment)
      # Only an explicit staff action can replace a revoked certificate.
      issue!(enrollment, actor: actor, record_trigger: !locked || prelocked) unless enrollment.certificates.exists?
    end
    return with_completion_locks(enrollment, actor: actor) { evaluate.call } unless locked

    reread_locked!(enrollment) if reread
    evaluate.call
  end

  def self.reissue!(enrollment, actor:, reason:)
    with_completion_locks(enrollment, actor: actor) do
      active = enrollment.certificates.active.first
      unless active || enabled?(enrollment)
        raise Unavailable, "Certificates are disabled for this course"
      end
      if enrollment.dropped? || enrollment.paused?
        raise Unavailable, "Resume this enrollment before issuing a certificate"
      end

      if enrollment.completed_at.present? || LearnerProgress.new(enrollment).course_completed?
        mark_completed!(enrollment)
      end
      active&.update!(revoked_at: Time.current, revoked_by: actor, revocation_reason: reason)
      issue!(enrollment, actor: actor, reason: reason, holder_name: active&.holder_name || enrollment.certificates.order(id: :desc).first&.holder_name,
        record_trigger: true)
    end
  end

  # Revocation records no trigger, so it needs no Cohort lock. A revoked certificate's
  # cohort email trigger stays, and fails eligibility (CohortEmails::CertificateOccasion).
  def self.revoke!(enrollment, actor:, reason:)
    with_completion_locks(enrollment, actor: actor, cohort: false) do
      active = enrollment.certificates.active.first
      raise Unavailable, "There is no active certificate to revoke" unless active

      active.update!(revoked_at: Time.current, revoked_by: actor, revocation_reason: reason)
      active
    end
  end

  # Only opted-in or already credentialed learners get these keys.
  def self.learner_summary(enrollment, progress: nil, features: nil)
    certificate = enrollment.active_certificate
    return {} unless certificate || enabled?(enrollment, features: features)

    completed = enrollment.completed_at.present?
    handed_in = completed || (progress || LearnerProgress.new(enrollment)).all_required_work_handed_in?
    {
      course_completion: {
        enrollment_id: enrollment.id,
        all_work_handed_in: handed_in,
        course_completed: completed,
        certificate: certificate&.verification_json,
        next_step: completed ? CohortNextStep.for(enrollment.cohort) : nil
      }
    }
  end

  def self.staff_summary(enrollment)
    active = enrollment.active_certificate
    enabled = enabled?(enrollment)
    return {} unless active || enabled

    latest = active || enrollment.certificates.order(id: :desc).first
    {
      course_certificate: {
        certificate: latest&.verification_json,
        can_issue: !enrollment.dropped? && !enrollment.paused?,
        course_completed: enrollment.completed_at.present?
      }
    }
  end

  # Canonical order for certificate writes: the learner and actor Users FOR SHARE (a certificate
  # references its actor and a cohort email trigger its learner), the Cohort FOR SHARE, then the
  # Enrollment FOR NO KEY UPDATE. A deletion that locks either User first can never wait on us
  # while we wait on that User's key.
  def self.with_completion_locks(enrollment, actor:, cohort: true)
    Enrollment.transaction do
      user_id, cohort_id = enrollment.user_id, enrollment.cohort_id
      User.where(id: [ user_id, actor&.id ].compact.uniq).order(:id).lock("FOR SHARE").load
      Cohort.where(id: cohort_id).lock("FOR SHARE").load if cohort
      enrollment.lock!("FOR NO KEY UPDATE")
      unless enrollment.user_id == user_id && enrollment.cohort_id == cohort_id
        raise Unavailable, "This enrollment changed. Reload and try again."
      end

      yield
    end
  end

  # The caller holds this row's lock, so a plain reload reads what the former lock-and-reload here did,
  # including the associations it clears. Like lock!, it refuses to discard unsaved edits.
  def self.reread_locked!(enrollment)
    if enrollment.has_changes_to_save?
      raise ActiveRecord::ActiveRecordError, "Save the enrollment before evaluating course completion"
    end

    enrollment.reload
  end

  def self.mark_completed!(enrollment)
    enrollment.update!(completed_at: Time.current) unless enrollment.completed_at
  end

  def self.issue!(enrollment, actor:, record_trigger:, reason: nil, holder_name: nil)
    cohort = enrollment.cohort
    name = Certificate.normalize_value_for(:holder_name, holder_name || enrollment.user.full_name)
    # Legacy accounts can lack a name or use an email in their name fields.
    # Never copy an address into a public snapshot.
    name = "Learner" if name.blank? || name.include?("@")
    school = School.find_by(id: enrollment.school_id) if SchoolContext.enabled? && enrollment.school_id
    certificate = enrollment.certificates.create!(
      code: Certificate.generate_code,
      holder_name: name.first(120),
      course_title: cohort.public_title.presence || cohort.curriculum.name,
      issuer_name: SchoolBranding.for_school(school).name,
      wording_version: Certificate::WORDING_VERSION,
      issued_at: Time.current,
      issued_by: actor,
      issuance_reason: reason
    )
    record_certificate_trigger!(enrollment, certificate, cohort) if record_trigger
    certificate
  end

  # Inside the caller's transaction and locks. A school with cohort email off writes nothing.
  def self.record_certificate_trigger!(enrollment, certificate, cohort)
    return unless CohortEmails::TriggerRecorder.capture_enabled?(cohort.school_id)

    CohortEmails::TriggerRecorder.record_certificate_issued!(certificate:, enrollment:, cohort:, user: enrollment.user)
  end

  private_class_method :with_completion_locks, :reread_locked!, :mark_completed!, :issue!, :record_certificate_trigger!
end
