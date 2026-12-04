class AddCohortEmailActivationAndPreference < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    add_column :school_settings, :cohort_email_activation_version, :integer, default: 0, null: false
    add_check_constraint :school_settings, "cohort_email_activation_version >= 0",
      name: "chk_school_settings_cohort_email_activation_version"
    add_column :school_memberships, :optional_cohort_email_enabled, :boolean
  end

  def down
    set_timeouts

    remove_column :school_memberships, :optional_cohort_email_enabled
    remove_check_constraint :school_settings, name: "chk_school_settings_cohort_email_activation_version"
    remove_column :school_settings, :cohort_email_activation_version
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
