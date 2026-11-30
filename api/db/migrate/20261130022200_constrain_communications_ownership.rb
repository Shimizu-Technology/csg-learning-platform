class ConstrainCommunicationsOwnership < ActiveRecord::Migration[8.1]
  def change
    reversible do |direction|
      direction.up { apply_constraints(:add) }
      direction.down { apply_constraints(:remove) }
    end
  end

  private

  def apply_constraints(operation)
    @operation = operation
    set_timeouts

    # Workspaces and memberships
    foreign_key :workspaces, :schools, validate: false, name: "fk_workspaces_school"
    school_edge :workspaces, :cohort, :cohorts
    school_edge :workspace_memberships, :workspace, :workspaces
    member_edge :workspace_memberships, :user

    # Channels and read states
    school_edge :channels, :workspace, :workspaces
    school_edge :channels, :cohort, :cohorts
    foreign_key :channels, :workspaces,
      column: %i[school_id cohort_id workspace_id], primary_key: %i[school_id cohort_id id],
      name: "fk_channels_workspace_cohort_school", validate: false
    school_edge :channel_read_states, :channel, :channels
    member_edge :channel_read_states, :user

    # Direct conversations and members
    foreign_key :direct_conversations, :workspaces,
      column: %i[school_id workspace_id], primary_key: %i[school_id id],
      name: "fk_dms_workspace_school", validate: false
    foreign_key :direct_conversations, :cohorts,
      column: %i[school_id cohort_id], primary_key: %i[school_id id],
      name: "fk_dms_cohort_school", validate: false
    foreign_key :direct_conversations, :workspaces,
      column: %i[school_id cohort_id workspace_id], primary_key: %i[school_id cohort_id id],
      name: "fk_dms_workspace_cohort_school", validate: false
    foreign_key :direct_conversation_members, :direct_conversations,
      column: %i[school_id direct_conversation_id], primary_key: %i[school_id id],
      name: "fk_dm_members_conversation_school", validate: false
    foreign_key :direct_conversation_members, :school_memberships,
      column: %i[school_id user_id], primary_key: %i[school_id user_id],
      name: "fk_dm_members_user_membership", validate: false

    # School-bound tokens
    foreign_key :agent_posting_tokens, :schools, validate: false, name: "fk_agent_posting_tokens_school"
    member_edge :agent_posting_tokens, :user
    foreign_key :cable_token_nonces, :schools, validate: false, name: "fk_cable_token_nonces_school"
    member_edge :cable_token_nonces, :user

    # Messages, attachments, preferences and reactions
    school_edge :messages, :channel, :channels
    foreign_key :messages, :direct_conversations,
      column: %i[school_id direct_conversation_id], primary_key: %i[school_id id],
      name: "fk_messages_dm_school", validate: false
    member_edge :messages, :author
    foreign_key :messages, :agent_posting_tokens,
      column: %i[school_id agent_posting_token_id author_id], primary_key: %i[school_id id user_id],
      name: "fk_messages_agent_posting_token_school", validate: false
    foreign_key :messages, :messages,
      column: %i[school_id channel_id parent_message_id], primary_key: %i[school_id channel_id id],
      name: "fk_messages_parent_channel_school", validate: false
    foreign_key :messages, :messages,
      column: %i[school_id direct_conversation_id parent_message_id], primary_key: %i[school_id direct_conversation_id id],
      name: "fk_messages_parent_dm_school", validate: false

    school_edge :message_attachments, :message, :messages
    member_edge :message_attachments, :uploaded_by

    school_edge :message_preferences, :channel, :channels
    foreign_key :message_preferences, :direct_conversations,
      column: %i[school_id direct_conversation_id], primary_key: %i[school_id id],
      name: "fk_message_preferences_dm_school", validate: false
    member_edge :message_preferences, :user

    school_edge :message_reactions, :message, :messages
    member_edge :message_reactions, :user

    # Announcements and notifications
    foreign_key :announcements, :schools, validate: false, name: "fk_announcements_school"
    member_edge :announcements, :author
    foreign_key :notifications, :schools, validate: false, name: "fk_notifications_school"
    member_edge :notifications, :user

    # Shape checks (NOT VALID; enforced on new/updated rows without scanning existing rows).
    check_constraint :workspaces,
      "(workspace_type = 0 AND cohort_id IS NOT NULL) OR (workspace_type = 1 AND cohort_id IS NULL)",
      name: "workspaces_cohort_shape"
    check_constraint :messages,
      "(channel_id IS NOT NULL) <> (direct_conversation_id IS NOT NULL)",
      name: "messages_one_destination"
    check_constraint :message_preferences,
      "school_id IS NULL OR ((channel_id IS NOT NULL) <> (direct_conversation_id IS NOT NULL) AND " \
      "((channel_id IS NOT NULL AND target_type = 'Channel' AND target_id = channel_id) OR " \
      "(direct_conversation_id IS NOT NULL AND target_type = 'DirectConversation' AND target_id = direct_conversation_id)))",
      name: "message_preferences_one_target"
    check_constraint :announcements,
      "(audience = 0 AND cohort_id IS NOT NULL) OR (audience IN (1, 2) AND cohort_id IS NULL)",
      name: "announcements_audience_shape"
    check_constraint :notifications,
      "school_id IS NULL OR notification_type <> 10",
      name: "notifications_scope_shape"
  end

  def foreign_key(table, parent, name:, **options)
    if @operation == :add
      add_foreign_key table, parent, name: name, **options
    else
      remove_foreign_key table, name: name
    end
  end

  def check_constraint(table, expression, name:)
    if @operation == :add
      add_check_constraint table, expression, name: name, validate: false
    else
      remove_check_constraint table, name: name
    end
  end

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end

  def school_edge(table, edge, parent, **options)
    foreign_key table, parent, column: [ :school_id, :"#{edge}_id" ], primary_key: %i[school_id id],
      name: "fk_#{table}_#{edge}_school", validate: false, **options
  end

  def member_edge(table, person)
    foreign_key table, :school_memberships, column: [ :school_id, :"#{person}_id" ],
      primary_key: %i[school_id user_id], name: "fk_#{table}_#{person}_membership", validate: false
  end
end
