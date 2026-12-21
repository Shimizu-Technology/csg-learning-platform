class CommunityPolicy
  class NotConfigured < StandardError; end

  VERSION = "2026-08-17".freeze
  PRIVACY_URL = "#{SchoolBrand.current.app_url}/privacy".freeze
  TERMS_URL = "#{SchoolBrand.current.app_url}/terms".freeze
  DELETION_URL = "#{SchoolBrand.current.app_url}/account-deletion".freeze
  NOT_CONFIGURED_MESSAGE = "Community policy is not configured for this school".freeze

  class << self
    def configured?(context = SchoolContext.current)
      return true unless SchoolContext.enabled?

      school_id = SchoolRecipients.school_id_for(context)
      return false unless school_id
      return true if school_id == School::CSG_ID

      policy_record_for(context)&.configured? == true
    end

    def version_for(context = SchoolContext.current)
      return VERSION unless SchoolContext.enabled?

      ensure_configured!(context)
      policy_record_for(context)&.version.presence || VERSION
    end

    def accepted?(user, context: SchoolContext.current)
      return false unless user
      return legacy_accepted?(user) unless SchoolContext.enabled?
      return false unless context&.for_user?(user)
      return false unless configured?(context)

      expected_version = version_for(context)
      return true if acceptance_for(user, context: context, version: expected_version).present?

      csg_legacy_carry_forward?(user, context: context, version: expected_version)
    end

    def accept!(user, version:, context: SchoolContext.current)
      unless SchoolContext.enabled?
        return false unless version == VERSION

        user.update!(
          community_terms_version: VERSION,
          community_terms_accepted_at: Time.current
        )
        return true
      end

      ensure_configured!(context)
      return false unless context&.for_user?(user)

      expected_version = version_for(context)
      return false unless version == expected_version

      now = Time.current
      user.with_lock do
        receipt = CommunityPolicyAcceptance.find_or_create_by!(
          school_id: context.school_id,
          user_id: user.id,
          version: expected_version
        ) { |acceptance| acceptance.accepted_at = now }
        if csg_context?(context) && version == VERSION && !legacy_accepted?(user)
          user.update!(community_terms_version: VERSION, community_terms_accepted_at: receipt.accepted_at)
        end
      end
      true
    end

    def as_json(user, context: SchoolContext.current)
      unless SchoolContext.enabled?
        return {
          version: VERSION,
          accepted: legacy_accepted?(user),
          accepted_at: user.community_terms_accepted_at,
          privacy_url: PRIVACY_URL,
          terms_url: TERMS_URL,
          deletion_url: DELETION_URL
        }
      end

      ensure_configured!(context)
      policy = policy_record_for(context)
      if csg_context?(context)
        version = policy&.version.presence || VERSION
        receipt = context&.for_user?(user) ? acceptance_for(user, context: context, version: version) : nil
        legacy = receipt.nil? && csg_legacy_carry_forward?(user, context: context, version: version)
        csg_json(policy, version, receipt&.accepted_at || (legacy ? user.community_terms_accepted_at : nil))
      else
        version = policy.version
        receipt = context&.for_user?(user) ? acceptance_for(user, context: context, version: version) : nil
        {
          version: version,
          accepted: receipt.present?,
          accepted_at: receipt&.accepted_at,
          privacy_url: policy.privacy_url,
          terms_url: policy.terms_url,
          deletion_url: policy.deletion_url
        }
      end
    end

    def checkout_json(user)
      policy = policy_record_for(School::CSG_ID)
      version = policy&.version.presence || VERSION
      receipt = CheckoutGuidelineReceipt.find_by(user: user, version: version)
      csg_json(policy, version, receipt&.accepted_at)
    end

    private

    def csg_json(policy, version, accepted_at)
      {
        version: version, accepted: accepted_at.present?, accepted_at: accepted_at,
        privacy_url: policy&.privacy_url.presence || PRIVACY_URL,
        terms_url: policy&.terms_url.presence || TERMS_URL,
        deletion_url: policy&.deletion_url.presence || DELETION_URL
      }
    end

    def ensure_configured!(context)
      raise NotConfigured, NOT_CONFIGURED_MESSAGE unless configured?(context)
    end

    def csg_context?(context)
      SchoolRecipients.school_id_for(context) == School::CSG_ID
    end

    def legacy_accepted?(user)
      user.present? && user.community_terms_accepted_at.present? && user.community_terms_version == VERSION
    end

    def csg_legacy_carry_forward?(user, context:, version:)
      csg_context?(context) && version == VERSION && legacy_accepted?(user)
    end

    def policy_record_for(context)
      school_id = SchoolRecipients.school_id_for(context)
      return nil unless school_id

      SchoolCommunityPolicy.find_by(school_id: school_id)
    end

    def acceptance_for(user, context:, version: version_for(context))
      return nil unless context&.for_user?(user)

      CommunityPolicyAcceptance.find_by(
        school_id: context.school_id,
        user_id: user.id,
        version: version
      )
    end
  end
end
