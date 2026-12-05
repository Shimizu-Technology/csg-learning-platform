module CohortEmails
  class PlanningAudience
    def initialize(cohort, users:, memberships:, now:)
      @cohort, @users, @memberships, @now = cohort, users, memberships, now
      @exclude = DataDeletionRequest.excluding_from_grade_exports.where(user_id: users.keys).pluck(:user_id).to_set
    end

    def learner(user_id)
      @learners ||= {}
      return @learners[user_id] if @learners.key?(user_id)

      member = @memberships[user_id]
      @learners[user_id] = if member&.student? && eligible_user?(user_id)
        context = SchoolContext.from_membership(member)
        PreviewRecipients.new(@cohort, context:, now: @now).find(user_id)
      end
    end

    def for_entry(entry, learners, template:)
      rules = entry.fetch("rules")
      return [] unless rules.dig("audience", "students")

      pending = EnrollmentPolicy.pending_allowed?(@cohort, rules, target: entry["target_date"] && Date.iso8601(entry["target_date"]), template:)
      learners.select { |recipient| !recipient.pending || pending }
    end

    def staff(ids)
      SignerResolver.staff_for(@cohort).where(id: ids & @users.keys).pluck(:id).select { |id| eligible_user?(id) }
    end

    private

    def eligible_user?(id)
      user = @users[id]
      user && !user.archived? && user.email.present? && !@exclude.include?(id)
    end
  end
end
