module Api
  module V1
    class MessagePreferencesController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      # PATCH /api/v1/message_preferences
      def update
        target = preference_target
        return if performed?

        unless target.visible_to?(current_user, context: current_school_context)
          render_forbidden("Conversation is not visible")
          return
        end

        preference = current_user.message_preferences.find_or_initialize_by(target: target)
        preference.assign_school_target(school_id: current_school_context.school_id, target: target) if SchoolContext.enabled?
        preference.muted = ActiveModel::Type::Boolean.new.cast(params[:muted])
        preference.save!

        render json: {
          preference: {
            target_type: preference.target_type,
            target_id: preference.target_id,
            muted: preference.muted
          }
        }
      end

      private

      def preference_target
        case params[:target_type].to_s
        when "Channel"
          scope = SchoolContext.enabled? ? current_school_context.scope(Channel) : Channel
          scope.find(params[:target_id])
        when "DirectConversation"
          scope = SchoolContext.enabled? ? current_school_context.scope(DirectConversation) : DirectConversation
          scope.find(params[:target_id])
        else
          render json: { error: "target_type must be Channel or DirectConversation" }, status: :unprocessable_entity
          nil
        end
      end
    end
  end
end
