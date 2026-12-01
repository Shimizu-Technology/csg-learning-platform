module Api
  module V1
    class WorkspaceMembershipsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!
      before_action :set_workspace

      def create
        unless @workspace.community?
          render json: { errors: [ "Cohort workspace membership is managed by cohort enrollments" ] }, status: :unprocessable_entity
          return
        end

        user_ids = Array(params[:user_ids]).map(&:to_i).reject(&:zero?).uniq
        users = if SchoolContext.enabled?
          SchoolRecipients.internal(school: current_school_context, users: user_ids).to_a
        else
          User.where(id: user_ids).to_a
        end

        if users.length != user_ids.length
          render json: { errors: [ "One or more users could not be found" ] }, status: :not_found
          return
        end

        users.each do |user|
          @workspace.workspace_memberships.create_or_find_by!(user: user) do |membership|
            membership.school_id = current_school_context.school_id if SchoolContext.enabled?
            membership.role = :member
          end
        end

        render json: { workspace: workspace_json(@workspace.reload) }, status: :created
      end

      def destroy
        unless @workspace.community?
          render json: { errors: [ "Cohort workspace membership is managed by cohort enrollments" ] }, status: :unprocessable_entity
          return
        end

        membership_scope = SchoolContext.enabled? ? current_school_context.scope(@workspace.workspace_memberships) : @workspace.workspace_memberships
        membership = membership_scope.find_by(user_id: params[:id])
        if membership.nil?
          render json: { errors: [ "Membership not found" ] }, status: :not_found
          return
        end

        membership.destroy!
        render json: { workspace: workspace_json(@workspace.reload) }
      end

      private

      def set_workspace
        scope = SchoolContext.enabled? ? current_school_context.scope(Workspace) : Workspace.legacy_csg
        @workspace = scope.includes(:cohort, workspace_memberships: :user).find(params[:workspace_id])
      end

      def workspace_json(workspace)
        memberships = workspace.workspace_memberships.includes(:user).index_by(&:user_id)
        listed_members = workspace.listed_members(context: current_school_context).to_a
        school_roles = SchoolContext.enabled? ? SchoolRecipients.roles_by_user_id(school: current_school_context, user_ids: listed_members.map(&:id)) : nil

        {
          id: workspace.id,
          name: workspace.name,
          slug: workspace.slug,
          workspace_type: workspace.workspace_type,
          status: workspace.status,
          cohort_id: workspace.cohort_id,
          cohort_name: workspace.cohort&.name,
          description: workspace.description,
          member_count: listed_members.size,
          can_manage: current_school_admin? && workspace.community?,
          members: listed_members.map do |user|
            membership = memberships[user.id]

            {
              id: user.id,
              full_name: user.full_name,
              role: SchoolContext.enabled? ? (school_roles[user.id] || "student") : user.role,
              avatar_url: user.avatar_url,
              handle: user.handle,
              membership_role: membership&.role || "member"
            }.merge(current_school_staff? ? { email: user.email } : {})
          end,
          created_at: workspace.created_at,
          updated_at: workspace.updated_at
        }
      end
    end
  end
end
