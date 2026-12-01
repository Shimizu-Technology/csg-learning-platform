class CreateSchoolMailDeliveryTracking < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :school_mail_deliveries do |t|
      t.references :school, null: false, foreign_key: { name: "fk_school_mail_deliveries_school" }, index: false
      t.string :provider_id, null: false
      t.string :recipient_digest, null: false
      t.datetime :created_at, null: false
      t.index :provider_id, unique: true
      t.index [ :school_id, :recipient_digest ]
    end

    create_table :resend_mail_events do |t|
      t.string :webhook_id, null: false
      t.string :provider_id, null: false
      t.string :recipient_digest, null: false
      t.string :kind, null: false
      t.boolean :suppress, null: false
      t.datetime :created_at, null: false
      t.index :webhook_id, unique: true
      t.index [ :provider_id, :recipient_digest ]
    end
  end

  def down
    set_timeouts
    drop_table :resend_mail_events
    drop_table :school_mail_deliveries
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
