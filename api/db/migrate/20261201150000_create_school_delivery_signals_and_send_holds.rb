# W5-SIGNALS (#37) and W5-SEND-BUDGET (#38).
#
# delivery_counters holds shared, time-windowed counts (failures, sends,
# new direct conversations). Each increment is one atomic upsert, so it is
# safe behind the transaction pooler and across Puma workers without Redis.
# Rows are pruned by the hourly tick.
#
# It also adds reputation_checked_at to W5-MAIL's resend_mail_events (a
# nullable column, no rewrite) so bounce and complaint evaluation is retried.
class CreateSchoolDeliverySignalsAndSendHolds < ActiveRecord::Migration[8.1]
  HOLD_REASONS = %w[email_budget push_budget announcement_budget complaint_rate bounce_rate].freeze

  def up
    set_timeouts

    create_table :delivery_counters do |t|
      t.string :key, null: false, limit: 160
      t.datetime :window_start, null: false
      t.bigint :count, null: false, default: 0
      t.datetime :updated_at, null: false
      t.index [ :key, :window_start ], unique: true
      t.index :window_start
    end

    create_table :school_delivery_alerts do |t|
      # NULL is a platform alert (a tick task that is not per school).
      t.references :school, null: true, foreign_key: { name: "fk_school_delivery_alerts_school" }, index: false
      t.string :kind, null: false, limit: 64
      t.integer :count, null: false
      t.integer :threshold, null: false
      t.datetime :window_start, null: false
      # One alert per school, kind and key: "cooldown:<6-hour UTC bucket>"
      # for failures, "hold:<hold id>" for a send hold. Inserts use
      # ON CONFLICT DO NOTHING, so concurrent crossings raise one alert.
      t.string :dedupe_key, null: false, limit: 64
      t.datetime :created_at, null: false
      t.index [ :school_id, :kind, :created_at ], name: "index_school_delivery_alerts_on_school_kind_created"
      t.index "COALESCE(school_id, 0), kind, dedupe_key", unique: true, name: "index_school_delivery_alerts_dedupe"
    end

    # A bounce or complaint is evaluated against its school's rates once its
    # accepted send is known; until then (or after a failed check) the tick
    # reconciles it (SendBudget.reconcile_reputation_events!).
    add_column :resend_mail_events, :reputation_checked_at, :datetime
    add_index :resend_mail_events, :created_at, where: "reputation_checked_at IS NULL", name: "index_resend_mail_events_reputation_pending"

    create_table :school_send_holds do |t|
      t.references :school, null: false, foreign_key: { name: "fk_school_send_holds_school" }, index: false
      t.string :reason, null: false, limit: 32
      t.jsonb :detail, null: false, default: {}
      t.datetime :created_at, null: false
      t.datetime :released_at
      t.references :released_by, null: true, foreign_key: { to_table: :users, on_delete: :nullify }, index: false
      t.string :release_note, limit: 500
      t.index :school_id, unique: true, where: "released_at IS NULL", name: "index_school_send_holds_one_active"
      t.index [ :school_id, :created_at ]
      t.check_constraint "reason IN (#{HOLD_REASONS.map { |reason| "'#{reason}'" }.join(', ')})", name: "school_send_holds_reason_valid"
    end
  end

  def down
    set_timeouts
    remove_index :resend_mail_events, name: "index_resend_mail_events_reputation_pending"
    remove_column :resend_mail_events, :reputation_checked_at
    drop_table :school_send_holds
    drop_table :school_delivery_alerts
    drop_table :delivery_counters
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
