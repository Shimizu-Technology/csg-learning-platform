# Platform owners run Hafa Class itself (school provisioning and branding).
# Today that is an admin whose verified email is in OWNER_ADMIN_EMAILS, the
# repository's existing owner list. It never depends on school memberships, so
# a school admin cannot edit school brands. The architecture's separately
# provisioned platform principal replaces this before a second school goes live.
module PlatformOwner
  module_function

  def email?(email)
    normalized = email.to_s.strip.downcase
    return false if normalized.blank?

    ENV.fetch("OWNER_ADMIN_EMAILS", "").split(",").map { |entry| entry.to_s.strip.downcase }.include?(normalized)
  end

  def owner?(user)
    user.is_a?(User) && user.persisted? && user.admin? && email?(user.email)
  end
end
