# Ask Leon for self-paced courses (p1.24, design note section 12 and G7).
#
# messages_source_pair: widens the message source check constraint to allow
# StudyHelperThread, so a self-paced learner's course-question DM carries
# their hint helper conversation as its source record once they send it.
# Re-added NOT VALID so no table scan runs under the exclusive lock; the next
# migration validates it under SHARE UPDATE EXCLUSIVE.
#
# study_helper_flags.dm_message_id: the direct message an Ask Leon flag was
# raised for, set to null when the message is deleted (Cohort#destroy destroys
# direct conversations and their messages before the cohort row). The partial
# unique index raises the flag at most once per (thread, DM message). The
# foreign key is added NOT VALID and validated by the next migration.
class AllowStudyHelperThreadMessageSource < ActiveRecord::Migration[8.1]
  CONSTRAINT = "messages_source_pair"
  WITH_STUDY_HELPER_THREAD = "(source_type IS NULL) = (source_id IS NULL) AND (source_type IS NULL OR source_type IN ('Lesson', 'Submission', 'HelpRequest', 'Intervention', 'StudyHelperThread'))"
  WITHOUT_STUDY_HELPER_THREAD = "(source_type IS NULL) = (source_id IS NULL) AND (source_type IS NULL OR source_type IN ('Lesson', 'Submission', 'HelpRequest', 'Intervention'))"

  def up
    set_timeouts

    add_column :study_helper_flags, :dm_message_id, :bigint
    add_index :study_helper_flags, %i[thread_id dm_message_id], unique: true,
      where: "kind = 'ask_leon' AND dm_message_id IS NOT NULL",
      name: "idx_study_helper_flags_ask_leon_dm_message"
    add_index :study_helper_flags, :dm_message_id, where: "dm_message_id IS NOT NULL",
      name: "idx_study_helper_flags_dm_message"
    add_foreign_key :study_helper_flags, :messages, column: :dm_message_id, on_delete: :nullify,
      name: "fk_study_helper_flags_dm_message", validate: false

    remove_check_constraint :messages, name: CONSTRAINT if check_constraint_exists?(:messages, name: CONSTRAINT)
    add_check_constraint :messages, WITH_STUDY_HELPER_THREAD, name: CONSTRAINT, validate: false
  end

  def down
    set_timeouts

    # Clear study helper thread links before taking exclusive locks on messages.
    # The messages stay; they just lose the study helper thread they were about.
    execute "UPDATE messages SET source_type = NULL, source_id = NULL WHERE source_type = 'StudyHelperThread'"

    remove_foreign_key :study_helper_flags, name: "fk_study_helper_flags_dm_message"
    remove_index :study_helper_flags, name: "idx_study_helper_flags_dm_message"
    remove_index :study_helper_flags, name: "idx_study_helper_flags_ask_leon_dm_message"
    remove_column :study_helper_flags, :dm_message_id

    remove_check_constraint :messages, name: CONSTRAINT if check_constraint_exists?(:messages, name: CONSTRAINT)
    add_check_constraint :messages, WITHOUT_STUDY_HELPER_THREAD, name: CONSTRAINT, validate: false
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
