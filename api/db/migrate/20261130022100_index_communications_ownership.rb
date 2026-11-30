class IndexCommunicationsOwnership < ActiveRecord::Migration[8.1]
  def change
    reversible { |direction| direction.up { set_timeouts } }

    # Unique parent keys for composite same-school foreign keys and scoped uniqueness.
    add_index :workspaces, %i[school_id id], unique: true, name: "idx_workspaces_school_id_id"
    add_index :workspaces, %i[school_id cohort_id id], unique: true, name: "idx_workspaces_school_id_cohort_id_id"
    add_index :workspaces, %i[school_id slug], unique: true, where: "school_id IS NOT NULL", name: "idx_workspaces_school_id_slug"

    add_index :channels, %i[school_id id], unique: true, name: "idx_channels_school_id_id"
    add_index :direct_conversations, %i[school_id id], unique: true, name: "idx_direct_conversations_school_id_id"

    add_index :messages, %i[school_id id], unique: true, name: "idx_messages_school_id_id"
    add_index :messages, %i[school_id channel_id id], unique: true, name: "idx_messages_school_id_channel_id_id"
    add_index :messages, %i[school_id direct_conversation_id id], unique: true, name: "idx_messages_school_id_dm_id_id"

    add_index :agent_posting_tokens, %i[school_id id user_id], unique: true, name: "idx_agent_posting_tokens_school_id_id_user_id"

    add_index :announcements, %i[school_id id], unique: true, name: "idx_announcements_school_id_id"
    add_index :announcements, %i[school_id author_id client_request_id], unique: true,
      where: "school_id IS NOT NULL AND client_request_id IS NOT NULL",
      name: "idx_announcements_school_id_author_client_request"

    # Supporting scoped lookup indexes.
    add_index :workspace_memberships, %i[school_id workspace_id], name: "idx_workspace_memberships_school_id_workspace_id"
    add_index :channels, %i[school_id workspace_id], name: "idx_channels_school_id_workspace_id"
    add_index :direct_conversations, %i[school_id workspace_id], name: "idx_direct_conversations_school_id_workspace_id"
    add_index :channel_read_states, %i[school_id channel_id], name: "idx_channel_read_states_school_id_channel_id"
    add_index :direct_conversation_members, %i[school_id direct_conversation_id], name: "idx_dm_members_school_id_conversation_id"
    add_index :message_attachments, %i[school_id message_id], name: "idx_message_attachments_school_id_message_id"
    add_index :message_preferences, %i[school_id user_id], name: "idx_message_preferences_school_id_user_id"
    add_index :message_reactions, %i[school_id message_id], name: "idx_message_reactions_school_id_message_id"
    add_index :announcements, %i[school_id status published_at], name: "idx_announcements_school_id_status_published_at"
    add_index :notifications, %i[school_id user_id read_at created_at], name: "idx_notifications_school_id_user_read_created"
    add_index :agent_posting_tokens, %i[school_id user_id], name: "idx_agent_posting_tokens_school_id_user_id"
    add_index :cable_token_nonces, %i[school_id user_id], name: "idx_cable_token_nonces_school_id_user_id"

    reversible { |direction| direction.down { set_timeouts } }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
