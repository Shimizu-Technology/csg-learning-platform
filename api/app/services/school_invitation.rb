# Contract for the school-bound delivery producer. The token grants only
# redemption by the already verified account named on the pending membership.
module SchoolInvitation
  HEADER = "X-School-Invite".freeze
  PURPOSE = "school-membership-invite".freeze

  def self.issue(membership)
    raise ArgumentError, "Membership must be pending" unless membership.pending?

    if membership.observer? && !SchoolContext.active_slugs.include?(membership.school.slug)
      raise ArgumentError, "Observer invitations require an active school"
    end

    verifier.generate([ membership.id, membership.updated_at.utc.iso8601(6) ],
      purpose: PURPOSE, expires_in: User::INVITE_LINK_LIFETIME)
  end

  def self.redeem!(user:, selector:, token:, active_slugs:)
    raise SchoolContext::Denied unless selector && active_slugs.include?(selector)

    grant = verifier.verified(token, purpose: PURPOSE)
    raise SchoolContext::Denied unless grant

    membership_id, revision = grant
    membership = user.school_memberships.joins(:school).find_by(id: membership_id, schools: { slug: selector })
    raise SchoolContext::Denied unless membership

    membership.with_lock do
      return if membership.active?

      unless membership.pending? && membership.updated_at.utc.iso8601(6) == revision
        raise SchoolContext::Denied
      end

      SchoolAuditLedger.redeeming(user) { membership.active! }
    end
  end

  def self.verifier
    Rails.application.message_verifier(PURPOSE)
  end
  private_class_method :verifier
end
