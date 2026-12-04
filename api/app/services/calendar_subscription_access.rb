class CalendarSubscriptionAccess
  FEATURE = "calendar_subscriptions".freeze

  attr_reader :context, :school

  def self.find(user_id:, school_id:, subscription: nil, enrollment_versions: nil)
    membership = SchoolMembership.active.student.joins(:school, :user).merge(User.not_archived)
      .where(user_id: user_id, school_id: school_id, schools: { slug: SchoolContext.active_slugs })
      .where.not(user_id: DataDeletionRequest.excluding_from_grade_exports.select(:user_id))
      .where(school_id: SchoolSetting.where("features -> ? = 'true'::jsonb", FEATURE).select(:school_id))
    if subscription
      membership = membership.where(user_id: CalendarSubscription.active.learner.where(id: subscription.id).select(:user_id))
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

  def initialize(membership)
    @context = SchoolContext.from_membership(membership)
    @school = membership.school
  end

  def enrollments
    Enrollment.for_school(context: context).where(user_id: context.user_id).with_read_access
  end
end
