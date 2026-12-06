# Study helper test cohorts (p1.06). Additive DDL only: one new school-scoped
# table, no existing table is rewritten. A row marks a cohort as a test
# cohort; only a test cohort can carry a lower daily message limit.
class CreateStudyHelperTestCohorts < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :study_helper_test_cohorts do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.integer :daily_limit_override, limit: 2
      t.bigint :set_by_user_id
      t.timestamps

      t.check_constraint "daily_limit_override IS NULL OR daily_limit_override BETWEEN 1 AND 30",
        name: "chk_study_helper_test_cohorts_daily_limit_override"

      t.index :cohort_id, unique: true, name: "idx_study_helper_test_cohorts_cohort"
      t.index :set_by_user_id, where: "set_by_user_id IS NOT NULL",
        name: "idx_study_helper_test_cohorts_set_by"
    end
    add_foreign_key :study_helper_test_cohorts, :schools, name: "fk_study_helper_test_cohorts_school"
    add_foreign_key :study_helper_test_cohorts, :cohorts, column: %i[school_id cohort_id],
      primary_key: %i[school_id id], on_delete: :cascade, name: "fk_study_helper_test_cohorts_cohort_school"
    add_foreign_key :study_helper_test_cohorts, :users, column: :set_by_user_id, on_delete: :nullify,
      name: "fk_study_helper_test_cohorts_set_by"
  end

  def down
    set_timeouts
    drop_table :study_helper_test_cohorts
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '5s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
