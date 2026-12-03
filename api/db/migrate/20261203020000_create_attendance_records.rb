class CreateAttendanceRecords < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    create_table :attendance_records do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.bigint :office_hour_id, null: false
      t.bigint :enrollment_id, null: false
      t.bigint :user_id, null: false
      t.datetime :occurrence_starts_at, null: false
      t.integer :status, null: false
      t.string :note, limit: 280
      t.bigint :marked_by_id, null: false
      t.timestamps

      t.index %i[office_hour_id occurrence_starts_at enrollment_id], unique: true, name: "idx_attendance_occurrence_enrollment"
      t.index %i[school_id cohort_id enrollment_id status], name: "idx_attendance_school_cohort_enrollment_status"
      t.check_constraint "status BETWEEN 0 AND 3", name: "attendance_records_status"
    end

    add_foreign_key :attendance_records, :schools
    add_foreign_key :attendance_records, :cohorts, column: %i[school_id cohort_id],
      primary_key: %i[school_id id], name: "fk_attendance_cohort_school"
    add_foreign_key :attendance_records, :enrollments, column: %i[school_id cohort_id enrollment_id user_id],
      primary_key: %i[school_id cohort_id id user_id], name: "fk_attendance_enrollment_school_cohort_user", on_delete: :cascade
    add_foreign_key :attendance_records, :office_hours
    add_foreign_key :attendance_records, :users, column: :marked_by_id
    add_foreign_key :attendance_records, :school_memberships, column: %i[school_id marked_by_id],
      primary_key: %i[school_id user_id], name: "fk_attendance_marked_by_membership"
  end

  def down
    set_timeouts
    drop_table :attendance_records
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
