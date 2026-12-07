module CohortEmails
  # Whether a certificate_issued trigger still qualifies as an occasion. The
  # trigger stores only an opaque source key, so the certificate is found by
  # matching that key across every configured generation. A revoked or
  # replaced certificate, a learner who left the class and a scrubbed trigger
  # do not qualify. Planning for live certificate email is not enabled yet.
  class CertificateOccasion
    KIND = "certificate_issued".freeze

    def initialize(trigger, key_ring: nil)
      @trigger = trigger
      @key_ring = key_ring || RecipientKey.from_env
    end

    def certificate
      return @certificate if defined?(@certificate)

      @certificate = find_certificate
    end

    # Reads revocation, replacement and enrollment state afresh on every call.
    def eligible?
      found = certificate
      return false unless found && Certificate.active.exists?(id: found.id)

      enrollment = Enrollment.find_by(id: found.enrollment_id)
      return false unless enrollment

      !enrollment.dropped? && !enrollment.paused? && Cohort.where(id: enrollment.cohort_id).where.not(status: :archived).exists? &&
        User.not_archived.exists?(id: enrollment.user_id) &&
        !DataDeletionRequest.excluding_from_grade_exports.exists?(user_id: enrollment.user_id)
    end

    private

    def find_certificate
      return unless @trigger.kind == KIND && !@trigger.scrubbed? && @trigger.recipient_user_id

      candidates = Certificate.joins(:enrollment).includes(:enrollment).where(enrollments: {
        school_id: @trigger.school_id, cohort_id: @trigger.cohort_id, user_id: @trigger.recipient_user_id
      }).order(:id)
      candidates.find do |candidate|
        @key_ring.source_key_all_for(school_id: @trigger.school_id, kind: KIND, raw_id: candidate.id).include?(@trigger.source_key)
      end
    end
  end
end
