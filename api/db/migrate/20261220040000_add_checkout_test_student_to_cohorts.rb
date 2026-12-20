class AddCheckoutTestStudentToCohorts < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEX_NAME = "index_cohorts_on_checkout_test_student_id"
  USER_KEY = "fk_cohorts_checkout_test_student"
  MEMBERSHIP_KEY = "fk_cohorts_checkout_test_membership"
  DELIVERY_CHECK = "cohorts_test_student_self_paced"

  def up
    # One change per transaction, so no step holds one table while it waits for another.
    with_timeouts { add_column :cohorts, :checkout_test_student_id, :bigint, if_not_exists: true }
    with_timeouts do
      unless foreign_key_exists?(:cohorts, name: USER_KEY)
        add_foreign_key :cohorts, :users, column: :checkout_test_student_id, name: USER_KEY, validate: false
      end
    end
    with_timeouts do
      unless foreign_key_exists?(:cohorts, name: MEMBERSHIP_KEY)
        add_foreign_key :cohorts, :school_memberships, column: %i[school_id checkout_test_student_id],
          primary_key: %i[school_id user_id], name: MEMBERSHIP_KEY, validate: false
      end
    end
    with_timeouts do
      unless check_constraint_exists?(:cohorts, name: DELIVERY_CHECK)
        add_check_constraint :cohorts, "checkout_test_student_id IS NULL OR (course_delivery = 'self_paced' AND cohort_type <> 2)",
          name: DELIVERY_CHECK, validate: false
      end
    end

    with_timeouts { validate_foreign_key :cohorts, name: USER_KEY }
    with_timeouts { validate_foreign_key :cohorts, name: MEMBERSHIP_KEY }
    with_timeouts { validate_check_constraint :cohorts, name: DELIVERY_CHECK }

    unless index_exists?(:cohorts, :checkout_test_student_id, name: INDEX_NAME, valid: true)
      remove_index :cohorts, name: INDEX_NAME, if_exists: true, algorithm: :concurrently
      add_index :cohorts, :checkout_test_student_id, name: INDEX_NAME,
        where: "checkout_test_student_id IS NOT NULL", algorithm: :concurrently
    end
  end

  def down
    with_timeouts { remove_column :cohorts, :checkout_test_student_id, if_exists: true }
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
