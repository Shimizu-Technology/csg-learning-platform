module CohortEmails
  class PreviewRecipients
    Recipient = Data.define(:enrollment, :pending)

    def initialize(cohort, context:, now:)
      @cohort = cohort
      @context = context
      @now = now
    end

    def find(user_id)
      return unless user_id.is_a?(Integer) && PhaseBindingValidator.id?(user_id)

      enrollment = enrollments.find_by(user_id: user_id)
      recipient(enrollment) if enrollment
    end

    def find_for_user_ids(user_ids)
      enrollments.where(user_id: user_ids).to_h { |enrollment| [ enrollment.user_id, recipient(enrollment) ] }
    end

    def each
      return enum_for(:each) unless block_given?

      enrollments.order("users.first_name", "users.last_name", "users.id").each do |enrollment|
        yield recipient(enrollment)
      end
    end

    private

    def enrollments
      fields = [ "enrollments.*", "school_memberships.state AS preview_membership_state" ]
      if SchoolMembership.column_names.include?("optional_cohort_email_enabled")
        fields << "school_memberships.optional_cohort_email_enabled AS email_membership_preference"
      end

      Enrollment.for_school(context: @context).active(at: @now)
        .where(cohort_id: @cohort.id, curriculum_id: @cohort.curriculum_id)
        .joins(<<~SQL.squish)
          INNER JOIN school_memberships ON school_memberships.user_id = enrollments.user_id
            AND school_memberships.school_id = enrollments.school_id
        SQL
        .merge(SchoolMembership.student)
        .where(<<~SQL.squish, @now - User::INVITE_LINK_LIFETIME)
          school_memberships.state = 'active' OR (
            school_memberships.state = 'pending'
            AND school_memberships.invitation_sent_at >= school_memberships.updated_at
            AND school_memberships.invitation_sent_at > ?
          )
        SQL
        .eager_load(:user).merge(User.not_archived).where("BTRIM(users.email) <> ''")
        .where.not(user_id: DataDeletionRequest.excluding_from_grade_exports.select(:user_id))
        .select(*fields)
    end

    def recipient(enrollment)
      Recipient.new(enrollment: enrollment, pending: enrollment.preview_membership_state == "pending" || enrollment.user.invite_pending?)
    end
  end
end
