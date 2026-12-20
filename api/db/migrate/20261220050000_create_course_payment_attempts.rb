class CreateCoursePaymentAttempts < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  OWNER = "idx_course_purchases_school_id_id"

  def up
    unless index_exists?(:course_purchases, %i[school_id id], name: OWNER, unique: true, valid: true)
      remove_index :course_purchases, name: OWNER, if_exists: true, algorithm: :concurrently
      add_index :course_purchases, %i[school_id id], unique: true, name: OWNER, algorithm: :concurrently
    end

    with_timeouts do
      next if table_exists?(:course_payment_attempts)

      create_table :course_payment_attempts do |t|
        t.references :school, foreign_key: true
        t.references :course_purchase, null: false, foreign_key: true
        t.string :reference, null: false, index: { unique: true }
        t.jsonb :request
        t.jsonb :purchase_terms_acceptance
        t.jsonb :terms_snapshot, null: false
        t.string :stripe_price_id, null: false
        t.integer :price_cents
        t.datetime :expires_at
        t.string :stripe_session_id, index: { unique: true }
        t.string :stripe_payment_intent_id, index: { unique: true }
        t.string :outcome, null: false
        t.integer :sends, null: false, default: 0
        t.boolean :expire_required, null: false, default: false
        t.timestamps
        t.check_constraint "outcome IN ('pending','processing','failed','expired','paid','refunded','disputed')", name: "payment_attempt_outcome"
        t.check_constraint "price_cents > 0 AND sends >= 0", name: "payment_attempt_values"
      end

      create_table :course_payment_events do |t|
        t.references :school, foreign_key: true
        t.references :course_purchase, foreign_key: true
        t.string :event_key, null: false, index: { unique: true }
        t.string :message, null: false
        t.string :stripe_session_id
        t.string :stripe_payment_intent_id
        t.datetime :resolved_at
        t.references :resolved_by, foreign_key: { to_table: :users }
        t.text :resolution_note
        t.jsonb :stripe_states
        t.check_constraint "resolved_at IS NULL OR (NULLIF(btrim(resolution_note), '') IS NOT NULL AND stripe_states IS NOT NULL)",
          name: "payment_event_resolution"
        t.timestamps
      end
      %i[course_payment_attempts course_payment_events].each do |table|
        add_foreign_key table, :course_purchases, column: %i[school_id course_purchase_id],
          primary_key: %i[school_id id], name: "fk_#{table}_purchase_school"
      end
    end
  end

  def down
    with_timeouts do
      if table_exists?(:course_payment_attempts)
        execute "LOCK TABLE course_payment_attempts, course_payment_events IN ACCESS EXCLUSIVE MODE"
        if select_value("SELECT EXISTS (SELECT 1 FROM course_payment_attempts UNION ALL SELECT 1 FROM course_payment_events)")
          raise ActiveRecord::IrreversibleMigration, "Keep the payment history when rolling back the app."
        end
      end
      drop_table :course_payment_events, if_exists: true
      drop_table :course_payment_attempts, if_exists: true
    end
    remove_index :course_purchases, name: OWNER, if_exists: true, algorithm: :concurrently
  end

  private

  def with_timeouts
    transaction do
      execute "SET LOCAL lock_timeout = '2s'"
      execute "SET LOCAL statement_timeout = '30s'"
      yield
    end
  end
end
