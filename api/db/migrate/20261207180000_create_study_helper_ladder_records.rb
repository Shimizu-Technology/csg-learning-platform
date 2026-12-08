# Study helper hint ladder records (p1.17). Two new, empty, school-owned
# tables, so their CHECKs and foreign keys are created valid (no rows to scan)
# and the only locks taken on existing tables are the short SHARE ROW
# EXCLUSIVE locks for the new foreign keys, under lock_timeout.
#
# study_helper_exercise_counters: what counts per learner and exercise across
# every thread, and never resets with New question: the step-3 example budget,
# the errors the helper has read, the code shown (for the reply check's
# cumulative limit) and when staff last reset the ladder. One row per learner,
# cohort and block. Its content key is composite and school-scoped,
# DEFERRABLE INITIALLY IMMEDIATE, so "Make a copy for this cohort" repoints it
# inside its transaction together with the cohort's threads. It cascades on
# delete: a counter is no learner evidence of its own, so once a block's
# threads are gone it never blocks deleting the block.
# study_helper_flags: conversation flags for staff. This ticket raises
# reached_step_4 and many_new_threads; the other kinds are raised by later
# tickets, and their delivery columns come with them. The per-thread kinds are
# raised at most once per thread.
#
# Cohort and user keys cascade, so deleting a cohort or a user removes the
# counters; flags go with their thread.
class CreateStudyHelperLadderRecords < ActiveRecord::Migration[8.1]
  FLAG_KINDS = %w[blocked_reply reached_step_4 repeated_answer_requests many_new_threads worrying ask_leon].freeze
  ONCE_PER_THREAD_KINDS = %w[reached_step_4 repeated_answer_requests many_new_threads].freeze

  def up
    set_timeouts

    create_table :study_helper_exercise_counters do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.bigint :user_id, null: false
      t.bigint :curriculum_id, null: false
      t.bigint :content_block_id, null: false
      t.integer :examples_used, limit: 2, null: false, default: 0
      t.string :read_error_digests, array: true, null: false, default: []
      t.string :shown_raw_digests, array: true, null: false, default: []
      t.string :shown_structural_digests, array: true, null: false, default: []
      t.datetime :ladder_reset_at
      t.datetime :metadata_expires_at, null: false
      t.timestamps

      t.check_constraint "examples_used BETWEEN 0 AND 2", name: "chk_study_helper_exercise_counters_examples_used"
      t.check_constraint "cardinality(read_error_digests) <= 50", name: "chk_study_helper_exercise_counters_read_errors"

      t.index %i[school_id cohort_id user_id content_block_id], unique: true, name: "idx_study_helper_exercise_counters_learner_block"
      t.index %i[school_id curriculum_id content_block_id], name: "idx_study_helper_exercise_counters_block"
      t.index :user_id, name: "idx_study_helper_exercise_counters_user"
      t.index :metadata_expires_at, name: "idx_study_helper_exercise_counters_metadata_expiry"
    end

    create_table :study_helper_flags do |t|
      t.bigint :school_id, null: false
      t.bigint :thread_id, null: false
      t.string :kind, limit: 32, null: false
      t.bigint :turn_id
      t.bigint :message_id
      t.datetime :metadata_expires_at, null: false
      t.datetime :created_at, null: false

      t.check_constraint "kind IN (#{quoted(FLAG_KINDS)})", name: "chk_study_helper_flags_kind"

      t.index %i[school_id thread_id], name: "idx_study_helper_flags_thread"
      t.index %i[thread_id kind], unique: true, where: "kind IN (#{quoted(ONCE_PER_THREAD_KINDS)})", name: "idx_study_helper_flags_once_per_thread"
      t.index :turn_id, where: "turn_id IS NOT NULL", name: "idx_study_helper_flags_turn"
      t.index :message_id, where: "message_id IS NOT NULL", name: "idx_study_helper_flags_message"
      t.index :metadata_expires_at, name: "idx_study_helper_flags_metadata_expiry"
    end

    add_foreign_key :study_helper_exercise_counters, :schools, name: "fk_study_helper_exercise_counters_school"
    add_foreign_key :study_helper_exercise_counters, :cohorts, column: %i[school_id cohort_id], primary_key: %i[school_id id],
      on_delete: :cascade, name: "fk_study_helper_exercise_counters_cohort_school"
    add_foreign_key :study_helper_exercise_counters, :users, column: :user_id, on_delete: :cascade,
      name: "fk_study_helper_exercise_counters_user"
    add_foreign_key :study_helper_exercise_counters, :content_blocks, column: %i[school_id curriculum_id content_block_id],
      primary_key: %i[school_id curriculum_id id], on_delete: :cascade, deferrable: :immediate,
      name: "fk_study_helper_exercise_counters_block_school"

    add_foreign_key :study_helper_flags, :schools, name: "fk_study_helper_flags_school"
    add_foreign_key :study_helper_flags, :study_helper_threads, column: %i[school_id thread_id], primary_key: %i[school_id id],
      on_delete: :cascade, name: "fk_study_helper_flags_thread_school"
    add_foreign_key :study_helper_flags, :study_helper_turns, column: :turn_id, on_delete: :nullify, name: "fk_study_helper_flags_turn"
    add_foreign_key :study_helper_flags, :study_helper_messages, column: :message_id, on_delete: :nullify,
      name: "fk_study_helper_flags_message"
  end

  def down
    set_timeouts
    drop_table :study_helper_flags
    drop_table :study_helper_exercise_counters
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
