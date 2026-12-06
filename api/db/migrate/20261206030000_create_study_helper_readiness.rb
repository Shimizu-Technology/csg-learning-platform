# Learner readiness for the study helper (p1.08). Additive DDL only: one new
# school-scoped table, no existing table is rewritten. A staff attestation per
# learner per school: "adult" or "13-17, family notified on <date>". There is
# no under-13 value and no age, birth date or ID column.
class CreateStudyHelperReadiness < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :study_helper_readiness do |t|
      t.bigint :school_id, null: false
      t.bigint :user_id, null: false
      t.string :status, limit: 32, null: false
      t.date :family_notified_on
      t.bigint :set_by_user_id
      t.timestamps

      t.check_constraint "status IN ('adult', 'minor_family_notified')",
        name: "chk_study_helper_readiness_status"
      t.check_constraint "(status = 'minor_family_notified') = (family_notified_on IS NOT NULL)",
        name: "chk_study_helper_readiness_family_notified_on"

      t.index %i[school_id user_id], unique: true, name: "idx_study_helper_readiness_school_user"
      t.index :user_id, name: "idx_study_helper_readiness_user"
      t.index :set_by_user_id, where: "set_by_user_id IS NOT NULL",
        name: "idx_study_helper_readiness_set_by"
    end
    add_foreign_key :study_helper_readiness, :schools, name: "fk_study_helper_readiness_school"
    add_foreign_key :study_helper_readiness, :users, column: :user_id, on_delete: :cascade,
      name: "fk_study_helper_readiness_user"
    add_foreign_key :study_helper_readiness, :users, column: :set_by_user_id, on_delete: :nullify,
      name: "fk_study_helper_readiness_set_by"
  end

  def down
    set_timeouts
    drop_table :study_helper_readiness
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '5s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
