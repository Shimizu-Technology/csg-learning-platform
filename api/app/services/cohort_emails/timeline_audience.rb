module CohortEmails
  class TimelineAudience
    def initialize(cohort, context:, setting:, bindings:, phases:, now:)
      @cohort = cohort
      @setting = setting
      @context = context
      @bindings = bindings
      @phases = phases
      @now = now
    end

    def estimate(rules, pending_allowed:)
      audience = rules.fetch("audience")
      optional = rules["category"] == "optional"
      learners = audience["students"] ? students(rules, pending_allowed:, optional:) : []
      staff_count = audience["staff"] ? staff.count { |member| !optional || member.optional_cohort_email_enabled != false } : 0
      [ { students: learners.count { |recipient| !recipient.pending }, pending_students: learners.count(&:pending), staff: staff_count }, learners ]
    end

    private

    def students(rules, pending_allowed:, optional:)
      candidates = recipients.select do |recipient|
        preference = recipient.enrollment.email_membership_preference
        user = recipient.enrollment.user
        (!recipient.pending || pending_allowed) && (!optional || (preference.nil? ? user.learner_nudges_enabled? : preference))
      end
      filter = rules.dig("audience", "progress_filter")
      return candidates unless filter

      progress = PreviewProgress.new(@bindings, @phases, rules, school_features: school_features, now: @now)
      @projections ||= progress.projections(recipients)
      candidates.select { |recipient| progress.matches?(filter, @projections[recipient.enrollment.id]) }
    end

    def school_features
      @school_features ||= FeatureSwitches.for_setting(@setting, school_id: @cohort.school_id, school_slug: @context.school_slug)
    end

    def recipients
      @recipients ||= PreviewRecipients.new(@cohort, context: @context, now: @now).each.to_a
    end

    def staff
      @staff ||= begin
        assigned = CohortInstructorAssignment.where(school_id: @cohort.school_id, cohort_id: @cohort.id).select(:user_id)
        memberships = @context.memberships.active
        memberships.admin.or(memberships.instructor.where(user_id: assigned))
          .joins(:user).merge(User.not_archived)
          .where.not(user_id: DataDeletionRequest.excluding_from_grade_exports.select(:user_id))
          .where("users.clerk_id IS NULL OR left(users.clerk_id, 8) <> ?", "pending_")
          .where("BTRIM(users.email) <> ''").to_a
      end
    end
  end
end
