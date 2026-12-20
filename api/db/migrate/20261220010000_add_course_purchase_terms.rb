class AddCoursePurchaseTerms < ActiveRecord::Migration[8.1]
  def change
    reversible { |direction| direction.up { set_timeouts } }
    add_column :cohorts, :purchase_terms_text, :text
    add_column :cohorts, :purchase_terms_version, :string
    add_column :course_purchases, :purchase_terms_acceptance, :jsonb
    reversible { |direction| direction.down { set_timeouts } }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
