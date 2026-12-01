# Slice 10 (safety): a content report belongs to the school whose content was
# reported, so that school's admins moderate it and receive its alert.
# Additive only: the column stays nullable and both foreign keys are NOT VALID
# until the ownership backfill stamps existing rows (CSG) and OK B validates.
# content_reports is small, so the index builds inside the migration's
# transaction under the lock timeout.
class AddSchoolToContentReports < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    add_column :content_reports, :school_id, :bigint
    add_index :content_reports, %i[school_id status created_at], name: "idx_content_reports_school_id_status_created_at"
    add_foreign_key :content_reports, :schools, name: "fk_content_reports_school", validate: false
    # A report on a message carries that message's school (both set; MATCH SIMPLE skips NULLs).
    add_foreign_key :content_reports, :messages, column: %i[school_id message_id], primary_key: %i[school_id id],
      name: "fk_content_reports_message_school", validate: false
  end

  def down
    set_timeouts
    remove_foreign_key :content_reports, name: "fk_content_reports_message_school"
    remove_foreign_key :content_reports, name: "fk_content_reports_school"
    remove_index :content_reports, name: "idx_content_reports_school_id_status_created_at"
    remove_column :content_reports, :school_id
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
