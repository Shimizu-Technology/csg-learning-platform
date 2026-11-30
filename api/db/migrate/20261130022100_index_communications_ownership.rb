class IndexCommunicationsOwnership < ActiveRecord::Migration[8.1]
  INDEX_SPECS = [
    # Unique parent keys for composite same-school foreign keys and scoped uniqueness.
    [ :workspaces, %i[school_id id], { unique: true, name: "idx_workspaces_school_id_id" } ],
    [ :workspaces, %i[school_id cohort_id id], { unique: true, name: "idx_workspaces_school_id_cohort_id_id" } ],
    [ :workspaces, %i[school_id slug], { unique: true, where: "school_id IS NOT NULL", name: "idx_workspaces_school_id_slug" } ],
    [ :channels, %i[school_id id], { unique: true, name: "idx_channels_school_id_id" } ],
    [ :direct_conversations, %i[school_id id], { unique: true, name: "idx_direct_conversations_school_id_id" } ],
    [ :messages, %i[school_id id], { unique: true, name: "idx_messages_school_id_id" } ],
    [ :messages, %i[school_id channel_id id], { unique: true, name: "idx_messages_school_id_channel_id_id" } ],
    [ :messages, %i[school_id direct_conversation_id id], { unique: true, name: "idx_messages_school_id_dm_id_id" } ],
    [ :agent_posting_tokens, %i[school_id id user_id], { unique: true, name: "idx_agent_posting_tokens_school_id_id_user_id" } ],
    [ :announcements, %i[school_id id], { unique: true, name: "idx_announcements_school_id_id" } ],
    [ :announcements, %i[author_id client_request_id], {
      unique: true,
      where: "school_id IS NULL AND client_request_id IS NOT NULL",
      name: "idx_announcements_legacy_author_client_request"
    } ],
    [ :announcements, %i[school_id author_id client_request_id], {
      unique: true,
      where: "school_id IS NOT NULL AND client_request_id IS NOT NULL",
      name: "idx_announcements_school_id_author_client_request"
    } ],

    # Supporting scoped lookup indexes.
    [ :workspace_memberships, %i[school_id workspace_id], { name: "idx_workspace_memberships_school_id_workspace_id" } ],
    [ :channels, %i[school_id workspace_id], { name: "idx_channels_school_id_workspace_id" } ],
    [ :direct_conversations, %i[school_id workspace_id], { name: "idx_direct_conversations_school_id_workspace_id" } ],
    [ :channel_read_states, %i[school_id channel_id], { name: "idx_channel_read_states_school_id_channel_id" } ],
    [ :direct_conversation_members, %i[school_id direct_conversation_id], { name: "idx_dm_members_school_id_conversation_id" } ],
    [ :message_attachments, %i[school_id message_id], { name: "idx_message_attachments_school_id_message_id" } ],
    [ :message_preferences, %i[school_id user_id], { name: "idx_message_preferences_school_id_user_id" } ],
    [ :message_reactions, %i[school_id message_id], { name: "idx_message_reactions_school_id_message_id" } ],
    [ :announcements, %i[school_id status published_at], { name: "idx_announcements_school_id_status_published_at" } ],
    [ :notifications, %i[school_id user_id read_at created_at], { name: "idx_notifications_school_id_user_read_created" } ],
    [ :agent_posting_tokens, %i[school_id user_id], { name: "idx_agent_posting_tokens_school_id_user_id" } ],
    [ :cable_token_nonces, %i[school_id user_id], { name: "idx_cable_token_nonces_school_id_user_id" } ]
  ].freeze

  REPLACED_GLOBAL_INDEXES = [
    [ :announcements, %i[author_id client_request_id], {
      unique: true,
      where: "client_request_id IS NOT NULL",
      name: "index_announcements_on_author_and_client_request_id"
    } ]
  ].freeze

  def up
    set_timeouts
    INDEX_SPECS.each do |table, columns, options|
      next if index_name_exists?(table, options.fetch(:name))

      add_index table, columns, **options
    end
    REPLACED_GLOBAL_INDEXES.each do |table, _columns, options|
      remove_index table, name: options.fetch(:name), if_exists: true
    end
  end

  def down
    set_timeouts
    assert_no_dependent_foreign_keys!(INDEX_SPECS.map { |_, _, options| options.fetch(:name) })
    assert_global_announcement_retry_keys_unique!
    REPLACED_GLOBAL_INDEXES.each do |table, columns, options|
      next if index_name_exists?(table, options.fetch(:name))

      add_index table, columns, **options
    end
    INDEX_SPECS.reverse_each do |table, _columns, options|
      remove_index table, name: options.fetch(:name), if_exists: true
    end
  end

  private

  def assert_global_announcement_retry_keys_unique!
    # Hold the same lock as CREATE INDEX so writes cannot race the precheck.
    execute "LOCK TABLE announcements IN SHARE MODE"
    duplicate = connection.select_value(<<~SQL)
      SELECT 1
      FROM announcements
      WHERE client_request_id IS NOT NULL
      GROUP BY author_id, client_request_id
      HAVING COUNT(*) > 1
      LIMIT 1
    SQL
    return unless duplicate

    raise ActiveRecord::IrreversibleMigration,
      "Cannot restore the global announcement retry-key index: duplicate (author_id, client_request_id) pairs exist across school scopes. " \
      "Resolve the duplicate retry keys before retrying this migration."
  end

  def assert_no_dependent_foreign_keys!(names)
    return if names.empty?

    quoted = names.map { |name| connection.quote(name) }.join(", ")
    dependents = connection.select_values(<<~SQL.squish)
      SELECT DISTINCT con.conname
      FROM pg_constraint con
      JOIN pg_depend dep ON dep.objid = con.oid AND dep.classid = 'pg_constraint'::regclass
      JOIN pg_class idx ON idx.oid = dep.refobjid AND dep.refclassid = 'pg_class'::regclass
      WHERE con.contype = 'f' AND idx.relname IN (#{quoted})
      ORDER BY con.conname
    SQL
    return if dependents.empty?

    raise ActiveRecord::IrreversibleMigration,
      "Cannot roll back #{self.class.name}: foreign keys still depend on these indexes (#{dependents.join(', ')}). " \
      "Roll back newer Wave 2 migrations newest-first (including VERSION=20261130022200) first."
  end

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
