class AddSchoolToCoursePurchases < ActiveRecord::Migration[8.1]
  def change
    reversible { |direction| direction.up { set_timeouts } }
    add_reference :course_purchases, :school, null: true, foreign_key: { name: "fk_course_purchases_school", validate: false }
    reversible { |direction| direction.down { set_timeouts } }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
