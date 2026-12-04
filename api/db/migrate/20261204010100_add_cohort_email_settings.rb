class AddCohortEmailSettings < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    add_column :school_settings, :cohort_email_reply_to, :string, limit: 254
    add_column :school_settings, :cohort_email_defaults, :jsonb, default: {}, null: false
    add_check_constraint :school_settings,
      "cohort_email_reply_to IS NULL OR (char_length(cohort_email_reply_to::text) <= 254 AND cohort_email_reply_to::text ~ '^[^@[:space:]]+@[^@[:space:]]+$')",
      name: "chk_school_settings_cohort_email_reply_to_format"
  end

  def down
    set_timeouts
    execute <<~SQL
      UPDATE school_settings
      SET features = features - 'cohort_emails'
      WHERE features ? 'cohort_emails'
    SQL
    remove_check_constraint :school_settings, name: "chk_school_settings_cohort_email_reply_to_format"
    remove_column :school_settings, :cohort_email_defaults
    remove_column :school_settings, :cohort_email_reply_to
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
