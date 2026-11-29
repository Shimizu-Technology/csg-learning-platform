# Mirrors existing CSG memberships while legacy account writes are authoritative.
# The reviewed backfill creates the rows. This writer never creates a membership
# from authentication or changes another school's membership.
module LegacyCsgMembership
  def self.sync!(user)
    return if SchoolContext.enabled?

    membership = user.school_memberships.where(school_id: School::CSG_ID).lock.first
    return unless membership

    membership.role = user.role if user.saved_change_to_role?
    if user.saved_change_to_archived_at?
      membership.state = user.archived? ? "revoked" : (user.invite_pending? ? "pending" : "active")
    elsif membership.pending? && user.saved_change_to_clerk_id? && !user.invite_pending? && !user.archived?
      membership.state = "active"
    end
    membership.save! if membership.changed?
  end
end
