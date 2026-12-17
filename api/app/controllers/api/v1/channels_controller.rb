module Api
  module V1
    class ChannelsController < ApplicationController
      self.school_access = :required

      include MessageWindowing

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :set_channel, only: [ :show, :update, :destroy, :mark_read ]
      before_action :require_staff!, only: [ :create, :update, :destroy ]
      before_action :authorize_channel_teacher!, only: [ :update, :destroy ]

      # GET /api/v1/channels
      def index
        channels = Channel.visible_for(current_user, context: current_school_context).includes({ workspace: :cohort }, :cohort).ordered.to_a
        read_state_scope = SchoolContext.enabled? ? current_school_context.scope(current_user.channel_read_states) : current_user.channel_read_states
        read_states = read_state_scope.where(channel_id: channels.map(&:id)).index_by(&:channel_id)
        unread_counts = unread_counts_for(channels)
        latest_messages = latest_messages_for(channels)
        muted_ids = muted_target_ids("Channel", channels.map(&:id))
        school = SchoolContext.enabled? ? FeatureSwitches.for_setting(current_school_setting) : FeatureSwitches.school
        student_viewer = SchoolContext.enabled? ? current_school_context.student? : current_user.student?
        has_peer_space = student_viewer && channels.any? { |channel| Channel.self_paced_peer_space_enabled?(channel.cohort, school: school) }
        active_enrollments = if has_peer_space
          enrollment_scope = SchoolContext.enabled? ? current_school_context.enrollments_for(current_user) : current_user.enrollments
          enrollment_scope.active.includes(:cohort).index_by(&:cohort_id)
        else
          {}
        end

        render json: {
          channels: channels.map do |channel|
            channel_json(
              channel,
              read_states[channel.id],
              unread_counts[channel.id] || 0,
              latest_messages[channel.id],
              muted_ids: muted_ids,
              visible: true,
              enrollment: has_peer_space ? active_enrollments[channel.cohort_id] : :unloaded,
              school: school
            )
          end
        }
      end

      # GET /api/v1/channels/:id
      def show
        unless @channel.visible_to?(current_user, context: current_school_context)
          render_forbidden("Channel is not visible")
          return
        end

        message_scope = (SchoolContext.enabled? ? current_school_context.scope(@channel.messages) : @channel.messages).visible
        messages = windowed_messages(message_scope)
        pinned_messages = (SchoolContext.enabled? ? current_school_context.scope(@channel.messages) : @channel.messages).pinned_recent.to_a
        read_state_scope = SchoolContext.enabled? ? current_school_context.scope(current_user.channel_read_states) : current_user.channel_read_states
        read_state = read_state_scope.find_by(channel: @channel)
        read_receipts = read_receipts_for(messages)

        channel = channel_json(@channel, read_state, unread_count_for(@channel, read_state), messages.last, visible: true)
        # Class chat settings can open or close a channel to students without changing its visibility.
        if agent_token_request?
          channel[:learners_can_access] = @channel.learners_can_access?(school_features: FeatureSwitches.for_school_id(current_school_context.school_id))
        end

        render json: {
          channel: channel,
          messages: messages.map { |message| message_json(message, read_receipts: read_receipts[message.id]) },
          pinned_messages: pinned_messages.map { |message| message_json(message) },
          meta: message_window_meta(message_scope, messages)
        }
      end

      # POST /api/v1/channels
      def create
        workspace = workspace_for_mutation!
        return unless workspace

        channel = workspace.channels.new(channel_params.except(:cohort_id, :workspace_id))
        channel.cohort_id = workspace.cohort_id

        if channel.save
          render json: { channel: channel_json(channel, nil, 0, nil) }, status: :created
        else
          render json: { errors: channel.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # PATCH /api/v1/channels/:id
      def update
        if @channel.update(channel_params.except(:cohort_id, :workspace_id))
          render json: { channel: channel_json(@channel, nil, 0, nil) }
        else
          render json: { errors: @channel.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # DELETE /api/v1/channels/:id
      def destroy
        @channel.update!(status: :archived)
        render json: { channel: channel_json(@channel, nil, 0, nil) }
      end

      # PATCH /api/v1/channels/:id/read
      def mark_read
        unless @channel.visible_to?(current_user, context: current_school_context)
          render_forbidden("Channel is not visible")
          return
        end

        channel_messages = SchoolContext.enabled? ? current_school_context.scope(@channel.messages) : @channel.messages
        last_message = channel_messages.visible.order(created_at: :desc, id: :desc).first
        read_through = if params.key?(:message_id)
          channel_messages.visible.find_by(id: params[:message_id])
        else
          last_message
        end
        if params.key?(:message_id) && !read_through
          render json: { error: "Message is not visible in this channel" }, status: :unprocessable_entity
          return
        end

        read_state = find_or_create_read_state(@channel)
        previous_last_read_at = read_state.last_read_at
        previous_last_read_message_id = read_state.last_read_message_id
        read_state.mark_read!(read_through)
        if read_state.last_read_at
          read_message_ids = MessageReadCursor.through(channel_messages, read_state).select(:id)
          notification_scope = SchoolContext.enabled? ? current_school_context.scope(current_user.notifications) : current_user.notifications
          notification_scope.message.where(path: "/messages/#{@channel.id}", notifiable_type: "Message", notifiable_id: read_message_ids)
            .unread.update_all(read_at: Time.current, updated_at: Time.current)
        end
        if read_state.last_read_at && [ read_state.last_read_at, read_state.last_read_message_id ] != [ previous_last_read_at, previous_last_read_message_id ]
          ReadReceiptBroadcastJob.perform_later(@channel, current_user.id, previous_last_read_at, read_state.last_read_at, previous_last_read_message_id, read_state.last_read_message_id)
        end

        render json: { channel: channel_json(@channel, read_state, unread_count_for(@channel, read_state), last_message, visible: true) }
      end

      private

      def authorize_channel_teacher!
        return if @channel.workspace.channels_manageable_by?(current_user, context: current_school_context)

        render_forbidden("Cannot manage this channel")
      end

      def set_channel
        scope = SchoolContext.enabled? ? current_school_context.scope(Channel) : Channel
        @channel = scope.includes(workspace: :cohort).find(params[:id])
      end

      def channel_params
        params.permit(:cohort_id, :workspace_id, :name, :description, :visibility, :status, :position)
      end

      def unread_counts_for(channels)
        counts = channels.index_with { 0 }
        return counts if channels.empty?

        if SchoolContext.enabled?
          join_sql = ApplicationRecord.sanitize_sql_array([
            "LEFT JOIN channel_read_states message_read_states ON message_read_states.channel_id = messages.channel_id AND message_read_states.user_id = ? AND message_read_states.school_id = ?",
            current_user.id, current_school_context.school_id
          ])
          base = current_school_context.scope(Message).visible
        else
          join_sql = ApplicationRecord.sanitize_sql_array([
            "LEFT JOIN channel_read_states message_read_states ON message_read_states.channel_id = messages.channel_id AND message_read_states.user_id = ?",
            current_user.id
          ])
          base = Message.visible
        end

        base
          .where(channel_id: channels.map(&:id))
          .where.not(author_id: current_user.id)
          .joins(join_sql)
          .then { |scope| MessageReadCursor.after_joined(scope, "message_read_states") }
          .group(:channel_id)
          .count
          .then { |unread_counts| counts.merge(unread_counts) }
      end

      def unread_count_for(channel, read_state)
        messages = (SchoolContext.enabled? ? current_school_context.scope(channel.messages) : channel.messages).visible
        messages = messages.where.not(author_id: current_user.id)
        messages = MessageReadCursor.after(messages, read_state)
        messages.count
      end

      def latest_messages_for(channels)
        base = SchoolContext.enabled? ? current_school_context.scope(Message) : Message
        base.visible
          .includes(:author, :message_attachments)
          .select("DISTINCT ON (messages.channel_id) messages.*")
          .where(channel_id: channels.map(&:id))
          .order(Arel.sql("messages.channel_id, messages.created_at DESC, messages.id DESC"))
          .to_a
          .index_by(&:channel_id)
      end

      def channel_json(channel, read_state = nil, unread_count = 0, latest_message = nil, muted_ids: nil, visible: nil, enrollment: :unloaded, school: nil)
        payload = {
          id: channel.id,
          workspace_id: channel.workspace_id,
          workspace_name: channel.workspace.name,
          workspace_type: channel.workspace.workspace_type,
          cohort_id: channel.cohort_id,
          cohort_name: channel.cohort&.name,
          name: channel.name,
          description: channel.description,
          visibility: channel.visibility,
          status: channel.status,
          position: channel.position,
          muted: muted_ids ? muted_ids.include?(channel.id) : muted?(channel),
          unread_count: unread_count,
          last_read_at: read_state&.last_read_at,
          last_read_message_id: read_state&.last_read_message_id,
          latest_message: MessageJson.latest(latest_message, current_user: current_user),
          created_at: channel.created_at,
          updated_at: channel.updated_at
        }
        if Channel.self_paced_peer_space_enabled?(channel.cohort, school: school)
          can_post = channel.can_post?(current_user, visible: visible, enrollment: enrollment, context: current_school_context)
          payload[:can_post] = can_post
          payload[:post_disabled_reason] = can_post ? nil : channel.post_disabled_reason(current_user, visible: visible, enrollment: enrollment, context: current_school_context)
        end
        payload
      end

      def muted?(target)
        scope = SchoolContext.enabled? ? current_school_context.scope(MessagePreference) : MessagePreference
        scope.exists?(user: current_user, target: target, muted: true)
      end

      def muted_target_ids(target_type, target_ids)
        return [] if target_ids.empty?

        scope = SchoolContext.enabled? ? current_school_context.scope(current_user.message_preferences) : current_user.message_preferences
        scope
          .where(target_type: target_type, target_id: target_ids, muted: true)
          .pluck(:target_id)
      end

      def find_or_create_read_state(channel)
        current_user.channel_read_states.find_or_create_by!(channel: channel) do |state|
          state.school_id = current_school_context.school_id if SchoolContext.enabled?
        end
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        current_user.channel_read_states.find_by!(channel: channel)
      end

      def workspace_for_mutation!
        if channel_params[:workspace_id].present?
          workspace_scope = SchoolContext.enabled? ? current_school_context.scope(Workspace) : Workspace.legacy_csg
          workspace = workspace_scope.find(channel_params[:workspace_id])
          return workspace if workspace.channels_manageable_by?(current_user, context: current_school_context)

          render_forbidden("Workspace is not visible")
          return nil
        end

        cohort_scope = SchoolContext.enabled? ? current_school_context.cohorts : Cohort.legacy_csg
        cohort = cohort_scope.find(channel_params[:cohort_id])
        return nil unless require_cohort_access!(cohort, teacher: true)
        Workspace.find_or_create_for_cohort!(cohort, context: current_school_context)
      end

      def read_receipts_for(messages)
        return {} if messages.empty?

        member_ids = @channel.recipients(context: current_school_context).reorder(nil).pluck(:id)
        states_scope = SchoolContext.enabled? ? current_school_context.scope(ChannelReadState) : ChannelReadState
        states = states_scope.includes(:user)
          .where(channel: @channel, user_id: member_ids)
          .where.not(last_read_at: nil)
          .to_a

        messages.to_h do |message|
          readers = states.select { |state| state.user_id != message.author_id && MessageReadCursor.seen?(state, message) }
          [ message.id, {
            count: readers.size,
            users: readers.map { |state| receipt_user_json(state.user) }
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

      def message_json(message, read_receipts: nil)
        MessageJson.render(message, current_user: current_user, stream_url: true, read_receipts: read_receipts)
      end
    end
  end
end
