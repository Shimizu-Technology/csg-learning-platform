class CreateLearningSkipDatesAndAdjustments < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :learning_skip_dates do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id
      t.date :skip_on, null: false
      t.string :label, limit: 120
      t.bigint :created_by_id
      t.timestamps

      t.index %i[school_id skip_on], unique: true, where: "cohort_id IS NULL",
        name: "idx_learning_skip_dates_school_unique"
      t.index %i[school_id cohort_id skip_on], unique: true, where: "cohort_id IS NOT NULL",
        name: "idx_learning_skip_dates_cohort_unique"
      t.index %i[school_id cohort_id], name: "idx_learning_skip_dates_school_cohort"
      t.index :created_by_id
    end

    add_foreign_key :learning_skip_dates, :schools
    add_foreign_key :learning_skip_dates, :cohorts, column: %i[school_id cohort_id],
      primary_key: %i[school_id id], name: "fk_learning_skip_dates_cohort_school"
    add_foreign_key :learning_skip_dates, :users, column: :created_by_id
    add_foreign_key :learning_skip_dates, :school_memberships, column: %i[school_id created_by_id],
      primary_key: %i[school_id user_id], name: "fk_learning_skip_dates_created_by_membership"

    create_table :cohort_learning_date_adjustments do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.string :schedule_item_key, null: false, limit: 128
      t.string :nominal_value, null: false, limit: 64
      t.string :effective_value, null: false, limit: 64
      t.jsonb :causes, null: false, default: []
      t.datetime :frozen_at
      t.timestamps

      t.index %i[cohort_id schedule_item_key], unique: true,
        name: "idx_cohort_learning_date_adjustments_cohort_item"
      t.index %i[school_id cohort_id],
        name: "idx_cohort_learning_date_adjustments_school_cohort"
      t.index :causes, using: :gin,
        name: "idx_cohort_learning_date_adjustments_causes"
      t.check_constraint "schedule_item_key <> ''", name: "chk_learning_date_adjustments_key_nonempty"
      t.check_constraint "nominal_value <> ''", name: "chk_learning_date_adjustments_nominal_nonempty"
      t.check_constraint "effective_value <> ''", name: "chk_learning_date_adjustments_effective_nonempty"
      t.check_constraint "jsonb_typeof(causes) = 'array'", name: "chk_learning_date_adjustments_causes_array"
    end

    add_foreign_key :cohort_learning_date_adjustments, :schools
    add_foreign_key :cohort_learning_date_adjustments, :cohorts, column: %i[school_id cohort_id],
      primary_key: %i[school_id id], name: "fk_cohort_learning_date_adjustments_cohort_school"
  end

  def down
    set_timeouts
    drop_table :cohort_learning_date_adjustments
    drop_table :learning_skip_dates
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
