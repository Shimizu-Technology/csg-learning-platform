# The check is added NOT VALID and validated in a second transaction, so no table
# scan runs under an exclusive lock. SET LOCAL keeps the timeouts scoped to each
# transaction for the transaction-mode pooler.
class AddReviewOfferToCohorts < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  CONSTRAINT_NAME = "cohorts_review_offer_allowed".freeze

  def up
    with_timeouts do
      add_column :cohorts, :review_offer, :string unless column_exists?(:cohorts, :review_offer)
      unless check_constraint_exists?(:cohorts, name: CONSTRAINT_NAME)
        add_check_constraint :cohorts, "review_offer IN ('project', 'check_card', 'none')", name: CONSTRAINT_NAME, validate: false
      end
    end

    with_timeouts { validate_check_constraint :cohorts, name: CONSTRAINT_NAME }
  end

  def down
    with_timeouts do
      remove_check_constraint :cohorts, name: CONSTRAINT_NAME if check_constraint_exists?(:cohorts, name: CONSTRAINT_NAME)
      remove_column :cohorts, :review_offer if column_exists?(:cohorts, :review_offer)
    end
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
