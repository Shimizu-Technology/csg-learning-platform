# Ask Leon for cohorts with the Support queue (p1.23, design note section 12
# and G6).
#
# study_helper_help_request_links: which hint helper conversations a help
# request links, one row per (request, thread). The learner's follow-up that
# added a later conversation is help_request_reply_id; the client_request_id
# of the Ask Leon send that wrote the row lets a retried send find it instead
# of adding a second follow-up. Keys, per section 12:
# - help_request_id cascades: the link means nothing without its request. It
#   is the composite (school_id, help_request_id) key, so a link can't point
#   at another school's request.
# - thread_id is set to null when the thread is purged; the request then
#   shows "Conversation expired".
# - help_request_reply_id is set to null: HelpRequest#destroy deletes its
#   replies before its own row.
#
# study_helper_flags.help_request_id: the request an Ask Leon flag was raised
# for, set to null when the request is deleted (Cohort#destroy destroys help
# requests before the cohort row). The partial unique index raises the flag
# at most once per (thread, help request).
#
# Every foreign key references a live table (schools, help_requests,
# help_request_replies, study_helper_threads), so each is added NOT VALID:
# adding one takes only a brief SHARE ROW EXCLUSIVE lock and scans nothing.
# The next migration validates them under SHARE UPDATE EXCLUSIVE, which
# doesn't block writes. Nothing writes these columns before both run, so
# every row already satisfies them. The indexes are built in this
# transaction on a new table and on study_helper_flags, which is small
# before launch; lock_timeout stops the migration rather than queue writes
# behind it.
class CreateStudyHelperHelpRequestLinks < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :study_helper_help_request_links do |t|
      t.bigint :school_id, null: false
      t.bigint :help_request_id, null: false
      t.bigint :thread_id
      t.bigint :help_request_reply_id
      t.string :client_request_id, limit: 64
      t.datetime :created_at, null: false

      t.index %i[help_request_id thread_id], unique: true, name: "idx_study_helper_help_request_links_request_thread"
      t.index %i[school_id help_request_id], name: "idx_study_helper_help_request_links_school_request"
      t.index %i[thread_id client_request_id], where: "thread_id IS NOT NULL", name: "idx_study_helper_help_request_links_thread"
      t.index :help_request_reply_id, where: "help_request_reply_id IS NOT NULL", name: "idx_study_helper_help_request_links_reply"
    end

    add_foreign_key :study_helper_help_request_links, :schools, name: "fk_study_helper_help_request_links_school", validate: false
    add_foreign_key :study_helper_help_request_links, :help_requests, column: %i[school_id help_request_id], primary_key: %i[school_id id],
      on_delete: :cascade, name: "fk_study_helper_help_request_links_request", validate: false
    add_foreign_key :study_helper_help_request_links, :study_helper_threads, column: :thread_id, on_delete: :nullify,
      name: "fk_study_helper_help_request_links_thread", validate: false
    add_foreign_key :study_helper_help_request_links, :help_request_replies, column: :help_request_reply_id, on_delete: :nullify,
      name: "fk_study_helper_help_request_links_reply", validate: false

    add_column :study_helper_flags, :help_request_id, :bigint
    add_index :study_helper_flags, %i[thread_id help_request_id], unique: true, where: "kind = 'ask_leon'",
      name: "idx_study_helper_flags_ask_leon_help_request"
    add_index :study_helper_flags, :help_request_id, where: "help_request_id IS NOT NULL",
      name: "idx_study_helper_flags_help_request"
    add_foreign_key :study_helper_flags, :help_requests, column: :help_request_id, on_delete: :nullify,
      name: "fk_study_helper_flags_help_request", validate: false
  end

  def down
    set_timeouts

    remove_foreign_key :study_helper_flags, name: "fk_study_helper_flags_help_request"
    remove_index :study_helper_flags, name: "idx_study_helper_flags_help_request"
    remove_index :study_helper_flags, name: "idx_study_helper_flags_ask_leon_help_request"
    remove_column :study_helper_flags, :help_request_id
    drop_table :study_helper_help_request_links
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
