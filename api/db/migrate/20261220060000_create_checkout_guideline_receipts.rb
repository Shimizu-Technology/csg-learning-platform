class CreateCheckoutGuidelineReceipts < ActiveRecord::Migration[8.1]
  def change
    # The foreign key briefly locks users, so give up quickly instead of queueing other writes behind it.
    reversible { |direction| direction.up { set_timeouts } }
    create_table :checkout_guideline_receipts do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.string :version, null: false, limit: 32
      t.datetime :accepted_at, null: false
      t.index [ :user_id, :version ], unique: true
    end
    reversible { |direction| direction.down { set_timeouts } }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
