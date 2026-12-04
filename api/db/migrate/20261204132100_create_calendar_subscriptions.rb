class CreateCalendarSubscriptions < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :calendar_subscriptions do |t|
      t.references :school, null: false, foreign_key: true, index: false
      t.references :user, null: false, foreign_key: true
      t.bigint :cohort_id
      t.string :token_digest, limit: 64, null: false
      t.datetime :revoked_at
      t.timestamps

      t.index :token_digest, unique: true
      t.index %i[school_id user_id], unique: true, where: "revoked_at IS NULL AND cohort_id IS NULL",
        name: "idx_calendar_subscriptions_active_learner"
      t.index %i[school_id user_id cohort_id], unique: true, where: "revoked_at IS NULL AND cohort_id IS NOT NULL",
        name: "idx_calendar_subscriptions_active_staff"
      t.index %i[school_id cohort_id], name: "idx_calendar_subscriptions_school_cohort"
      t.check_constraint "token_digest ~ '^[0-9a-f]{64}$'", name: "calendar_subscriptions_sha256_digest"
    end

    add_foreign_key :calendar_subscriptions, :cohorts, column: %i[school_id cohort_id],
      primary_key: %i[school_id id], on_delete: :cascade, name: "fk_calendar_subscriptions_cohort_school"
  end

  def down
    set_timeouts

    drop_table :calendar_subscriptions
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
