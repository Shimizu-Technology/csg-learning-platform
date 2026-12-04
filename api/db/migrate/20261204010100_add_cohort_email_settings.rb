class AddCohortEmailSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :school_settings, :cohort_email_reply_to, :string, limit: 254
    add_column :school_settings, :cohort_email_defaults, :jsonb, default: {}, null: false
    add_check_constraint :school_settings,
      "cohort_email_reply_to IS NULL OR (char_length(cohort_email_reply_to::text) <= 254 AND cohort_email_reply_to::text ~ '^[^@[:space:]]+@[^@[:space:]]+$')",
      name: "chk_school_settings_cohort_email_reply_to_format"

    reversible do |direction|
      direction.down do
        execute <<~SQL
          UPDATE school_settings
          SET features = features - 'cohort_emails'
          WHERE features ? 'cohort_emails'
        SQL
      end
    end
  end
end
