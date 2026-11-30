class CommunityPolicy
  VERSION = "2026-08-17".freeze
  PRIVACY_URL = "#{SchoolBrand.current.app_url}/privacy".freeze
  TERMS_URL = "#{SchoolBrand.current.app_url}/terms".freeze
  DELETION_URL = "#{SchoolBrand.current.app_url}/account-deletion".freeze

  class << self
    def version_for(context = SchoolContext.current)
      return VERSION unless SchoolContext.enabled?

      policy_record_for(context)&.version || VERSION
    end

    def accepted?(user, context: SchoolContext.current)
      return false unless user
      unless SchoolContext.enabled?
        return user.community_terms_accepted_at.present? && user.community_terms_version == VERSION
      end
      return false unless context&.for_user?(user)

      acceptance_for(user, context: context).present?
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

      return false unless context&.for_user?(user)
      expected_version = version_for(context)
      return false unless version == expected_version

      now = Time.current
      CommunityPolicyAcceptance.transaction(requires_new: true) do
        receipt = CommunityPolicyAcceptance.find_or_initialize_by(
          school_id: context.school_id,
          user_id: user.id,
          version: expected_version
        )
        receipt.accepted_at ||= now
        receipt.save!
      end
      true
    rescue ActiveRecord::RecordNotUnique
      true
    end

    def as_json(user, context: SchoolContext.current)
      unless SchoolContext.enabled?
        return {
          version: VERSION,
          accepted: accepted?(user),
          accepted_at: user.community_terms_accepted_at,
          privacy_url: PRIVACY_URL,
          terms_url: TERMS_URL,
          deletion_url: DELETION_URL
        }
      end

      policy = policy_record_for(context)
      version = policy&.version || VERSION
      receipt = context&.for_user?(user) ? acceptance_for(user, context: context, version: version) : nil
      {
        version: version,
        accepted: receipt.present?,
        accepted_at: receipt&.accepted_at,
        privacy_url: policy&.privacy_url.presence || PRIVACY_URL,
        terms_url: policy&.terms_url.presence || TERMS_URL,
        deletion_url: policy&.deletion_url.presence || DELETION_URL
      }
    end

    private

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
