# A deploy-time grant from trusted configuration. Request parameters, Clerk
# profile fields, email and both kinds of role are outside the grant.
module PlatformOwner
  def self.granted_to?(user)
    granted_id = ENV["PLATFORM_OWNER_USER_ID"]
    !!(user&.persisted? && !user.archived? && granted_id == user.id.to_s)
  end
end
