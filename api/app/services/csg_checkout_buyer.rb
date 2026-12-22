# Checkout never selects a school on the buyer's behalf. A nil context
# means no CSG membership and grants no school permissions.
class CsgCheckoutBuyer
  HELP = "This account can’t buy a course. Contact CSG support for help."

  def self.context!(user, lock: false)
    user.lock! if lock
    memberships = user.school_memberships
    memberships = memberships.lock if lock
    membership = memberships.find_by(school_id: School::CSG_ID)
    unless SchoolContext.active_slugs.include?(School::CSG_SLUG) && School.csg && !user.archived? &&
        (!membership || (membership.active? && membership.student?))
      code = membership&.observer? ? "observer_read_only" : "checkout_unavailable"
      raise SchoolContext::Denied.new(HELP, code: code)
    end

    SchoolContext.from_membership(membership) if membership
  end

  # Records the acceptance and returns the buyer's guideline status for the school context it was
  # saved under, or nil when the version is out of date.
  def self.accept!(user, version)
    unless SchoolContext.enabled?
      return CommunityPolicy.accept!(user, version: version) ? CommunityPolicy.as_json(user) : nil
    end

    User.transaction do
      context = context!(user, lock: true)
      if context
        next CommunityPolicy.accept!(user, version: version, context: context) ? CommunityPolicy.as_json(user, context: context) : nil
      end
      next nil unless version == CommunityPolicy.version_for(School::CSG_ID)

      CheckoutGuidelineReceipt.find_or_create_by!(user: user, version: version) { |row| row.accepted_at = Time.current }
      CommunityPolicy.checkout_json(user)
    end
  end
end
