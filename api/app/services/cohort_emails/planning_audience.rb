module CohortEmails
  class PlanningAudience
    def initialize(cohort, users:, memberships:, now:)
      @cohort, @users, @memberships, @now = cohort, users, memberships, now
      @exclude = DataDeletionRequest.excluding_from_grade_exports.where(user_id: users.keys).pluck(:user_id).to_set
    end

    def learner(user_id)
      (@learners ||= learners_by_user_id)[user_id]
    end

    def membership(user_id)
      @memberships[user_id]
    end

    def awaiting_invitation?(user_id)
      member = @memberships[user_id]
      return false unless member&.student? && member.pending? && eligible_user?(user_id)

      sent_at = member.current_invitation_sent_at
      !sent_at || sent_at <= @now - User::INVITE_LINK_LIFETIME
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

    def learners_by_user_id
      candidates = @memberships.values.select { |member| member.student? && eligible_user?(member.user_id) }
      return {} if candidates.empty?

      context = SchoolContext.from_membership(candidates.first)
      PreviewRecipients.new(@cohort, context:, now: @now).find_for_user_ids(candidates.map(&:user_id)).select do |id, recipient|
        !recipient.pending || @memberships.fetch(id).pending?
      end
    end

    def eligible_user?(id)
      user = @users[id]
      user && !user.archived? && user.email.present? && !@exclude.include?(id)
    end
  end
end
