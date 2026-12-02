class ConstrainMutableStaffAttribution < ActiveRecord::Migration[8.1]
  # Revocation retains the membership row, so former staff remain attributable.
  # Apply after #453 backfills CSG memberships and #467 stamps legacy ownership.
  # NOT VALID enforces new writes immediately. MATCH SIMPLE exempts legacy rows
  # with NULL school_id and rows with no actor. Validate in the OK B window.
  MEMBER_EDGES = {
    submissions: [ :graded_by_id, "fk_submissions_graded_by_membership" ],
    submission_audit_reviews: [ :reviewed_by_id, "fk_submission_audit_reviews_reviewed_by_membership" ],
    submission_grade_suggestions: [ :decided_by_id, "fk_submission_grade_suggestions_decided_by_membership" ],
    help_requests: [ :owner_id, "fk_help_requests_owner_membership" ],
    interventions: [ :owner_id, "fk_interventions_owner_membership" ],
    recovery_plans: [ :owner_id, "fk_recovery_plans_owner_membership" ],
    learner_extensions: [ :granted_by_id, "fk_learner_extensions_granted_by_membership" ],
    private_meeting_configs: [ :instructor_id, "fk_pm_configs_instructor_membership" ]
  }.freeze

  def up
    set_timeouts
    MEMBER_EDGES.each do |table, (column, name)|
      add_foreign_key table, :school_memberships, column: [ :school_id, column ],
        primary_key: %i[school_id user_id], name: name, validate: false
    end
  end

  def down
    set_timeouts
    MEMBER_EDGES.each do |table, (_, name)|
      remove_foreign_key table, name: name
    end
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
