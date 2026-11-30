class AddGradingLearnerWorkAndSupportOwnershipColumns < ActiveRecord::Migration[8.1]
  SCHOOL_TABLES = %i[
    submissions submission_criterion_results submission_audit_reviews submission_grade_suggestions
    feedback_snippets progresses knowledge_check_attempts
    enrollment_restarts learner_extensions learning_plans learning_plan_revisions learner_nudges
    help_requests help_request_replies interventions intervention_notes
    recovery_plans recovery_plan_check_ins
    office_hours private_meeting_configs private_meeting_slots
    private_meeting_bookings private_meeting_booking_events
  ].freeze
  CURRICULUM_KEY_TABLES = %i[
    submissions submission_audit_reviews submission_grade_suggestions
    progresses knowledge_check_attempts learner_extensions
  ].freeze
  RUBRIC_KEY_TABLES = %i[
    submissions submission_criterion_results
  ].freeze
  LATER_VERSIONS = %w[20261130021100 20261130021200].freeze

  def up
    set_timeouts
    SCHOOL_TABLES.each { |table| add_column table, :school_id, :bigint unless column_exists?(table, :school_id) }
    CURRICULUM_KEY_TABLES.each { |table| add_column table, :curriculum_id, :bigint unless column_exists?(table, :curriculum_id) }
    RUBRIC_KEY_TABLES.each { |table| add_column table, :rubric_id, :bigint unless column_exists?(table, :rubric_id) }
    add_column :private_meeting_slots, :cohort_id, :bigint unless column_exists?(:private_meeting_slots, :cohort_id)

    unless table_exists?(:submission_grade_notification_intents)
      create_table :submission_grade_notification_intents do |t|
        t.bigint :school_id, null: false
        t.bigint :submission_id, null: false
        t.bigint :recipient_id, null: false
        t.bigint :notification_id
        t.integer :push_attempts, default: 0, null: false
        t.string :push_error
        t.datetime :push_available_at
        t.datetime :web_push_attempted_at
        t.datetime :expo_push_attempted_at
        t.string :grade_version, null: false
        t.string :status, default: "pending", null: false
        t.integer :attempts, default: 0, null: false
        t.string :email_status, default: "not_required", null: false
        t.integer :email_attempts, default: 0, null: false
        t.datetime :email_first_attempted_at
        t.datetime :email_available_at
        t.string :email_error
        t.datetime :dispatched_at
        t.text :last_error
        t.timestamps
      end
    end
  end

  def down
    set_timeouts
    assert_later_migrations_rolled_back!
    assert_no_dependent_foreign_keys!
    assert_no_pending_notification_intents!
    drop_table :submission_grade_notification_intents, if_exists: true
    remove_column :private_meeting_slots, :cohort_id if column_exists?(:private_meeting_slots, :cohort_id)
    RUBRIC_KEY_TABLES.reverse_each { |table| remove_column table, :rubric_id if column_exists?(table, :rubric_id) }
    CURRICULUM_KEY_TABLES.reverse_each { |table| remove_column table, :curriculum_id if column_exists?(table, :curriculum_id) }
    SCHOOL_TABLES.reverse_each { |table| remove_column table, :school_id if column_exists?(table, :school_id) }
  end

  private

  def assert_later_migrations_rolled_back!
    return unless table_exists?(:schema_migrations)

    quoted = LATER_VERSIONS.map { |version| connection.quote(version) }.join(", ")
    applied = connection.select_values(
      "SELECT version FROM schema_migrations WHERE version IN (#{quoted}) ORDER BY version DESC"
    )
    return if applied.empty?

    raise ActiveRecord::IrreversibleMigration,
      "Cannot roll back #{self.class.name}: later grading/support ownership migrations are still applied (#{applied.join(', ')}). " \
      "Roll back newer Wave 2 migrations newest-first before rolling back VERSION=20261130021000."
  end

  def assert_no_dependent_foreign_keys!
    columns = SCHOOL_TABLES.map { |table| [ table, :school_id ] } +
      CURRICULUM_KEY_TABLES.map { |table| [ table, :curriculum_id ] } +
      RUBRIC_KEY_TABLES.map { |table| [ table, :rubric_id ] } +
      [ [ :private_meeting_slots, :cohort_id ] ]
    targets = columns.map do |table, column|
      "(to_regclass(#{connection.quote(table.to_s)}), #{connection.quote(column.to_s)})"
    end.join(", ")
    dependents = connection.select_values(<<~SQL.squish)
      SELECT DISTINCT con.conname
      FROM pg_constraint con
      JOIN pg_depend dep ON dep.objid = con.oid AND dep.classid = 'pg_constraint'::regclass
      LEFT JOIN pg_attribute attr ON attr.attrelid = dep.refobjid AND attr.attnum = dep.refobjsubid
      WHERE con.contype = 'f' AND dep.refclassid = 'pg_class'::regclass
        AND ((dep.refobjid, attr.attname) IN (#{targets})
          OR con.confrelid = to_regclass('submission_grade_notification_intents'))
      ORDER BY con.conname
    SQL
    return if dependents.empty?

    raise ActiveRecord::IrreversibleMigration,
      "Cannot roll back #{self.class.name}: foreign keys still depend on these columns (#{dependents.join(', ')}). " \
      "Roll back newer Wave 2 migrations newest-first."
  end

  def assert_no_pending_notification_intents!
    return unless table_exists?(:submission_grade_notification_intents)

    execute "LOCK TABLE submission_grade_notification_intents IN SHARE ROW EXCLUSIVE MODE"
    pending = connection.select_value(<<~SQL.squish).to_i
      SELECT count(*) FROM submission_grade_notification_intents
      WHERE status = 'pending'
        OR (status = 'sent' AND (email_status = 'pending' OR push_available_at IS NOT NULL))
    SQL
    return if pending.zero?

    raise ActiveRecord::IrreversibleMigration,
      "Cannot roll back VERSION=20261130021000: #{pending} grade notification intent(s) still have pending delivery. " \
      "Drain or reconcile them before dropping the intent table."
  end

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
