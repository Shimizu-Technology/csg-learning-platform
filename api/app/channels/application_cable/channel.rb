module ApplicationCable
  class Channel < ActionCable::Channel::Base
    private

    # Re-verifies the user and their active school membership from the database
    # on every subscribe and inbound action (e.g., typing). Returns nil when the
    # connection's school context is missing, revoked, paused, or disabled.
    def fresh_school_context
      return nil unless SchoolContext.enabled?

      context = connection.current_school_context
      return nil unless context

      user = User.find_by(id: current_user.id)
      return nil if user.nil? || user.archived?

      resolved = SchoolContext.resolve(user: user, selector: context.school_slug)
      resolved if resolved&.school_id == context.school_id
    rescue SchoolContext::Denied
      nil
    end

    def close_unauthorized_connection!
      connection.close(reason: ActionCable::INTERNAL[:disconnect_reasons][:unauthorized], reconnect: false)
    end
  end
end
