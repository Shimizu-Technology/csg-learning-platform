class CreateSchoolMailSuppressionReversals < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    create_table :school_mail_suppression_reversals do |t|
      t.references :resend_mail_event, null: false, foreign_key: true, index: { unique: true }
      t.string :operator, null: false
      t.text :reason, null: false
      t.datetime :created_at, null: false
    end
    create_table :pending_school_mail_acceptances do |t|
      t.references :school, null: false, foreign_key: { name: "fk_pending_school_mail_acceptances_school" }, index: false
      t.string :provider_id, null: false
      t.string :recipient_digest, null: false
      t.datetime :created_at, null: false
      t.index :provider_id, unique: true
    end
  end

  def down
    set_timeouts
    drop_table :pending_school_mail_acceptances
    drop_table :school_mail_suppression_reversals
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
