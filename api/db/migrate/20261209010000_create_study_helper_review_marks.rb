# The platform owner's weekly review of study helper conversations (p1.22,
# spec story 53, design note section 12).
#
# study_helper_review_marks: one row per conversation sampled into a review
# week. Sampling writes the row with no verdict; marking it Fine or Problem
# sets verdict, marked_at and an optional short note. sample_week is the
# Monday of the school-local week the sample was drawn in, and a thread is in
# a week's review at most once (unique thread and week), so sampling the same
# week again never duplicates a mark. The note is content (it can quote the
# learner): nulled at content_expires_at, 90 days after it was written. The
# row is metadata, deleted at metadata_expires_at, 12 months after sampling.
#
# A new, empty table, so its CHECKs and foreign keys are created valid (no rows
# to scan). The only locks on existing tables are the short SHARE ROW
# EXCLUSIVE locks the three foreign keys take, under lock_timeout. The thread
# key is composite and school-scoped and cascades, like the flags', so a mark
# goes with its conversation. The reviewer key is set null, so deleting the
# reviewer's account keeps the week's review counts.
class CreateStudyHelperReviewMarks < ActiveRecord::Migration[8.1]
  NOTE_LIMIT = 500

  def up
    set_timeouts

    create_table :study_helper_review_marks do |t|
      t.bigint :school_id, null: false
      t.bigint :thread_id, null: false
      t.bigint :reviewer_user_id
      t.date :sample_week, null: false
      t.string :verdict, limit: 16
      t.text :note
      t.datetime :marked_at
      t.datetime :content_expires_at, null: false
      t.datetime :metadata_expires_at, null: false
      t.timestamps

      t.check_constraint "verdict IS NULL OR verdict IN ('fine', 'problem')", name: "chk_study_helper_review_marks_verdict"
      t.check_constraint "(verdict IS NULL) = (marked_at IS NULL)", name: "chk_study_helper_review_marks_marked_at"
      t.check_constraint "note IS NULL OR (verdict IS NOT NULL AND char_length(note) BETWEEN 1 AND #{NOTE_LIMIT})",
        name: "chk_study_helper_review_marks_note"
      t.check_constraint "EXTRACT(ISODOW FROM sample_week) = 1", name: "chk_study_helper_review_marks_sample_week"
      t.check_constraint "content_expires_at <= metadata_expires_at", name: "chk_study_helper_review_marks_expiry"

      t.index %i[thread_id sample_week], unique: true, name: "idx_study_helper_review_marks_thread_week"
      t.index %i[school_id thread_id], name: "idx_study_helper_review_marks_thread"
      t.index %i[sample_week verdict], name: "idx_study_helper_review_marks_week"
      t.index %i[marked_at id], where: "verdict = 'problem'", name: "idx_study_helper_review_marks_problems"
      t.index :reviewer_user_id, where: "reviewer_user_id IS NOT NULL", name: "idx_study_helper_review_marks_reviewer"
      t.index :content_expires_at, where: "note IS NOT NULL", name: "idx_study_helper_review_marks_content_expiry"
      t.index :metadata_expires_at, name: "idx_study_helper_review_marks_metadata_expiry"
    end

    add_foreign_key :study_helper_review_marks, :schools, name: "fk_study_helper_review_marks_school"
    add_foreign_key :study_helper_review_marks, :study_helper_threads, column: %i[school_id thread_id], primary_key: %i[school_id id],
      on_delete: :cascade, name: "fk_study_helper_review_marks_thread_school"
    add_foreign_key :study_helper_review_marks, :users, column: :reviewer_user_id, on_delete: :nullify,
      name: "fk_study_helper_review_marks_reviewer"
  end

  def down
    set_timeouts
    drop_table :study_helper_review_marks
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
