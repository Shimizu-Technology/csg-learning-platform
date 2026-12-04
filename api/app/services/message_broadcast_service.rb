require "set"

class MessageBroadcastService
  class BroadcastFailures < StandardError; end

  class << self
    def created(message, **options, &block)
      broadcast("created", message, **options, &block)
    end

    def updated(message, **options, &block)
      broadcast("updated", message, **options, &block)
    end

    def deleted(message, **options, &block)
      broadcast("deleted", message, **options, &block)
    end

    private

    def broadcast(event, message, skip_user_ids: [], raise_on_failure: false, &block)
      # Per-user delivery is intentional: block state changes the serialized
      # message and must never leak blocked text or attachment URLs through a
      # shared conversation broadcast.
      broadcast_to_recipients(event, message, skip_user_ids:, raise_on_failure:, &block)
    end

    def broadcast_to_recipients(event, message, skip_user_ids:, raise_on_failure:, &block)
      if SchoolContext.enabled?
        school_id = message.school_id
        return if school_id.nil? || message.destination&.school_id != school_id
      end

      failures = []
      skipped_recipients = skip_user_ids.to_set
      shared = build_shared_context(message)
      recipient_scope = SchoolContext.enabled? ? message.destination.recipients(context: nil) : message.destination.recipients

      if SchoolContext.enabled? && shared[:channel]
        workspace = shared[:workspace]
        recipient_scope = recipient_scope.where(id: workspace.school_visible_recipient_users.reorder(nil).select(:id))
        if workspace.cohort?
          paused = SchoolRecipients.internal(school: school_id, roles: %w[student],
            users: Enrollment.with_read_access.where(school_id: school_id, cohort_id: workspace.cohort_id, status: :paused).select(:user_id))
          recipient_scope = recipient_scope.where.not(id: paused.reorder(nil).select(:id))
          if shared[:cohort]&.self_paced?
            active_ids = Enrollment.active.where(school_id: school_id, cohort_id: shared[:cohort].id).select(:user_id)
            inactive_students = SchoolRecipients.internal(school: school_id, roles: %w[student],
              users: SchoolRecipients.school_wide(school: school_id, all_members: true).where.not(id: active_ids))
            recipient_scope = recipient_scope.where.not(id: inactive_students.reorder(nil).select(:id))
          end
        end
      end

      recipient_scope.find_in_batches(batch_size: 500) do |batch|
        recipients = batch.reject { |user| skipped_recipients.include?(user.id) }
        next if recipients.empty?

        batch_context = build_batch_context(message, recipients, shared)
        recipients.each do |user|
          begin
            # The event is sent before its durable recipient checkpoint. This is
            # at-least-once delivery, so consumers must deduplicate retried events.
            payload = payload_for_user(event, message, user, shared:, batch: batch_context)
            if SchoolContext.enabled?
              UserMessagesChannel.broadcast_to_user(user, payload, school_id: shared[:school_id])
            else
              UserMessagesChannel.broadcast_to(user, payload)
            end
          rescue StandardError => e
            log_failure(e, user)
            failures << e
            next
          end
          block&.call(user)
        end
      end
      if raise_on_failure && failures.any?
        count = failures.size
        raise BroadcastFailures, "#{count} recipient broadcast #{count == 1 ? 'failure' : 'failures'}", cause: failures.first
      end
    end

    def log_failure(e, user)
      Rails.logger.warn("MessageBroadcastService: broadcast failed user_id=#{user.id}: #{e.class}: #{e.message}")
    end

    def build_shared_context(message)
      ActiveRecord::Associations::Preloader.new(
        records: [ message ],
        associations: [ :author, :message_attachments, { message_reactions: :user } ]
      ).call
      reply_count = if message.association(:replies).loaded?
        message.replies.count { |reply| reply.deleted_at.nil? }
      else
        replies = message.replies.visible
        replies = replies.where(school_id: message.school_id) if SchoolContext.enabled? && message.school_id.present?
        replies.count
      end

      scoped = SchoolContext.enabled?
      school_id = scoped ? message.school_id : nil

      if message.channel
        channel = message.channel
        workspace = channel.workspace
        cohort = channel.cohort
        school_features = scoped ? FeatureSwitches.for_school_id(school_id) : FeatureSwitches.school
        peer_space_channel = Channel.self_paced_peer_space_enabled?(cohort, school: school_features)
        latest_scope = channel.messages.visible
        latest_scope = latest_scope.where(school_id: school_id) if scoped
        latest_message = latest_scope.includes(:author, :message_attachments).order(created_at: :desc, id: :desc).first

        {
          school_id: school_id,
          reply_count: reply_count,
          channel: channel,
          workspace: workspace,
          cohort: cohort,
          peer_space_channel: peer_space_channel,
          latest_message: latest_message
        }
      else
        conversation = message.direct_conversation
        latest_scope = conversation.messages.visible
        latest_scope = latest_scope.where(school_id: school_id) if scoped
        latest_message = latest_scope.includes(:author, :message_attachments).order(created_at: :desc, id: :desc).first
        {
          school_id: school_id,
          reply_count: reply_count,
          latest_message: latest_message
        }
      end
    end

    def build_batch_context(message, recipients, shared)
      recipient_ids = recipients.map(&:id)
      author_ids = [ message.author_id, shared[:latest_message]&.author_id ].compact.uniq
      blocked_pairs = blocked_pairs_for(author_ids, recipient_ids)
      school_id = shared[:school_id]
      school_roles = if SchoolContext.enabled? && school_id
        dm_user_ids = message.direct_conversation ? message.direct_conversation.users.map(&:id) : []
        SchoolRecipients.roles_by_user_id(school: school_id, user_ids: (recipient_ids + author_ids + dm_user_ids).uniq)
      end

      # Each recipient's source card is decided in their own membership of
      # the message's school, never the sender's (see MessageSource).
      # Attachment URLs and intervention payloads use the same memberships,
      # minus observers.
      memberships = if school_id && (message.source_type || message.message_attachments.any?)
        SchoolMembership.active.where(school_id: school_id, user_id: recipient_ids).includes(:school).index_by(&:user_id)
      end
      membership_contexts = memberships&.transform_values { |membership| SchoolContext.from_membership(membership) }
      recipient_contexts = if membership_contexts && (message.source_type == "Intervention" || message.message_attachments.any?)
        membership_contexts.reject { |user_id, _| memberships[user_id].observer? }
      end
      sources = if membership_contexts && message.source_type
        MessageSource.preload_recipients(message, recipients, contexts: membership_contexts, school: memberships.each_value.first&.school)
      end

      if shared[:channel]
        channel = shared[:channel]
        read_states_scope = ChannelReadState.where(channel_id: channel.id, user_id: recipient_ids)
        read_states_scope = read_states_scope.where(school_id: school_id) if SchoolContext.enabled? && school_id
        muted_scope = MessagePreference.where(user_id: recipient_ids, target: channel, muted: true)
        muted_scope = muted_scope.where(school_id: school_id) if SchoolContext.enabled? && school_id
        context = {
          blocked_pairs: blocked_pairs,
          school_roles: school_roles,
          recipient_contexts: recipient_contexts,
          sources: sources,
          read_states: read_states_scope.index_by(&:user_id),
          muted_user_ids: muted_scope.pluck(:user_id).to_set,
          unread_counts: channel_unread_counts(channel, recipient_ids, school_id: school_id)
        }
        if shared[:peer_space_channel]
          cohort = shared[:cohort]
          enrollments_scope = cohort.enrollments.with_read_access.where(user_id: recipient_ids)
          enrollments_scope = enrollments_scope.where(school_id: school_id) if SchoolContext.enabled? && school_id
          enrollments_by_user = enrollments_scope.index_by(&:user_id)
          enrollments_by_user.each_value { |enrollment| enrollment.association(:cohort).target = cohort }
          assignments_scope = cohort.cohort_instructor_assignments.where(user_id: recipient_ids)
          assignments_scope = assignments_scope.where(school_id: school_id) if SchoolContext.enabled? && school_id
          context[:posting] = {
            now: Time.current,
            enrollments_by_user: enrollments_by_user,
            assigned_instructor_ids: assignments_scope.pluck(:user_id).to_set
          }
        end
        context
      else
        context = { blocked_pairs: blocked_pairs, school_roles: school_roles, recipient_contexts: recipient_contexts, sources: sources }
        if school_id
          conversation = message.direct_conversation
          members = conversation.direct_conversation_members.where(school_id: school_id, user_id: recipient_ids)
          context[:dm_members] = members.index_by(&:user_id)
          context[:dm_muted] = MessagePreference.where(school_id: school_id, user_id: recipient_ids, target: conversation, muted: true).pluck(:user_id).to_set
          context[:dm_unread] = direct_unread_counts(conversation, members)
        end
        context
      end
    end

    def blocked_pairs_for(author_ids, recipient_ids)
      pairs = Set.new
      return pairs if author_ids.empty? || recipient_ids.empty?

      UserBlock.where(blocker_id: author_ids, blocked_user_id: recipient_ids)
        .or(UserBlock.where(blocker_id: recipient_ids, blocked_user_id: author_ids))
        .pluck(:blocker_id, :blocked_user_id)
        .each do |blocker_id, blocked_user_id|
          pairs << [ blocker_id, blocked_user_id ]
          pairs << [ blocked_user_id, blocker_id ]
        end
      pairs
    end

    def channel_unread_counts(channel, recipient_ids, school_id: nil)
      return {} if recipient_ids.empty?

      if SchoolContext.enabled? && school_id
        join_read_states = ApplicationRecord.sanitize_sql_array([
          "LEFT JOIN channel_read_states message_read_states ON message_read_states.channel_id = ? AND message_read_states.user_id = users.id AND message_read_states.school_id = ?",
          channel.id, school_id
        ])
        join_messages = ApplicationRecord.sanitize_sql_array([
          "INNER JOIN messages ON messages.channel_id = ? AND messages.school_id = ? AND messages.deleted_at IS NULL AND messages.author_id <> users.id",
          channel.id, school_id
        ])
      else
        join_read_states = ApplicationRecord.sanitize_sql_array([
          "LEFT JOIN channel_read_states message_read_states ON message_read_states.channel_id = ? AND message_read_states.user_id = users.id",
          channel.id
        ])
        join_messages = ApplicationRecord.sanitize_sql_array([
          "INNER JOIN messages ON messages.channel_id = ? AND messages.deleted_at IS NULL AND messages.author_id <> users.id",
          channel.id
        ])
      end

      User.where(id: recipient_ids)
        .joins(join_read_states)
        .joins(join_messages)
        .then { |scope| MessageReadCursor.after_joined(scope, "message_read_states") }
        .group("users.id")
        .count
    end

    def payload_for_user(event, message, user, shared: nil, batch: nil)
      shared ||= build_shared_context(message)
      batch ||= build_batch_context(message, [ user ], shared)
      blocked_pairs = batch[:blocked_pairs]
      message_blocked = user.id != message.author_id && blocked_pairs.include?([ user.id, message.author_id ])

      recipients_context = batch[:recipient_contexts]
      context = recipients_context ? recipients_context[user.id] : SchoolContext.current
      attachment_urls = {}
      if !message_blocked && recipients_context && context
        attachment_urls = shared[:attachment_urls] ||= MessageJson.scoped_attachment_urls(message, context: context, require_actor: false)
      end

      {
        event: event,
        channel_id: message.channel_id,
        direct_conversation_id: message.direct_conversation_id,
        message: MessageJson.render(
          message,
          current_user: user,
          stream_url: true,
          read_receipts: read_receipts_for(message, user, school_id: shared[:school_id]),
          blocked: message_blocked,
          reply_count: shared[:reply_count],
          school_roles: batch[:school_roles],
          school_id: shared[:school_id],
          context: context,
          preauthorized_attachment_urls: attachment_urls,
          sources: batch[:sources]&.[](user.id)
        ),
        channel: shared[:channel] && channel_json(shared[:channel], user, shared:, batch:),
        direct_conversation: message.direct_conversation && direct_conversation_json(message.direct_conversation, user, shared:, batch:)
      }
    end

    def channel_json(channel, user, shared:, batch:)
      read_state = batch[:read_states][user.id]
      latest_message = shared[:latest_message]
      latest_blocked = latest_message && user.id != latest_message.author_id && batch[:blocked_pairs].include?([ user.id, latest_message.author_id ])

      payload = {
        id: channel.id,
        workspace_id: channel.workspace_id,
        workspace_name: shared[:workspace].name,
        workspace_type: shared[:workspace].workspace_type,
        cohort_id: channel.cohort_id,
        cohort_name: shared[:cohort]&.name,
        name: channel.name,
        description: channel.description,
        visibility: channel.visibility,
        status: channel.status,
        position: channel.position,
        muted: batch[:muted_user_ids].include?(user.id),
        unread_count: batch[:unread_counts].fetch(user.id, 0),
        last_read_at: read_state&.last_read_at,
        last_read_message_id: read_state&.last_read_message_id,
        latest_message: MessageJson.latest(latest_message, current_user: user, blocked: latest_blocked),
        created_at: channel.created_at,
        updated_at: channel.updated_at
      }

      if shared[:peer_space_channel]
        posting = channel_posting_state(channel, user, shared[:workspace], batch[:posting], school_roles: batch[:school_roles], school_id: shared[:school_id])
        payload[:can_post] = posting[:can_post]
        payload[:post_disabled_reason] = posting[:post_disabled_reason]
      end

      payload
    end

    def channel_posting_state(channel, user, workspace, posting_context, school_roles: nil, school_id: nil)
      enrollment = posting_context[:enrollments_by_user][user.id]
      active_enrollment = if enrollment&.status == "active" && (enrollment.access_expires_at.nil? || enrollment.access_expires_at > posting_context[:now])
        enrollment
      end
      visible = channel_visible_for_peer_space_user?(channel, user, workspace, enrollment, active_enrollment, posting_context[:assigned_instructor_ids], school_roles: school_roles)
      user_context = if SchoolContext.enabled? && school_id && school_roles&.key?(user.id)
        SchoolContext.new(user_id: user.id, school_id: school_id, school_slug: "", membership_id: 0, state: "active", role: school_roles[user.id])
      end
      can_post = if SchoolContext.enabled?
        channel.can_post?(user, visible: visible, enrollment: active_enrollment, context: user_context)
      else
        channel.can_post?(user, visible: visible, enrollment: active_enrollment)
      end
      {
        can_post: can_post,
        post_disabled_reason: can_post ? nil : (SchoolContext.enabled? ? channel.post_disabled_reason(user, visible: visible, enrollment: active_enrollment, context: user_context) : channel.post_disabled_reason(user, visible: visible, enrollment: active_enrollment))
      }
    end

    def channel_visible_for_peer_space_user?(channel, user, workspace, read_enrollment, active_enrollment, assigned_instructor_ids, school_roles: nil)
      return false unless user && !user.archived? && workspace.active?

      role = SchoolContext.enabled? ? school_roles&.[](user.id) : user.role
      return false unless role

      if role == "admin"
        true
      elsif role == "instructor"
        assigned_instructor_ids.include?(user.id)
      else
        return false if channel.staff_only?
        return false if read_enrollment&.paused?

        active_enrollment.present?
      end
    end

    def direct_conversation_json(conversation, user, shared:, batch:)
      member_scope = conversation.direct_conversation_members
      member_scope = member_scope.where(school_id: shared[:school_id]) if SchoolContext.enabled? && shared[:school_id]
      member = batch[:dm_members] ? batch[:dm_members][user.id] : member_scope.find_by(user: user)
      latest_message = shared[:latest_message]
      latest_blocked = latest_message && user.id != latest_message.author_id && batch[:blocked_pairs].include?([ user.id, latest_message.author_id ])

      {
        id: conversation.id,
        workspace_id: conversation.workspace_id,
        workspace_name: conversation.workspace.name,
        workspace_type: conversation.workspace.workspace_type,
        cohort_id: conversation.cohort_id,
        cohort_name: conversation.cohort&.name,
        title: conversation.title_for(user),
        status: conversation.status,
        muted: batch[:dm_muted] ? batch[:dm_muted].include?(user.id) : muted?(user, conversation),
        unread_count: batch[:dm_unread] ? batch[:dm_unread].fetch(user.id, 0) : direct_unread_count(conversation, user, member),
        last_read_at: member&.last_read_at,
        last_read_message_id: member&.last_read_message_id,
        latest_message: MessageJson.latest(latest_message, current_user: user, blocked: latest_blocked),
        users: conversation.users.map { |member_user| user_json(member_user, school_roles: batch[:school_roles]) },
        created_at: conversation.created_at,
        updated_at: conversation.updated_at
      }
    end

    def direct_unread_counts(conversation, members)
      conversation.messages.visible.where(school_id: conversation.school_id)
        .joins("INNER JOIN (#{members.to_sql}) current_members ON current_members.user_id <> messages.author_id")
        .then { |scope| MessageReadCursor.after_joined(scope, "current_members") }
        .group("current_members.user_id").count
    end

    def direct_unread_count(conversation, user, member, school_id: nil)
      messages = conversation.messages.visible.where.not(author_id: user.id)
      messages = messages.where(school_id: school_id) if SchoolContext.enabled? && school_id
      messages = MessageReadCursor.after(messages, member)
      messages.count
    end

    def muted?(user, target, school_id: nil)
      scope = MessagePreference.where(user: user, target: target, muted: true)
      scope = scope.where(school_id: school_id) if SchoolContext.enabled? && school_id
      scope.exists?
    end

    def user_json(user, school_roles: nil)
      role = SchoolContext.enabled? ? (school_roles&.[](user.id) || "student") : user.role
      {
        id: user.id,
        full_name: user.full_name,
        role: role,
        avatar_url: user.avatar_url,
        is_staff: %w[admin instructor].include?(role),
        is_admin: role == "admin"
      }
    end

    def read_receipts_for(message, user, school_id: nil)
      return nil unless message.author_id == user.id

      readers =
        if message.channel
          member_ids = (SchoolContext.enabled? ? message.channel.recipients(context: nil) : message.channel.recipients)
            .reorder(nil).where.not(id: message.author_id).select(:id)
          states = ChannelReadState.includes(:user).where(channel: message.channel, user_id: member_ids)
          states = states.where(school_id: school_id) if SchoolContext.enabled? && school_id
          states.to_a
        else
          members = message.direct_conversation.direct_conversation_members.includes(:user).where.not(user_id: message.author_id)
          if SchoolContext.enabled? && school_id
            active_ids = SchoolRecipients.internal(school: school_id, users: message.direct_conversation.users).reorder(nil).select(:id)
            members = members.where(school_id: school_id, user_id: active_ids)
          end
          members.to_a
        end
      readers.select! { |reader| MessageReadCursor.seen?(reader, message) }

      {
        count: readers.size,
        users: readers.map { |reader| receipt_user_json(reader.user) }
      }
    end

    def receipt_user_json(user)
      {
        id: user.id,
        full_name: user.full_name,
        avatar_url: user.avatar_url
      }
    end
  end
end
