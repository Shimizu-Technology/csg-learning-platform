# Keeps the legacy CSG path compatible with accounts from before the backfill
# while honoring existing memberships during a rollback.
module LegacyCsgMembership
  def self.authorize(user)
    return user if SchoolContext.enabled?

    memberships = user.school_memberships.pluck(:school_id, :state, :role)
    return user if memberships.empty?

    _, state, role = memberships.find { |school_id, _, _| school_id == School::CSG_ID }
    return unless state == "active"

    user.legacy_csg_role_ceiling = role
    user
  end

  def self.csg_people(people)
    other_school_only = SchoolMembership.where.not(user_id: csg_memberships.select(:user_id))
    people.where.not(id: other_school_only.select(:user_id))
  end

  def self.roster(people)
    csg_people(people).where.not(id: csg_memberships.where(state: %w[paused revoked]).select(:user_id))
  end

  def self.with_role(people, requested_roles)
    roles = User.roles
    role_type = User.type_for_attribute("role")
    ranks = Array(requested_roles).map { |role| role_type.serialize(role) } & roles.values
    return people.where(role: requested_roles) if ranks.empty?

    ranks.map do |rank|
      role = roles.key(rank)
      lower_roles = roles.select { |_, value| value < rank }.keys
      higher_roles = roles.select { |_, value| value > rank }.keys
      people.where(role: role).where.not(id: csg_memberships.where(role: lower_roles).select(:user_id))
        .or(people.where(role: higher_roles, id: csg_memberships.where(role: role).select(:user_id)))
    end.reduce(&:or)
  end

  def self.role_for(user)
    ceiling = user.csg_membership&.role
    [ user.role, ceiling ].compact.min_by { |role| User.roles.fetch(role) }
  end

  def self.sync!(user)
    return if SchoolContext.enabled?

    membership = user.school_memberships.where(school_id: School::CSG_ID).lock.first
    return unless membership

    # User#after_update runs after the row write and before it releases the
    # lock. Use a separate instance so the callback keeps its original changes.
    persisted = User.uncached { User.find(user.id) }
    membership.role = persisted.role if user.saved_change_to_role?
    if user.saved_change_to_archived_at?
      membership.state = persisted.archived? ? "revoked" : (persisted.invite_pending? ? "pending" : "active")
    elsif membership.pending? && user.saved_change_to_clerk_id? && !persisted.invite_pending? && !persisted.archived?
      membership.state = "active"
    end
    membership.save! if membership.changed?
  end

  def self.csg_memberships = SchoolMembership.where(school_id: School::CSG_ID)
  private_class_method :csg_memberships
end
