# Study helper conversations (p1.13). Four new, empty, school-owned tables,
# so their CHECKs and foreign keys are created valid (no rows to scan) and
# the only locks taken on existing tables are the short SHARE ROW EXCLUSIVE
# locks for the new foreign keys, under lock_timeout.
#
# study_helper_threads: one conversation per learner, cohort and exercise
# block. Its content key is composite and school-scoped, DEFERRABLE INITIALLY
# IMMEDIATE and no action, like progresses: a block with conversations is
# learner evidence and can't be deleted, and "Make a copy for this cohort"
# repoints the key inside its transaction.
# study_helper_turns: one row per Send, keyed by the panel's
# client_request_id. Its envelope_id is the turn envelope id of its spend
# claims. The row id stays bigint, like every school-owned table, so the
# ownership stamp ledger (row_id bigint) can name it.
# study_helper_messages: the student's message and the helper's reply, each
# with the full version set and the screen's redaction reasons.
# study_helper_disclosure_acks: which disclosure version a learner accepted.
#
# Cohort and user keys cascade, so deleting a cohort or a user removes their
# helper data. A turn outlives neither its thread nor its messages: the keys
# between them are set null on the single id column.
class CreateStudyHelperConversations < ActiveRecord::Migration[8.1]
  TURN_STATUSES = %w[
    received in_progress completed worrying screen_blocked too_long burst_limited another_in_flight
    limit_reached busy budget_stop unavailable provider_failed interrupted discarded_late
  ].freeze
  MESSAGE_KINDS = %w[
    student reply corrective fallback worrying_fixed blocked malformed discarded_worrying suppressed discarded_late
  ].freeze
  DIGEST_FORMAT = "'^[0-9a-f]{64}$'".freeze
  VERSION_COLUMNS = %i[model_id prompt_version teaching_guide_version reply_check_version helper_logic_version].freeze

  def up
    set_timeouts

    create_table :study_helper_threads do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.bigint :user_id, null: false
      t.bigint :curriculum_id, null: false
      t.bigint :content_block_id, null: false
      t.boolean :learner_visible, null: false, default: false
      t.integer :ladder_step, limit: 2, null: false, default: 0
      t.integer :highest_step, limit: 2, null: false, default: 0
      t.integer :answer_request_count, null: false, default: 0
      t.integer :message_count, null: false, default: 0
      t.datetime :last_message_at, null: false
      t.datetime :metadata_expires_at, null: false
      t.timestamps

      t.check_constraint "ladder_step BETWEEN 0 AND 4", name: "chk_study_helper_threads_ladder_step"
      t.check_constraint "highest_step BETWEEN 0 AND 4 AND highest_step >= ladder_step", name: "chk_study_helper_threads_highest_step"
      t.check_constraint "answer_request_count >= 0 AND message_count >= 0", name: "chk_study_helper_threads_counts"

      t.index %i[school_id id], unique: true, name: "idx_study_helper_threads_school_id"
      t.index %i[school_id user_id cohort_id content_block_id last_message_at], name: "idx_study_helper_threads_learner_block"
      t.index %i[school_id curriculum_id content_block_id], name: "idx_study_helper_threads_block"
      t.index %i[school_id cohort_id], name: "idx_study_helper_threads_cohort"
      t.index :user_id, name: "idx_study_helper_threads_user"
      t.index :metadata_expires_at, name: "idx_study_helper_threads_metadata_expiry"
    end

    create_table :study_helper_turns do |t|
      t.uuid :envelope_id, null: false
      t.bigint :school_id, null: false
      t.bigint :user_id, null: false
      t.bigint :cohort_id, null: false
      t.bigint :thread_id
      t.string :client_request_id, limit: 64, null: false
      t.string :request_digest, limit: 64, null: false
      t.string :block_fingerprint, limit: 64, null: false
      t.string :status, limit: 32, null: false
      t.string :error_code, limit: 64
      t.datetime :deadline_at, null: false
      t.string :quota_hold_token, limit: 64
      t.datetime :completed_at
      t.datetime :metadata_expires_at, null: false
      t.timestamps

      t.check_constraint "status IN (#{quoted(TURN_STATUSES)})", name: "chk_study_helper_turns_status"
      t.check_constraint "request_digest ~ #{DIGEST_FORMAT}", name: "chk_study_helper_turns_request_digest"
      t.check_constraint "block_fingerprint ~ #{DIGEST_FORMAT}", name: "chk_study_helper_turns_block_fingerprint"
      t.check_constraint "length(btrim(client_request_id)) > 0", name: "chk_study_helper_turns_client_request_id"
      t.check_constraint "(status IN ('received', 'in_progress')) = (completed_at IS NULL)", name: "chk_study_helper_turns_completed_at"

      t.index :envelope_id, unique: true, name: "idx_study_helper_turns_envelope"
      t.index %i[school_id user_id client_request_id], unique: true, name: "idx_study_helper_turns_request"
      t.index %i[school_id user_id], unique: true, where: "status = 'in_progress'", name: "idx_study_helper_turns_one_in_flight"
      t.index %i[school_id cohort_id], name: "idx_study_helper_turns_cohort"
      t.index :thread_id, where: "thread_id IS NOT NULL", name: "idx_study_helper_turns_thread"
      t.index :user_id, name: "idx_study_helper_turns_user"
      t.index :metadata_expires_at, name: "idx_study_helper_turns_metadata_expiry"
    end

    create_table :study_helper_messages do |t|
      t.bigint :school_id, null: false
      t.bigint :thread_id, null: false
      t.bigint :turn_id
      t.string :role, limit: 16, null: false
      t.string :visibility, limit: 16, null: false
      t.string :kind, limit: 24, null: false
      t.text :body
      t.jsonb :code_card
      t.boolean :error_turn, null: false, default: false
      t.string :error_digest, limit: 64
      t.jsonb :check_outcome, null: false, default: {}
      t.jsonb :redactions, null: false, default: []
      VERSION_COLUMNS.each { |column| t.string column, limit: 64, null: false }
      t.integer :ladder_step, limit: 2, null: false, default: 0
      t.datetime :content_expires_at, null: false
      t.datetime :created_at, null: false

      t.check_constraint "role IN ('student', 'assistant')", name: "chk_study_helper_messages_role"
      t.check_constraint "visibility IN ('student', 'staff_only')", name: "chk_study_helper_messages_visibility"
      t.check_constraint "kind IN (#{quoted(MESSAGE_KINDS)})", name: "chk_study_helper_messages_kind"
      t.check_constraint "(kind = 'student') = (role = 'student')", name: "chk_study_helper_messages_kind_role"
      t.check_constraint "jsonb_typeof(check_outcome) = 'object'", name: "chk_study_helper_messages_check_outcome"
      t.check_constraint "jsonb_typeof(redactions) = 'array'", name: "chk_study_helper_messages_redactions"
      t.check_constraint "code_card IS NULL OR jsonb_typeof(code_card) = 'object'", name: "chk_study_helper_messages_code_card"
      t.check_constraint "error_digest IS NULL OR error_digest ~ #{DIGEST_FORMAT}", name: "chk_study_helper_messages_error_digest"
      t.check_constraint "ladder_step BETWEEN 0 AND 4", name: "chk_study_helper_messages_ladder_step"

      t.index %i[school_id thread_id id], name: "idx_study_helper_messages_thread"
      t.index :turn_id, where: "turn_id IS NOT NULL", name: "idx_study_helper_messages_turn"
      t.index :content_expires_at, where: "body IS NOT NULL OR code_card IS NOT NULL", name: "idx_study_helper_messages_content_expiry"
    end

    create_table :study_helper_disclosure_acks do |t|
      t.bigint :school_id, null: false
      t.bigint :user_id, null: false
      t.string :disclosure_version, limit: 32, null: false
      t.datetime :acknowledged_at, null: false

      t.check_constraint "length(btrim(disclosure_version)) > 0", name: "chk_study_helper_disclosure_acks_version"

      t.index %i[school_id user_id disclosure_version], unique: true, name: "idx_study_helper_disclosure_acks_learner_version"
      t.index :user_id, name: "idx_study_helper_disclosure_acks_user"
    end

    add_foreign_key :study_helper_threads, :schools, name: "fk_study_helper_threads_school"
    add_foreign_key :study_helper_threads, :cohorts, column: %i[school_id cohort_id], primary_key: %i[school_id id],
      on_delete: :cascade, name: "fk_study_helper_threads_cohort_school"
    add_foreign_key :study_helper_threads, :users, column: :user_id, on_delete: :cascade, name: "fk_study_helper_threads_user"
    add_foreign_key :study_helper_threads, :content_blocks, column: %i[school_id curriculum_id content_block_id],
      primary_key: %i[school_id curriculum_id id], deferrable: :immediate, name: "fk_study_helper_threads_block_school"

    add_foreign_key :study_helper_turns, :schools, name: "fk_study_helper_turns_school"
    add_foreign_key :study_helper_turns, :cohorts, column: %i[school_id cohort_id], primary_key: %i[school_id id],
      on_delete: :cascade, name: "fk_study_helper_turns_cohort_school"
    add_foreign_key :study_helper_turns, :users, column: :user_id, on_delete: :cascade, name: "fk_study_helper_turns_user"
    add_foreign_key :study_helper_turns, :study_helper_threads, column: :thread_id, on_delete: :nullify,
      name: "fk_study_helper_turns_thread"

    add_foreign_key :study_helper_messages, :schools, name: "fk_study_helper_messages_school"
    add_foreign_key :study_helper_messages, :study_helper_threads, column: %i[school_id thread_id], primary_key: %i[school_id id],
      on_delete: :cascade, name: "fk_study_helper_messages_thread_school"
    add_foreign_key :study_helper_messages, :study_helper_turns, column: :turn_id, on_delete: :nullify,
      name: "fk_study_helper_messages_turn"

    add_foreign_key :study_helper_disclosure_acks, :schools, name: "fk_study_helper_disclosure_acks_school"
    add_foreign_key :study_helper_disclosure_acks, :users, column: :user_id, on_delete: :cascade,
      name: "fk_study_helper_disclosure_acks_user"
  end

  def down
    set_timeouts
    drop_table :study_helper_disclosure_acks
    drop_table :study_helper_messages
    drop_table :study_helper_turns
    drop_table :study_helper_threads
  end

  private

  def quoted(values)
    values.map { |value| "'#{value}'" }.join(", ")
  end

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
