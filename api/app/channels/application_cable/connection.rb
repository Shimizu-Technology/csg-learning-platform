module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user

    attr_reader :current_school_context

    def current_school_id
      current_school_context&.school_id
    end

    def connect
      if SchoolContext.enabled?
        user, context = CableToken.consume_with_context(request.params[:token])
        reject_unauthorized_connection unless user && context

        self.current_user = user
        @current_school_context = context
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
  end
end
