# Action Cable authorizes a stream when the subscription starts, and each
# connection keeps the User (and SchoolContext under activation) it loaded at
# connect time. After a change to what a user may receive (role, archive state,
# membership state or cohort assignments), this closes that
# user's open connections. The clients reconnect with a fresh cable token, the
# connection loads fresh authorization, and every channel re-authorizes.
#
# The message travels on the connection's internal pubsub channel, which the
# async adapter delivers within the one production process (see cable.yml).
class CableConnectionReset
  def self.call(user)
    return if user&.id.blank?

    reconnect = !user.archived?
    if reconnect && SchoolContext.enabled?
      reconnect = SchoolMembership.active.joins(:school)
        .where(user_id: user.id, schools: { slug: SchoolContext.active_slugs }).exists?
    end
    ActionCable.server.remote_connections.where(current_user: user).disconnect(reconnect: reconnect)
  rescue StandardError => e
    Rails.logger.warn("CableConnectionReset: disconnect failed user_id=#{user&.id}: #{e.class}: #{e.message}")
  end
end
