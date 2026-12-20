class CreateCheckoutGuidelineReceipts < ActiveRecord::Migration[8.1]
  def change
    create_table :checkout_guideline_receipts do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.string :version, null: false, limit: 32
      t.datetime :accepted_at, null: false
      t.index [ :user_id, :version ], unique: true
    end
  end
end
