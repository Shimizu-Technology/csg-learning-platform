class ConstrainMutableStaffAttribution < ActiveRecord::Migration[8.1]
  # Historical actors remain attributable after staff leave. Support owners
  # and meeting config hosts can also outlive membership while staff reassign
  # or close records. Activated writes check eligibility in the application.
  # NOT VALID still checks new writes, so a membership FK would break flag-off
  # CSG for global staff without membership, including on stamped rows.
  #
  # OK B: validate these user keys after the #453 membership backfill and
  # #467 legacy ownership stamp, using the ownership validation plan.
  USER_EDGES = {
    submissions: { graded_by_id: nil },
    submission_audit_reviews: { reviewed_by_id: :nullify },
    submission_grade_suggestions: { decided_by_id: :nullify },
    help_requests: { owner_id: nil },
    interventions: { owner_id: nil },
    recovery_plans: { owner_id: nil },
    learner_extensions: { granted_by_id: nil },
    private_meeting_configs: { instructor_id: nil }
  }.freeze

  def up
    replace_user_keys(validate: false, deferrable: :immediate)
  end

  def down
    replace_user_keys(validate: true, deferrable: false)
  end

  private

  def replace_user_keys(validate:, deferrable:)
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    USER_EDGES.each do |table, edges|
      edges.each do |column, on_delete|
        key = foreign_keys(table).find { |fk| fk.to_table == "users" && fk.column == column.to_s }
        remove_foreign_key table, name: key.name
        add_foreign_key table, :users, column: column, name: key.name,
          on_delete: on_delete, validate: validate, deferrable: deferrable
      end
    end
  end
end
