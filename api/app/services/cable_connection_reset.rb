# Action Cable authorizes a stream when the subscription starts, and each
# connection keeps the User (and SchoolContext under activation) it loaded at
# connect time. After a change to what a user may receive (role, archive state,
# membership state, cohort assignments, or school switch), this closes that
# user's open connections. The clients reconnect with a fresh cable token, the
# connection loads fresh authorization, and every channel re-authorizes.
#
# The message travels on the connection's internal pubsub channel, which the
# async adapter delivers within the one production process (see cable.yml).
class CableConnectionReset
  def self.school_session_channel(user_id)
    "action_cable:school_session:#{user_id}"
  end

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

  # Disconnects any open connections for `user` bound to a school other than
  # `school_id` when the client switches schools under activation.
  def self.switch_school(user, school_id:)
    return unless SchoolContext.enabled? && user&.id.present? && school_id.present?

    ActionCable.server.broadcast(
      school_session_channel(user.id),
      { type: "school_switch", active_school_id: school_id }
    )
  rescue StandardError => e
    Rails.logger.warn("CableConnectionReset: school switch disconnect failed user_id=#{user&.id}: #{e.class}: #{e.message}")
  end
end
