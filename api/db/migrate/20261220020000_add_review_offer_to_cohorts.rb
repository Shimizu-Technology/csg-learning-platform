class AddReviewOfferToCohorts < ActiveRecord::Migration[8.1]
  def change
    reversible { |direction| direction.up { set_timeouts } }
    add_column :cohorts, :review_offer, :string
    add_check_constraint :cohorts, "review_offer IN ('project', 'check_card', 'none')", name: "cohorts_review_offer_allowed"
    reversible { |direction| direction.down { set_timeouts } }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
