module Api
  module V1
    # A block is the blocker's own safety preference about another person and
    # applies everywhere they could meet, in every school. Listing and lifting
    # your blocks is account-level. Adding one is school-scoped: you can only
    # find and block someone you can see in the selected school.
    class UserBlocksController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      def index
        blocks = current_user.user_blocks.includes(:blocked_user).recent_first
        render json: { blocked_users: blocks.map { |block| block_json(block) } }
      end

      def create
        blocked_user = User.not_archived.find(params[:blocked_user_id])
        unless visible_to_current_user?(blocked_user)
          # Activated, someone outside the school looks the same as no one.
          raise ActiveRecord::RecordNotFound if SchoolContext.enabled?

          render_forbidden("User is not visible")
          return
        end

        block = current_user.user_blocks.create_or_find_by!(blocked_user: blocked_user)
        render json: { blocked_user: block_json(block) }, status: :created
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      def destroy
        block = current_user.user_blocks.find_by!(blocked_user_id: params[:blocked_user_id])
        block.destroy!
        head :no_content
      end

      private

      def account_only_action? = action_name != "create"

      def visible_to_current_user?(user)
        if SchoolContext.enabled?
          return SchoolRecipients.eligible?(user: user, school: current_school_context) if current_school_staff?
        elsif current_user.staff?
          return true
        end

        Workspace.visible_for(current_user).any? do |workspace|
          workspace.recipient_users.reorder(nil).exists?(id: user.id)
        end
      end

      def block_json(block)
        {
          id: block.blocked_user_id,
          full_name: block.blocked_user.full_name,
          avatar_url: block.blocked_user.avatar_url,
          blocked_at: block.created_at
        }
      end
    end
  end
end
