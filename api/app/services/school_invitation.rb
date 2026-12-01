# Contract for the school-bound delivery producer. The token grants only
# redemption by the already verified account named on the pending membership.
module SchoolInvitation
  HEADER = "X-School-Invite".freeze
  PURPOSE = "school-membership-invite".freeze

  def self.issue(membership, issued_at: Time.current)
    raise ArgumentError, "Membership must be pending" unless membership.pending?

    if membership.observer? && !SchoolContext.active_slugs.include?(membership.school.slug)
      raise ArgumentError, "Observer invitations require an active school"
    end

    verifier.generate([ membership.id, membership.updated_at.utc.iso8601(6) ],
      purpose: PURPOSE, expires_at: issued_at + User::INVITE_LINK_LIFETIME)
  end

  def self.redeem!(user:, selector:, token:, active_slugs:)
    reject! unless selector && active_slugs.include?(selector)

    grant = verifier.verified(token, purpose: PURPOSE)
    reject! unless grant

    membership_id, revision = grant
    membership = user.school_memberships.joins(:school).find_by(id: membership_id, schools: { slug: selector })
    reject! unless membership

    membership.with_lock do
      unless membership.pending? && membership.updated_at.utc.iso8601(6) == revision
        reject!
      end

      SchoolAuditLedger.redeeming(user) do
        membership.update!(state: :active, invitation_dispatch: nil, updated_at: [ Time.current, membership.updated_at ].max)
      end
    end
  end

  def self.reject!
    raise SchoolContext::Denied.new(
      "This invitation is invalid, has expired, or has already been used. Sign in with the invited email or ask your school for a new link.",
      code: "school_invite_invalid"
    )
  end

  def self.verifier
    Rails.application.message_verifier(PURPOSE)
  end
  private_class_method :reject!, :verifier
end
