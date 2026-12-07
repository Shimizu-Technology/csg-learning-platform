# Staff writes are serialized per school. Recheck the acting membership before
# mutations and keep global account fields outside this writer.
class SchoolDirectory
  class InvalidChange < StandardError; end
  class RoleConflict < StandardError; end
  class ObserverRoleConflict < StandardError; end

  def initialize(context, school: nil, platform_owner: nil)
    @context = context
    @school = school
    @platform_owner = platform_owner
  end

  # Invite and inactive membership rows carry only school-local information.
  # An active row cannot expose an archived platform account's profile.
  def self.visible_memberships
    SchoolMembership.where("users.archived_at IS NULL OR school_memberships.state <> ?", "active")
  end

  def people(roles: SchoolMembership::ROLES, states: %w[active pending])
    memberships = @context.memberships.where(role: roles, state: states).merge(self.class.visible_memberships)
    User.joins(:school_memberships).merge(memberships)
      .select("users.*", "school_memberships.role AS school_role", "school_memberships.state AS school_state",
        "school_memberships.updated_at AS school_membership_updated_at",
        "CASE WHEN school_memberships.state = 'pending' AND school_memberships.invitation_sent_at >= school_memberships.updated_at
          THEN school_memberships.invitation_sent_at END AS school_invitation_sent_at",
        "(school_memberships.state = 'pending' AND school_memberships.invitation_dispatch->>'suppressed_at' IS NOT NULL) AS school_invitation_suppressed")
  end

  def invite(email:, role:, first_name: nil, last_name: nil)
    email = email.to_s.strip.downcase
    role = role.to_s
    with_inviter(role) do |school_id, actor_id|
      raise InvalidChange, "Role is not included in the list" unless SchoolMembership::ROLES.include?(role)

      user = User.where("LOWER(email) = ?", email).first ||
        User.create_or_find_by!(email: email) do |account|
          account.clerk_id = "pending_#{SecureRandom.uuid}"
          account.first_name = first_name
          account.last_name = last_name
        end
      user.lock!
      invite_locked_user!(school_id, actor_id, user, role)
    end
  end

  # Called inside the school enrollment transaction, before the cohort lock.
  def learners_for_enrollment(rows, dispatch_only:)
    with_admin do
      emails = rows.pluck(:email).uniq.sort
      users_by_email = User.where("LOWER(BTRIM(email)) IN (?)", emails).order(:id).to_a.group_by { |user| user.email.strip.downcase }
      raise ActiveRecord::RecordNotFound if users_by_email.values.any? { |users| users.size > 1 }

      user_ids = users_by_email.transform_values { |users| users.first.id }
      rows.each do |row|
        email, id = row.values_at(:email, :user_id)
        next if id.nil? || user_ids[email]&.to_s == id.to_s

        raise ActiveRecord::RecordNotFound
      end
      missing = emails - user_ids.keys
      raise ActiveRecord::RecordNotFound if dispatch_only && missing.any?

      first_rows = rows.reverse.index_by { |row| row.fetch(:email) }
      missing.each do |email|
        user_ids[email] = insert_pending_learner(first_rows.fetch(email))
      end
      locked_users = User.where(id: [ *user_ids.values, @context.user_id ]).order(:id).lock.index_by(&:id)
      raise SchoolContext::Denied if locked_users.fetch(@context.user_id).archived?

      memberships = @context.memberships.where(user_id: user_ids.values).order(:id).lock.index_by(&:user_id)
      rows.each do |row|
        next unless dispatch_only || row[:user_id]

        user = locked_users[user_ids.fetch(row.fetch(:email))]
        raise ActiveRecord::RecordNotFound unless user && enrollable_member?(user, memberships[user.id], dispatch_only:)
      end
      rows.map do |row|
        user = locked_users[user_ids.fetch(row.fetch(:email))]
        raise ActiveRecord::RecordNotFound unless user

        membership = memberships[user.id]
        next user if enrollable_member?(user, membership, dispatch_only:)

        memberships[user.id] = invite_locked_user!(@context.school_id, @context.user_id, user, "student")
        raise ActiveRecord::RecordNotFound unless memberships[user.id].active? || memberships[user.id].pending?

        user
      end
    end
  end

  def update(user_id, role:)
    change(user_id) do |membership|
      preserve_admin!(membership) unless role == "admin"
      unless membership.role == role
        ensure_observer_eligible!(membership) if role == "observer"
        losing_calendar_scope = membership.student? || (membership.admin? && role != "admin")
        membership.update!(role: role, updated_at: next_revision(membership))
        if losing_calendar_scope || membership.observer? || membership.student?
          CalendarSubscription.revoke_for_school!(user_id: membership.user_id, school_id: membership.school_id)
        end
        CohortEmails::DeletionHandler.revoke_authority!(membership.user_id, school_id: membership.school_id)
      end
    end
  end

  def revoke(user_id)
    change(user_id) do |membership|
      raise InvalidChange, "You cannot archive yourself" if membership.user_id == @context.user_id

      preserve_admin!(membership)
      unless membership.revoked?
        LegacyCsgMembership.supersede_invite!(membership.user, school_id: membership.school_id)
        membership.update!(state: :revoked, updated_at: next_revision(membership), invitation_dispatch: nil)
      end
      CalendarSubscription.revoke_for_school!(user_id: membership.user_id, school_id: membership.school_id)
      CohortEmails::DeletionHandler.revoke_authority!(membership.user_id, school_id: membership.school_id, scrub: true)
    end
  end

  def restore(user_id)
    change(user_id) do |membership|
      # A revoked invite must be redeemed again. Restoration alone cannot
      # restore access or revive any earlier invitation token.
      if membership.revoked?
        LegacyCsgMembership.supersede_invite!(membership.user, school_id: membership.school_id)
        membership.update!(state: :pending, updated_at: next_revision(membership), invitation_dispatch: nil)
      end
    end
  end

  private

  def with_inviter(role)
    return with_admin { yield @context.school_id, @context.user_id } if @context

    unless role == "observer" && @school && PlatformOwner.granted_to?(@platform_owner)
      raise SchoolContext::Denied
    end

    # NO KEY UPDATE serializes school writers without blocking the KEY SHARE
    # locks that foreign-key inserts (memberships, ledger rows) take.
    @school.with_lock("FOR NO KEY UPDATE") do
      raise SchoolContext::Denied unless SchoolContext.active_slugs.include?(@school.slug)

      yield @school.id, @platform_owner.id
    end
  end

  def insert_pending_learner(row)
    email = row.fetch(:email)
    raise ActiveRecord::RecordNotFound unless email.match?(URI::MailTo::EMAIL_REGEXP)

    # Scoped invitations do not run the legacy CSG account-create callback.
    # Insert in email order before taking existing User locks.
    result = User.insert({ email:, clerk_id: "pending_#{SecureRandom.uuid}", role: :student,
      first_name: row[:first_name], last_name: row[:last_name] }, unique_by: :index_users_on_email, returning: %w[id])
    return result.rows.sole.sole if result.any?

    User.uncached { User.find_by!("LOWER(BTRIM(email)) = ?", email).id }
  end

  def enrollable_member?(user, membership, dispatch_only:)
    return false unless membership&.student?

    membership.pending? ? (!user.archived? || dispatch_only) : (membership.active? && !user.archived?)
  end

  def invite_locked_user!(school_id, actor_id, user, role)
    if user.archived?
      Rails.logger.info("[SchoolDirectory] invitation requested for archived account user_id=#{user.id} school_id=#{school_id} actor_id=#{actor_id}")
    end

    membership = SchoolMembership.where(school_id: school_id).find_or_initialize_by(user: user)
    ensure_observer_eligible!(membership) if role == "observer" && !membership.observer?
    if membership.new_record?
      membership.update!(role: role, state: :pending)
    elsif membership.revoked? || (user.archived? && membership.active?)
      LegacyCsgMembership.supersede_invite!(user, school_id: school_id)
      membership.update!(role: role, state: :pending, updated_at: next_revision(membership), invitation_dispatch: nil)
    elsif membership.role != role
      raise RoleConflict, "This school membership already exists. Change its role explicitly in Team."
    end
    membership
  end

  def ensure_observer_eligible!(membership)
    scope = { school_id: membership.school_id, user_id: membership.user_id }
    return unless Enrollment.where(scope).exists?(status: %i[active paused]) || CohortInstructorAssignment.exists?(scope)

    raise ObserverRoleConflict, "End active enrollments and remove instructor assignments before changing this membership to observer."
  end

  def change(user_id)
    with_admin do
      membership = @context.memberships.find_by!(user_id: user_id)
      membership.user.lock!
      membership.lock!
      yield membership
      membership
    end
  end

  def with_admin
    School.find(@context.school_id).with_lock("FOR NO KEY UPDATE") do
      actor = @context.memberships.active.admin.joins(:user).merge(User.not_archived)
      raise SchoolContext::Denied unless actor.exists?(id: @context.membership_id, user_id: @context.user_id)

      yield
    end
  end

  def next_revision(membership)
    [ Time.current, membership.updated_at + Rational(1, 1_000_000) ].max
  end

  def preserve_admin!(membership)
    return unless membership.active? && membership.admin? && !membership.user.archived?
    return if @context.memberships.active.admin.joins(:user).merge(User.not_archived).where.not(id: membership.id).exists?

    raise InvalidChange, "Cannot remove the last active school admin"
  end
end
