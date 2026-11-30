module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user

    attr_reader :current_school_context

    def current_school_id
      current_school_context&.school_id
    end

    def connect
      if SchoolContext.enabled?
        requested_selector = request.params[:school].presence || request.headers[SchoolContext::SELECTOR_HEADER].presence
        user, context = CableToken.consume_with_context(request.params[:token], expected_selector: requested_selector)
        reject_unauthorized_connection unless user && context

        self.current_user = user
        @current_school_context = context
        CableConnectionReset.switch_school(user, school_id: context.school_id)
      else
        self.current_user = verified_user
      end
    end

    private

    def verified_user
      user = CableToken.consume(request.params[:token])
      # A token issued just before the account was archived must not connect.
      return user if user && !user.archived? && LegacyCsgMembership.authorize(user)

      reject_unauthorized_connection
    end

    def subscribe_to_internal_channel
      super
      return unless SchoolContext.enabled? && current_user && current_school_context

      channel = CableConnectionReset.school_session_channel(current_user.id)
      callback = ->(message) { process_school_session_message(decode(message)) }
      @_internal_subscriptions ||= []
      @_internal_subscriptions << [ channel, callback ]
      server.event_loop.post { pubsub.subscribe(channel, callback) }
    end

    def process_school_session_message(message)
      return unless message.is_a?(Hash) && message["type"] == "school_switch"
      return if message["active_school_id"] == current_school_id

      close(reason: ActionCable::INTERNAL[:disconnect_reasons][:remote], reconnect: false)
    rescue StandardError => e
      logger.error("ApplicationCable::Connection school_switch failed: #{e.class}: #{e.message}")
      close(reason: ActionCable::INTERNAL[:disconnect_reasons][:remote], reconnect: false)
    end
  end
end
