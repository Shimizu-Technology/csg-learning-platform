# Keeps the legacy CSG path compatible with accounts from before the backfill
# while honoring existing memberships during a rollback.
module LegacyCsgMembership
  def self.authorize(user, accepting_invite: false)
    return user if SchoolContext.enabled?

    scope = user.school_memberships
    scope = scope.lock if accepting_invite
    memberships = scope.pluck(:school_id, :state, :role)
    return user if memberships.empty?

    _, state, role = memberships.find { |school_id, _, _| school_id == School::CSG_ID }
    return unless state == "active" || (accepting_invite && state == "pending" && user.invite_pending?)

    return if role == "observer"

    user.legacy_csg_role_ceiling = role
    user
  end

  # Called while attaching the first verified Clerk subject under the user lock.
  # School-bound delivery tracks attempts on the membership; only legacy delivery
  # records an attempt on the user. A placeholder alone grants no school access.
  def self.accept_existing_invite!(user)
    return unless user.invite_pending? && user.invite_delivery_status.in?(%w[queued sent])

    membership = csg_memberships.pending.where.not(role: :observer).lock.find_by(user_id: user.id, role: user.role, invitation_sent_at: nil, invitation_dispatch: nil)
    membership&.active!
  end

  # The caller holds the user lock before changing the CSG membership.
  def self.supersede_invite!(user, school_id:)
    return unless school_id == School::CSG_ID && user.invite_pending?
    return if user.invite_delivery_status == "not_sent"

    user.update_columns(invite_delivery_status: "not_sent", invite_sent_at: nil, invite_last_error: nil)
  end

  def self.csg_people(people)
    # An invite into CSG is not evidence of legacy CSG access for a shared
    # account. A live legacy invite still carries its local Clerk placeholder.
    legacy_members = csg_memberships.where.not(role: :observer).joins(:user)
      .where("school_memberships.state <> ? OR (users.archived_at IS NULL AND LEFT(users.clerk_id, 8) = ?)", "pending", "pending_")
    outside_csg = SchoolMembership.where.not(user_id: legacy_members.select(:user_id))
    people.where.not(id: outside_csg.select(:user_id))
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
    ceiling = "student" if ceiling == "observer"
    [ user.role, ceiling ].compact.min_by { |role| User.roles.fetch(role) }
  end

  def self.staff_recipients(people, roles: %i[instructor admin])
    return people.where(role: roles) if SchoolContext.enabled?

    with_role(people.where.not(id: csg_memberships.where.not(state: :active).or(csg_memberships.observer).select(:user_id)), roles)
  end

  def self.cohort_staff_recipients(cohort)
    people = User.not_archived
    admins = staff_recipients(people, roles: :admin)
    return admins unless cohort

    instructors = people.where(id: cohort.cohort_instructor_assignments.select(:user_id))
    admins.or(assigned_staff_recipients(instructors))
  end

  def self.assigned_staff_recipients(people)
    return people if SchoolContext.enabled?

    # Before backfill an assignment alone was enough for delivery. Once a
    # membership exists, the assignment must still belong to eligible staff.
    membership_ids = csg_memberships.select(:user_id)
    people.where.not(id: membership_ids).or(staff_recipients(people.where(id: membership_ids)))
  end
  private_class_method :assigned_staff_recipients

  def self.create_after_backfill!(user)
    return if SchoolContext.enabled? || !backfilled?

    user.school_memberships.create!(school_id: School::CSG_ID, role: user.role, state: account_state(user))
  end

  def self.backfilled?
    cache = SchoolContext::Request.legacy_csg_cache
    return csg_memberships.exists? unless cache

    # Batch enrollment uses one rollout snapshot even as its writes clear
    # Active Record's SQL query cache.
    cache.fetch(:backfilled) { cache[:backfilled] = csg_memberships.exists? }
  end

  # Called inside the legacy add transaction. An explicit re-add restores
  # membership access even when the platform account was never archived.
  def self.restore!(user)
    persisted = User.uncached { User.lock.find(user.id) }
    membership = csg_memberships.lock.find_by(user_id: user.id)
    return unless membership&.revoked? || membership&.paused?

    state = account_state(persisted)
    return if membership.state == state

    membership.update!(state: state)
  end

  def self.sync!(user, explicit_role: false)
    return if SchoolContext.enabled?

    membership = user.school_memberships.where(school_id: School::CSG_ID).lock.first
    return unless membership

    # User#after_update runs after the row write and before it releases the
    # lock. Use a separate instance so the callback keeps its original changes.
    persisted = User.uncached { User.find(user.id) }
    membership.role = persisted.role if explicit_role || user.saved_change_to_role?
    if user.saved_change_to_archived_at?
      membership.state = account_state(persisted)
    elsif membership.pending? && user.saved_change_to_clerk_id? && !persisted.invite_pending? && !persisted.archived?
      membership.state = "active"
    end
    membership.save! if membership.changed?
  end

  def self.account_state(user)
    return "revoked" if user.archived?

    user.invite_pending? ? "pending" : "active"
  end
  def self.csg_memberships = SchoolMembership.where(school_id: School::CSG_ID)
  private_class_method :account_state, :backfilled?, :csg_memberships
end
