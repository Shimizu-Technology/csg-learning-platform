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

    # Learners are counted with the copy today's progress would choose, so a
    # turned-off variant's group and its optional preference both apply.
    # Releases are judged on the send date `on` when it is still ahead.
    # Staff never receive copy chosen by learner progress.
    def estimate(rules, pending_allowed:, on: nil)
      audience = rules.fetch("audience")
      optional = rules["category"] == "optional"
      learners = audience["students"] ? students(rules, pending_allowed:, on:) : []
      # Staff never receive copy chosen by learner progress or per-learner event triggers.
      staff_count = if audience["staff"] && !AudienceEvaluator.progress_rules?(rules) && !PlanningEntries.event_trigger?(rules)
        staff.count { |member| !optional || member.optional_cohort_email_enabled != false }
      else
        0
      end
      [ { students: learners.count { |recipient| !recipient.pending }, pending_students: learners.count(&:pending), staff: staff_count }, learners ]
    end

    private

    def students(rules, pending_allowed:, on:)
      candidates = recipients.select { |recipient| !recipient.pending || pending_allowed }
      evaluator = if AudienceEvaluator.progress_rules?(rules)
        progress = PreviewProgress.new(@bindings, @phases, rules, school_features: school_features, now: @now)
        @projections ||= progress.projections(recipients)
        AudienceEvaluator.new(rules, progress)
      end
      candidates.select do |recipient|
        copy = rules
        if evaluator
          choice = evaluator.choose(@projections[recipient.enrollment.id], on:)
          next false unless AudienceEvaluator.sends?(choice)

          copy = choice || rules
        end
        copy["category"] != "optional" || opted_in?(recipient)
      end
    end

    def opted_in?(recipient)
      preference = recipient.enrollment.email_membership_preference
      preference.nil? ? recipient.enrollment.user.learner_nudges_enabled? : preference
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
