class CalendarSubscriptionAccess
  FEATURE = "calendar_subscriptions".freeze

  attr_reader :context, :school

  # require_feature: false finds a holder whose school has paused the feature,
  # so they can still revoke their own link. Feeds always require the feature.
  def self.find(user_id:, school_id:, cohort_id: nil, subscription: nil, enrollment_versions: nil, require_feature: true)
    membership = SchoolMembership.active.joins(:school, :user).merge(User.not_archived)
      .where(user_id: user_id, school_id: school_id, schools: { slug: SchoolContext.active_slugs })
      .where.not(user_id: DataDeletionRequest.excluding_from_grade_exports.select(:user_id))
    if require_feature
      membership = membership.where(school_id: SchoolSetting.where("features -> ? = 'true'::jsonb", FEATURE).select(:school_id))
    end
    membership = cohort_id ? staff_memberships(membership, cohort_id, school_id) : membership.student
    if subscription
      active_link = CalendarSubscription.active.where(id: subscription.id, school_id: school_id, cohort_id: cohort_id)
      membership = membership.where(user_id: active_link.select(:user_id))
    end
    if enrollment_versions
      # Check all projected enrollments in the same statement as the token,
      # account, school flag and membership, using the current expiry instant.
      entitled = Enrollment.where(user_id: user_id, school_id: school_id).with_read_access
        .where([ :id, :status, :curriculum_id, :updated_at ] => enrollment_versions).select("COUNT(*)")
      membership = membership.where(Arel::Nodes::Grouping.new(entitled.arel).eq(enrollment_versions.size))
    end
    member = membership.eager_load(:school).first
    new(member) if member
  end

  def self.staff_memberships(memberships, cohort_id, school_id)
    cohort_school = Cohort.where(id: cohort_id, school_id: school_id).select(:school_id)
    in_cohort_school = memberships.where(school_id: cohort_school)
    assigned = CohortInstructorAssignment.where(cohort_id: cohort_id, school_id: school_id).select(:user_id)
    in_cohort_school.admin.or(in_cohort_school.instructor.where(user_id: assigned))
  end
  private_class_method :staff_memberships

  def initialize(membership)
    @context = SchoolContext.from_membership(membership)
    @school = membership.school
  end

  def enrollments
    Enrollment.for_school(context: context).where(user_id: context.user_id).with_read_access
  end
end
