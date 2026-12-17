module Api
  module V1
    class DirectConversationsController < ApplicationController
      self.school_access = :required

      include MessageWindowing

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :set_conversation, only: [ :show, :mark_read ]

      # GET /api/v1/direct_conversations
      def index
        scope = DirectConversation.visible_for(current_user, context: current_school_context)
        if params[:cohort_id].present?
          cohort_filter = SchoolContext.enabled? ? current_school_context.cohorts.where(id: params[:cohort_id]).select(:id) : params[:cohort_id]
          scope = scope.where(cohort_id: cohort_filter)
          scope = scope.where(cohort_id: StaffCohortScope.new(current_user, context: current_school_context).visible_cohorts.select(:id)) if current_school_staff?
        end
        if params[:student_id].present?
          member_scope = SchoolContext.enabled? ? current_school_context.scope(DirectConversationMember) : DirectConversationMember
          scope = scope.where(id: member_scope.where(user_id: params[:student_id]).select(:direct_conversation_id))
          # The key's owner is in every conversation, so "with yourself" would match someone else's.
          scope = scope.none if agent_token_request? && params[:student_id].to_s == current_user.id.to_s
        end
        conversations = scope
          .includes({ workspace: :cohort }, :cohort, :users)
          .to_a
        member_base = SchoolContext.enabled? ? current_school_context.scope(DirectConversationMember) : DirectConversationMember
        members = member_base.where(direct_conversation_id: conversations.map(&:id), user: current_user)
          .index_by(&:direct_conversation_id)
        unread_counts = unread_counts_for(conversations, members)
        latest_messages = latest_messages_for(conversations)
        muted_ids = muted_target_ids(conversations.map(&:id))
        school_roles = school_roles_for(conversations.flat_map(&:users))

        render json: {
          direct_conversations: conversations.map do |conversation|
            conversation_json(
              conversation,
              member: members[conversation.id],
              unread_count: unread_counts[conversation.id] || 0,
              latest_message: latest_messages[conversation.id],
              muted_ids: muted_ids,
              school_roles: school_roles
            )
          end
        }
      end

      # GET /api/v1/direct_conversations/available_users?workspace_id=1
      def available_users
        workspace = resolved_workspace(allow_create: !MaintenanceMode.enabled?)
        if workspace.nil? && MaintenanceMode.enabled? && conversation_params[:cohort_id].present?
          cohort_scope = SchoolContext.enabled? ? current_school_context.cohorts : Cohort.legacy_csg
          cohort = cohort_scope.find(conversation_params[:cohort_id])
          prospective = Workspace.new(
            cohort: cohort,
            workspace_type: :cohort,
            status: cohort.archived? ? :archived : :active,
            school_id: cohort.school_id
          )
          unless prospective.visible_to?(current_user, context: current_school_context)
            render_forbidden("Workspace is not visible")
            return
          end
          render json: { users: [] }
          return
        end
        unless workspace&.visible_to?(current_user, context: current_school_context)
          render_forbidden("Workspace is not visible")
          return
        end

        users = workspace.messageable_users_for(current_user, context: current_school_context).to_a
        school_roles = school_roles_for(users)

        render json: { users: users.map { |user| user_json(user, school_roles: school_roles) } }
      end

      # GET /api/v1/direct_conversations/:id
      def show
        unless @conversation.visible_to?(current_user, context: current_school_context)
          render_forbidden("Conversation is not visible")
          return
        end

        member_scope = SchoolContext.enabled? ? current_school_context.scope(@conversation.direct_conversation_members) : @conversation.direct_conversation_members
        member = member_scope.find_by!(user: current_user)
        message_scope = (SchoolContext.enabled? ? current_school_context.scope(@conversation.messages) : @conversation.messages).visible
        messages = windowed_messages(message_scope)
        pinned_messages = (SchoolContext.enabled? ? current_school_context.scope(@conversation.messages) : @conversation.messages).pinned_recent.to_a
        read_receipts = read_receipts_for(messages)
        sources = MessageSource.preload(messages + pinned_messages, viewer: current_user, context: current_school_context)
        school_roles = school_roles_for(@conversation.users)

        render json: {
          direct_conversation: conversation_json(
            @conversation,
            member: member,
            unread_count: unread_count_for(@conversation, member),
            latest_message: messages.last,
            school_roles: school_roles
          ),
          messages: messages.map { |message| MessageJson.render(message, current_user: current_user, stream_url: true, read_receipts: read_receipts[message.id], sources: sources, school_roles: school_roles) },
          pinned_messages: pinned_messages.map { |message| MessageJson.render(message, current_user: current_user, stream_url: true, sources: sources, school_roles: school_roles) },
          meta: message_window_meta(message_scope, messages)
        }
      end

      # POST /api/v1/direct_conversations
      def create
        workspace = resolved_workspace

        unless workspace&.visible_to?(current_user, context: current_school_context)
          render_forbidden("Workspace is not visible")
          return
        end

        if Array(conversation_params[:user_ids]).map(&:to_i).reject(&:zero?).uniq.empty?
          render json: { errors: [ "Choose at least one other member" ] }, status: :unprocessable_entity
          return
        end

        users = direct_users_for(workspace, conversation_params[:user_ids])
        if UserBlock.between(current_user.id, users.map(&:id) - [ current_user.id ]).exists?
          render json: { error: "This direct conversation is unavailable because one of its members is blocked" }, status: :forbidden
          return
        end
        return if new_conversation_limited?(workspace, users)

        conversation = DirectConversation.find_or_create_for!(workspace: workspace, users: users, context: current_school_context)
        school_roles = school_roles_for(conversation.users)

        render json: {
          direct_conversation: conversation_json(conversation, member: conversation.direct_conversation_members.find_by(user: current_user), school_roles: school_roles)
        }, status: :created
      end

      # PATCH /api/v1/direct_conversations/:id/read
      def mark_read
        unless @conversation.visible_to?(current_user, context: current_school_context)
          render_forbidden("Conversation is not visible")
          return
        end

        member_scope = SchoolContext.enabled? ? current_school_context.scope(@conversation.direct_conversation_members) : @conversation.direct_conversation_members
        member = member_scope.find_by!(user: current_user)
        conversation_messages = SchoolContext.enabled? ? current_school_context.scope(@conversation.messages) : @conversation.messages
        last_message = latest_messages_for([ @conversation ])[@conversation.id]
        read_through = if params.key?(:message_id)
          conversation_messages.visible.find_by(id: params[:message_id])
        else
          last_message
        end
        if params.key?(:message_id) && !read_through
          render json: { error: "Message is not visible in this conversation" }, status: :unprocessable_entity
          return
        end

        previous_last_read_at = member.last_read_at
        previous_last_read_message_id = member.last_read_message_id
        member.mark_read!(read_through)
        if member.last_read_at
          read_message_ids = MessageReadCursor.through(conversation_messages, member).select(:id)
          notification_scope = SchoolContext.enabled? ? current_school_context.scope(current_user.notifications) : current_user.notifications
          notification_scope.direct_message.where(path: "/messages/dm/#{@conversation.id}", notifiable_type: "Message", notifiable_id: read_message_ids)
            .unread.update_all(read_at: Time.current, updated_at: Time.current)
        end
        if member.last_read_at && [ member.last_read_at, member.last_read_message_id ] != [ previous_last_read_at, previous_last_read_message_id ]
          ReadReceiptBroadcastJob.perform_later(@conversation, current_user.id, previous_last_read_at, member.last_read_at, previous_last_read_message_id, member.last_read_message_id)
        end

        school_roles = school_roles_for(@conversation.users)
        render json: { direct_conversation: conversation_json(@conversation, member: member, unread_count: unread_count_for(@conversation, member), latest_message: last_message, school_roles: school_roles) }
      end

      private

      # Starting a new conversation counts against the sender's hourly limit
      # (NewDirectConversationLimit); reopening an existing one does not.
      def new_conversation_limited?(workspace, users)
        member_key = DirectConversation.member_key_for(users.map(&:id).uniq.sort)
        return false if workspace.direct_conversations.exists?(member_key: member_key)

        staff = SchoolContext.enabled? ? current_school_staff? : current_user.staff?
        retry_after = NewDirectConversationLimit.check(school_id: workspace.school_id, user: current_user, staff: staff)
        return false unless retry_after

        response.set_header("Retry-After", retry_after.to_s)
        response.set_header("Cache-Control", "no-store")
        minutes = (retry_after / 60.0).ceil
        render json: { error: "You've started a lot of new conversations this hour. Try again in #{minutes} #{"minute".pluralize(minutes)}, or continue an existing conversation.", retry_after: retry_after }, status: :too_many_requests
        true
      end

      def set_conversation
        scope = SchoolContext.enabled? ? current_school_context.scope(DirectConversation) : DirectConversation
        @conversation = scope.find(params[:id])
      end

      def conversation_params
        params.permit(:cohort_id, :workspace_id, user_ids: [])
      end

      def direct_users_for(workspace, requested_ids)
        ids = Array(requested_ids).map(&:to_i).reject(&:zero?).uniq
        ids << current_user.id

        allowed_ids = workspace.available_users_for(current_user, context: current_school_context).reorder(nil).pluck(:id)
        allowed_ids << current_user.id
        allowed_ids.uniq!

        unless (ids - allowed_ids).empty?
          raise ActiveRecord::RecordNotFound
        end

        User.where(id: ids).to_a
      end

      def unread_counts_for(conversations, members)
        counts = conversations.index_with { 0 }
        return counts if conversations.empty?

        if SchoolContext.enabled?
          join_sql = ApplicationRecord.sanitize_sql_array([
            "LEFT JOIN direct_conversation_members current_members ON current_members.direct_conversation_id = messages.direct_conversation_id AND current_members.user_id = ? AND current_members.school_id = ?",
            current_user.id, current_school_context.school_id
          ])
          base = current_school_context.scope(Message).visible
        else
          join_sql = ApplicationRecord.sanitize_sql_array([
            "LEFT JOIN direct_conversation_members current_members ON current_members.direct_conversation_id = messages.direct_conversation_id AND current_members.user_id = ?",
            current_user.id
          ])
          base = Message.visible
        end

        base
          .where(direct_conversation_id: conversations.map(&:id))
          .where.not(author_id: current_user.id)
          .joins(join_sql)
          .then { |scope| MessageReadCursor.after_joined(scope, "current_members") }
          .group(:direct_conversation_id)
          .count
          .then { |unread_counts| counts.merge(unread_counts) }
      end

      def unread_count_for(conversation, member)
        messages = (SchoolContext.enabled? ? current_school_context.scope(conversation.messages) : conversation.messages).visible.where.not(author_id: current_user.id)
        messages = MessageReadCursor.after(messages, member)
        messages.count
      end

      def latest_messages_for(conversations)
        return {} if conversations.empty?

        base = SchoolContext.enabled? ? current_school_context.scope(Message) : Message
        base.visible
          .includes(:author, :message_attachments)
          .select("DISTINCT ON (messages.direct_conversation_id) messages.*")
          .where(direct_conversation_id: conversations.map(&:id))
          .order(Arel.sql("messages.direct_conversation_id, messages.created_at DESC, messages.id DESC"))
          .to_a
          .index_by(&:direct_conversation_id)
      end

      def conversation_json(conversation, member: nil, unread_count: 0, latest_message: nil, muted_ids: nil, school_roles: nil)
        muted_flag = if muted_ids
          muted_ids.include?(conversation.id)
        else
          pref_scope = SchoolContext.enabled? ? current_school_context.scope(MessagePreference) : MessagePreference
          pref_scope.exists?(user: current_user, target: conversation, muted: true)
        end
        {
          id: conversation.id,
          workspace_id: conversation.workspace_id,
          workspace_name: conversation.workspace.name,
          workspace_type: conversation.workspace.workspace_type,
          cohort_id: conversation.cohort_id,
          cohort_name: conversation.cohort&.name,
          title: conversation.title_for(current_user),
          status: conversation.status,
          muted: muted_flag,
          unread_count: unread_count,
          last_read_at: member&.last_read_at,
          last_read_message_id: member&.last_read_message_id,
          latest_message: MessageJson.latest(latest_message, current_user: current_user),
          users: conversation.users.map { |user| user_json(user, school_roles: school_roles) },
          created_at: conversation.created_at,
          updated_at: conversation.updated_at
        }
      end

      def read_receipts_for(messages)
        return {} if messages.empty?

        members_scope = @conversation.direct_conversation_members.includes(:user).where.not(last_read_at: nil)
        if SchoolContext.enabled?
          active_ids = SchoolRecipients.internal(school: current_school_context, users: @conversation.users).reorder(nil).select(:id)
          members_scope = current_school_context.scope(members_scope).where(user_id: active_ids)
        end
        members = members_scope.to_a
        messages.to_h do |message|
          readers = members.select { |member| member.user_id != message.author_id && MessageReadCursor.seen?(member, message) }
          [ message.id, {
            count: readers.size,
            users: readers.map { |member| receipt_user_json(member.user) }
          } ]
        end
      end

      def receipt_user_json(user)
        {
          id: user.id,
          full_name: user.full_name,
          avatar_url: user.avatar_url
        }
      end

      def school_roles_for(users)
        return nil unless SchoolContext.enabled?

        SchoolRecipients.roles_by_user_id(school: current_school_context, user_ids: users.map(&:id))
      end

      def user_json(user, school_roles: nil)
        role = SchoolContext.enabled? ? (school_roles&.[](user.id) || "student") : user.role
        if role == "student" && current_school_staff?
          class_zone = LearningCalendar.time_zone(school_id: current_school_context&.school_id)
          zone = SchoolTime.staff_learner_zone(user, staff: current_user, school_zone: class_zone)
        end
        {
          **(zone ? { time_zone: zone } : {}),
          id: user.id,
          full_name: user.full_name,
          role: role,
          avatar_url: user.avatar_url,
          handle: user.handle,
          is_staff: SchoolContext.enabled? ? %w[admin instructor].include?(role) : user.staff?,
          is_admin: SchoolContext.enabled? ? role == "admin" : user.admin?
        }
      end

      def muted_target_ids(conversation_ids)
        return [] if conversation_ids.empty?

        scope = SchoolContext.enabled? ? current_school_context.scope(current_user.message_preferences) : current_user.message_preferences
        scope
          .where(target_type: "DirectConversation", target_id: conversation_ids, muted: true)
          .pluck(:target_id)
      end

      def resolved_workspace(allow_create: true)
        if conversation_params[:workspace_id].present?
          scope = SchoolContext.enabled? ? current_school_context.scope(Workspace) : Workspace.legacy_csg
          scope.find(conversation_params[:workspace_id])
        elsif conversation_params[:cohort_id].present?
          cohort_scope = SchoolContext.enabled? ? current_school_context.cohorts : Cohort.legacy_csg
          cohort = cohort_scope.find(conversation_params[:cohort_id])
          return cohort.workspace unless allow_create

          Workspace.find_or_create_for_cohort!(cohort, context: current_school_context)
        end
      end

      def blocked_relationship_user_ids
        outgoing = current_user.user_blocks.pluck(:blocked_user_id)
        incoming = current_user.blocks_received.pluck(:blocker_id)
        outgoing | incoming
      end
    end
  end
end
