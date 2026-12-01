module Api
  module V1
    class WorkspacesController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :set_workspace, only: [ :show, :update ]
      before_action :require_admin!, only: [ :create, :update ]

      def index
        workspaces = Workspace.visible_for(current_user, context: current_school_context).includes(:cohort).ordered.to_a
        member_counts = member_counts_for(workspaces)
        school = SchoolContext.enabled? ? FeatureSwitches.for_setting(current_school_setting) : FeatureSwitches.school
        active_cohort_ids = if current_school_staff?
          nil
        elsif SchoolContext.enabled?
          current_school_context.enrollments_for(current_user).active.pluck(:cohort_id).to_set
        else
          current_user.enrollments.active.pluck(:cohort_id).to_set
        end

        render json: {
          workspaces: workspaces.map do |workspace|
            workspace_json(workspace, member_counts: member_counts, school: school, active_cohort_ids: active_cohort_ids)
          end
        }
      end

      def show
        unless @workspace.visible_to?(current_user, context: current_school_context)
          render_forbidden("Workspace is not visible")
          return
        end

        render json: {
          workspace: workspace_json(@workspace, include_members: true)
        }
      end

      def create
        workspace = Workspace.new(workspace_create_params)
        workspace.school_id = current_school_context.school_id if SchoolContext.enabled?
        workspace.workspace_type = :community
        workspace.status ||= :active

        begin
          create_community_workspace!(workspace)
          render json: { workspace: workspace_json(workspace.reload, include_members: true) }, status: :created
        rescue ActiveRecord::RecordInvalid
          render json: { errors: workspace.errors.full_messages.presence || [ "Workspace could not be created" ] }, status: :unprocessable_entity
        rescue ActiveRecord::RecordNotFound => e
          render json: { errors: [ e.message ] }, status: :not_found
        end
      end

      def update
        unless @workspace.community?
          render json: { errors: [ "Only community workspaces can be edited manually" ] }, status: :unprocessable_entity
          return
        end

        if @workspace.update(workspace_update_params)
          render json: { workspace: workspace_json(@workspace.reload, include_members: true) }
        else
          render json: { errors: @workspace.errors.full_messages }, status: :unprocessable_entity
        end
      end

      private

      def set_workspace
        scope = SchoolContext.enabled? ? current_school_context.scope(Workspace) : Workspace.legacy_csg
        @workspace = scope.includes(:cohort, workspace_memberships: :user).find(params[:id])
      end

      def workspace_create_params
        params.permit(:name, :description, :status).merge(workspace_type: :community)
      end

      def workspace_update_params
        params.permit(:name, :description, :status)
      end

      def workspace_member_ids
        Array(params[:user_ids]).map(&:to_i).reject(&:zero?).uniq - [ current_user.id ]
      end

      def add_members!(workspace, user_ids)
        return if user_ids.empty?

        users = if SchoolContext.enabled?
          SchoolRecipients.internal(school: current_school_context, users: user_ids).to_a
        else
          User.where(id: user_ids).to_a
        end
        if users.length != user_ids.length
          raise ActiveRecord::RecordNotFound, "One or more users could not be found"
        end

        users.each do |user|
          workspace.workspace_memberships.create_or_find_by!(user: user) do |membership|
            membership.school_id = current_school_context.school_id if SchoolContext.enabled?
            membership.role = :member
          end
        end
      end

      def create_community_workspace!(workspace)
        attempts = 0

        begin
          attempts += 1
          workspace.slug = Workspace.build_community_slug(workspace.name, attempt: attempts - 1)

          Workspace.transaction do
            workspace.save!
            workspace.workspace_memberships.create_or_find_by!(user: current_user) do |membership|
              membership.school_id = current_school_context.school_id if SchoolContext.enabled?
              membership.role = :manager
            end
            add_members!(workspace, workspace_member_ids)
            workspace.ensure_default_channels!
          end
        rescue ActiveRecord::RecordInvalid
          if attempts < 3 && workspace.errors.of_kind?(:slug, :taken)
            workspace.errors.delete(:slug)
            retry
          end

          raise
        rescue ActiveRecord::RecordNotUnique
          retry if attempts < 3

          workspace.errors.add(:slug, "has already been taken")
          raise ActiveRecord::RecordInvalid, workspace
        end
      end

      def member_counts_for(workspaces)
        return {} if workspaces.empty?

        counts = {}

        cohort_ids = workspaces.select(&:cohort?).map(&:cohort_id)
        enrollment_scope = if SchoolContext.enabled?
          active_member_ids = current_school_context.memberships.active.select(:user_id)
          Enrollment.for_school(context: current_school_context).active.joins(:user).merge(User.not_archived).where(user_id: active_member_ids)
        else
          Enrollment.active
        end
        enrollment_scope.where(cohort_id: cohort_ids).group(:cohort_id).count.each do |cohort_id, count|
          counts[[ :cohort, cohort_id ]] = count
        end

        community_ids = workspaces.select(&:community?).map(&:id)
        membership_scope = if SchoolContext.enabled?
          active_member_ids = current_school_context.memberships.active.select(:user_id)
          current_school_context.scope(WorkspaceMembership).joins(:user).merge(User.not_archived).where(user_id: active_member_ids)
        else
          WorkspaceMembership
        end
        membership_scope.where(workspace_id: community_ids).group(:workspace_id).count.each do |workspace_id, count|
          counts[[ :community, workspace_id ]] = count
        end

        counts
      end

      def workspace_json(workspace, include_members: false, member_counts: nil, school: nil, active_cohort_ids: nil)
        hide_members = members_hidden_for_user?(workspace, school: school, active_cohort_ids: active_cohort_ids)
        payload = {
          id: workspace.id,
          name: workspace.name,
          slug: workspace.slug,
          workspace_type: workspace.workspace_type,
          status: workspace.status,
          cohort_id: workspace.cohort_id,
          cohort_name: workspace.cohort&.name,
          description: workspace.description,
          member_count: hide_members ? 0 : workspace_member_count(workspace, member_counts),
          can_manage: current_school_admin? && workspace.community?,
          created_at: workspace.created_at,
          updated_at: workspace.updated_at
        }

        if include_members
          memberships = workspace.workspace_memberships.includes(:user).index_by(&:user_id)
          listed_members = hide_members ? [] : workspace.listed_members(context: current_school_context).to_a
          school_roles = SchoolContext.enabled? ? SchoolRecipients.roles_by_user_id(school: current_school_context, user_ids: listed_members.map(&:id)) : nil
          payload[:members] = listed_members.map do |user|
            membership = memberships[user.id]

            {
              id: user.id,
              full_name: user.full_name,
              role: SchoolContext.enabled? ? (school_roles[user.id] || "student") : user.role,
              avatar_url: user.avatar_url,
              handle: user.handle,
              membership_role: membership&.role || (workspace.community? ? "member" : "cohort_member")
            }.merge(current_school_staff? ? { email: user.email } : {})
          end
        end

        payload
      end

      def members_hidden_for_user?(workspace, school: nil, active_cohort_ids: nil)
        return true if workspace.paused_for?(current_user, context: current_school_context)
        return false if current_school_staff?
        return false unless workspace.cohort&.self_paced?
        return true unless Channel.self_paced_peer_space_enabled?(workspace.cohort, school: school)

        if active_cohort_ids
          !active_cohort_ids.include?(workspace.cohort_id)
        elsif SchoolContext.enabled?
          !current_school_context.enrollments_for(current_user).active.exists?(cohort_id: workspace.cohort_id)
        else
          !current_user.enrollments.active.exists?(cohort_id: workspace.cohort_id)
        end
      end

      def workspace_member_count(workspace, member_counts)
        return workspace.listed_members(context: current_school_context).count unless member_counts

        key = workspace.cohort? ? [ :cohort, workspace.cohort_id ] : [ :community, workspace.id ]
        member_counts.fetch(key, 0)
      end
    end
  end
end
