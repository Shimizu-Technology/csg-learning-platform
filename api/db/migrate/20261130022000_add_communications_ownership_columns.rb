class AddCommunicationsOwnershipColumns < ActiveRecord::Migration[8.1]
  SCHOOL_TABLES = %i[
    workspaces
    workspace_memberships
    channels
    channel_read_states
    direct_conversations
    direct_conversation_members
    messages
    message_attachments
    message_preferences
    message_reactions
    announcements
    notifications
    agent_posting_tokens
    cable_token_nonces
  ].freeze

  def change
    reversible { |direction| direction.up { set_timeouts } }

    create_table :school_community_policies do |t|
      t.bigint :school_id, null: false
      t.string :version, limit: 32, null: false
      t.string :privacy_url, limit: 500
      t.string :terms_url, limit: 500
      t.string :deletion_url, limit: 500
      t.timestamps
      t.index :school_id, unique: true, name: "idx_school_community_policies_school_id"
    end
    add_foreign_key :school_community_policies, :schools, name: "fk_school_community_policies_school"
    add_check_constraint :school_community_policies, "btrim(version) <> ''", name: "chk_school_community_policies_version_present"

    create_table :community_policy_acceptances do |t|
      t.bigint :school_id, null: false
      t.bigint :user_id, null: false
      t.string :version, limit: 32, null: false
      t.datetime :accepted_at, null: false
      t.timestamps
      t.index [ :school_id, :user_id, :version ], unique: true, name: "idx_community_policy_acceptances_school_user_version"
      t.index [ :school_id, :user_id ], name: "idx_community_policy_acceptances_school_user"
    end
    add_foreign_key :community_policy_acceptances, :schools, name: "fk_community_policy_acceptances_school"
    add_foreign_key :community_policy_acceptances, :users, name: "fk_community_policy_acceptances_user"
    add_foreign_key :community_policy_acceptances, :school_memberships,
      column: [ :school_id, :user_id ], primary_key: [ :school_id, :user_id ],
      name: "fk_community_policy_acceptances_user_membership"
    add_check_constraint :community_policy_acceptances, "btrim(version) <> ''", name: "chk_community_policy_acceptances_version_present"

    SCHOOL_TABLES.each { |table| add_column table, :school_id, :bigint }
    add_column :message_preferences, :channel_id, :bigint
    add_column :message_preferences, :direct_conversation_id, :bigint

    reversible { |direction| direction.down { set_timeouts } }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
