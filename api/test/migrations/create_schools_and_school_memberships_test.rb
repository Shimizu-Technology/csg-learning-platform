require "test_helper"
require Rails.root.join("db/migrate/20261129130000_create_schools_and_school_memberships").to_s
require Rails.root.join("db/migrate/20261129220000_add_teaching_spine_ownership_columns").to_s
require Rails.root.join("db/migrate/20261129220100_index_teaching_spine_ownership").to_s
require Rails.root.join("db/migrate/20261129220200_constrain_teaching_spine_ownership").to_s
require Rails.root.join("db/migrate/20261129230000_add_file_and_recording_ownership_schema").to_s
require Rails.root.join("db/migrate/20261129230100_index_file_and_recording_ownership").to_s
require Rails.root.join("db/migrate/20261129230200_constrain_file_and_recording_ownership").to_s
require Rails.root.join("db/migrate/20261129231000_add_curriculum_authoring_ownership_columns").to_s
require Rails.root.join("db/migrate/20261129231100_index_curriculum_authoring_ownership").to_s
require Rails.root.join("db/migrate/20261129231200_constrain_curriculum_authoring_ownership").to_s
require Rails.root.join("db/migrate/20261130021200_constrain_grading_learner_work_and_support_ownership").to_s
require Rails.root.join("db/migrate/20261130022000_add_communications_ownership_columns").to_s
require Rails.root.join("db/migrate/20261130022100_index_communications_ownership").to_s
require Rails.root.join("db/migrate/20261130022200_constrain_communications_ownership").to_s
require Rails.root.join("db/migrate/20261130060000_add_completion_claimed_at_to_s3_object_grants").to_s
require Rails.root.join("db/migrate/20261130110000_add_site_url_to_schools").to_s
require Rails.root.join("db/migrate/20261130120000_scope_school_settings_to_schools").to_s
require Rails.root.join("db/migrate/20261130150000_add_observer_membership_and_access_audits").to_s
require Rails.root.join("db/migrate/20261201070000_add_school_to_content_reports").to_s
require Rails.root.join("db/migrate/20261201010000_create_school_mail_delivery_tracking").to_s
require Rails.root.join("db/migrate/20261201011000_create_school_mail_suppression_reversals").to_s
require Rails.root.join("db/migrate/20261201080000_add_school_to_course_purchases").to_s
require Rails.root.join("db/migrate/20261201100000_create_school_audit_events").to_s
require Rails.root.join("db/migrate/20261201110000_require_school_for_channels_in_owned_workspaces").to_s
require Rails.root.join("db/migrate/20261201140000_constrain_mutable_staff_attribution").to_s
require Rails.root.join("db/migrate/20261201150000_create_school_delivery_signals_and_send_holds").to_s
require Rails.root.join("db/migrate/20261203010000_create_observer_acknowledgements").to_s
require Rails.root.join("db/migrate/20261203020000_create_attendance_records").to_s
require Rails.root.join("db/migrate/20261204010100_add_cohort_email_settings").to_s
require Rails.root.join("db/migrate/20261204010200_create_cohort_email_template_versions").to_s
require Rails.root.join("db/migrate/20261204010300_create_cohort_email_configurations").to_s
require Rails.root.join("db/migrate/20261204030100_create_class_templates").to_s
require Rails.root.join("db/migrate/20261204120000_create_learning_skip_dates_and_adjustments").to_s
require Rails.root.join("db/migrate/20261204132100_create_calendar_subscriptions").to_s
require Rails.root.join("db/migrate/20261204152000_validate_cohorts_class_template_foreign_key").to_s
require Rails.root.join("db/migrate/20261205010300_create_cohort_email_role_assignments").to_s
require Rails.root.join("db/migrate/20261205010400_add_cohort_email_activation_and_preference").to_s
require Rails.root.join("db/migrate/20261205020000_create_cohort_email_dispatch_controls").to_s
require Rails.root.join("db/migrate/20261205030000_create_cohort_email_schedule_revisions").to_s
require Rails.root.join("db/migrate/20261205040000_create_cohort_email_trigger_events").to_s
require Rails.root.join("db/migrate/20261205050000_create_cohort_email_occurrences").to_s
require Rails.root.join("db/migrate/20261205060000_create_cohort_email_recipient_deliveries").to_s
require Rails.root.join("db/migrate/20261205070000_create_cohort_email_attention_items").to_s
require Rails.root.join("db/migrate/20261206010000_create_ai_foundation_tables").to_s
require Rails.root.join("db/migrate/20261206020000_create_study_helper_test_cohorts").to_s
require Rails.root.join("db/migrate/20261206030000_create_study_helper_readiness").to_s
require Rails.root.join("db/migrate/20261206140000_create_study_helper_gate_records").to_s
require Rails.root.join("db/migrate/20261207011500_create_ai_grading_tables").to_s
require Rails.root.join("db/migrate/20261207120000_create_study_helper_conversations").to_s
require Rails.root.join("db/migrate/20261207180000_create_study_helper_ladder_records").to_s
require Rails.root.join("db/migrate/20261208010000_add_study_helper_worrying_alerts").to_s
require Rails.root.join("db/migrate/20261208010100_validate_study_helper_flags_alert_constraints").to_s
require Rails.root.join("db/migrate/20261209010000_create_study_helper_review_marks").to_s
require Rails.root.join("db/migrate/20261209020000_create_study_helper_help_request_links").to_s
require Rails.root.join("db/migrate/20261209020100_validate_study_helper_help_request_link_keys").to_s
require Rails.root.join("db/migrate/20261209030000_allow_study_helper_thread_message_source").to_s
require Rails.root.join("db/migrate/20261209030100_validate_study_helper_thread_message_source").to_s
require Rails.root.join("db/migrate/20270101010000_create_recording_shares_and_plays").to_s

class CreateSchoolsAndSchoolMembershipsTest < ActiveSupport::TestCase
  setup do
    # Warm the current schema and the bootstrap SELECT before changing its shape.
    assert_includes School.column_names, "site_url"
    School.find_by(id: School::CSG_ID)
    # Roll back later references inside the test transaction before exercising
    # the original migration in isolation. The real rollback follows the same order.
    connection.drop_table :course_payment_events
    connection.drop_table :course_payment_attempts
    connection.remove_column :cohorts, :checkout_test_student_id
    [
      CreateRecordingSharesAndPlays,
      ValidateStudyHelperThreadMessageSource,
      AllowStudyHelperThreadMessageSource,
      ValidateStudyHelperHelpRequestLinkKeys,
      CreateStudyHelperHelpRequestLinks,
      CreateStudyHelperReviewMarks,
      ValidateStudyHelperFlagsAlertConstraints,
      AddStudyHelperWorryingAlerts,
      CreateStudyHelperLadderRecords,
      CreateStudyHelperConversations,
      CreateAiGradingTables,
      CreateStudyHelperGateRecords,
      CreateStudyHelperReadiness,
      CreateStudyHelperTestCohorts,
      CreateAiFoundationTables,
      CreateCohortEmailAttentionItems,
      CreateCohortEmailRecipientDeliveries,
      CreateCohortEmailOccurrences,
      CreateCohortEmailTriggerEvents,
      CreateCohortEmailScheduleRevisions,
      CreateCohortEmailDispatchControls,
      AddCohortEmailActivationAndPreference,
      CreateCohortEmailRoleAssignments,
      ValidateCohortsClassTemplateForeignKey,
      CreateCalendarSubscriptions,
      CreateLearningSkipDatesAndAdjustments,
      CreateClassTemplates,
      CreateCohortEmailConfigurations,
      CreateCohortEmailTemplateVersions,
      AddCohortEmailSettings,
      CreateAttendanceRecords,
      CreateObserverAcknowledgements,
      CreateSchoolDeliverySignalsAndSendHolds,
      ConstrainMutableStaffAttribution,
      RequireSchoolForChannelsInOwnedWorkspaces,
      CreateSchoolAuditEvents,
      AddSchoolToCoursePurchases,
      AddSchoolToContentReports,
      CreateSchoolMailSuppressionReversals,
      CreateSchoolMailDeliveryTracking,
      AddObserverMembershipAndAccessAudits,
      ScopeSchoolSettingsToSchools,
      AddSiteUrlToSchools,
      AddCompletionClaimedAtToS3ObjectGrants,
      ConstrainCommunicationsOwnership,
      IndexCommunicationsOwnership,
      AddCommunicationsOwnershipColumns,
      ConstrainGradingLearnerWorkAndSupportOwnership,
      ConstrainCurriculumAuthoringOwnership,
      IndexCurriculumAuthoringOwnership,
      AddCurriculumAuthoringOwnershipColumns,
      ConstrainFileAndRecordingOwnership,
      IndexFileAndRecordingOwnership,
      AddFileAndRecordingOwnershipSchema,
      ConstrainTeachingSpineOwnership,
      IndexTeachingSpineOwnership,
      AddTeachingSpineOwnershipColumns
    ].each do |klass|
      klass.new.tap { |migration| migration.verbose = false }.migrate(:down)
    end
    reset_cache
  end

  teardown { reset_cache }

  test "add, roll back and re-add without touching existing people" do
    user = User.create!(clerk_id: "migration_schools", email: "migration-schools@example.com", role: :instructor)
    before = User.where(id: user.id).pick(:role, :updated_at)

    migrate_school_schema(:down)
    assert_not connection.table_exists?(:schools)
    assert_not connection.table_exists?(:school_memberships)

    migrate_school_schema(:up)
    assert_equal 0, School.count, "the migration writes no school rows"
    assert_equal 0, SchoolMembership.count
    assert connection.index_exists?(:schools, :slug, unique: true)
    assert connection.index_exists?(:school_memberships, [ :school_id, :user_id ], unique: true)
    %w[schools_csg_is_id_1 schools_slug_format schools_name_present schools_time_zone_present].each do |name|
      assert connection.check_constraint_exists?(:schools, name: name), name
    end
    %w[school_memberships_role_valid school_memberships_state_valid].each do |name|
      assert connection.check_constraint_exists?(:school_memberships, name: name), name
    end
    assert connection.foreign_key_exists?(:school_memberships, :schools)
    assert connection.foreign_key_exists?(:school_memberships, :users)
    assert_equal 2, connection.select_value("SELECT start_value FROM pg_sequences WHERE sequencename = 'schools_id_seq'")
    assert_operator School.create!(name: "Synthetic", slug: "synthetic", time_zone: "UTC").id, :>=, 2
    assert_equal before, User.where(id: user.id).pick(:role, :updated_at)

    assert_equal "created", CsgSchoolBootstrap.new(apply: true).run[:status]
    assert_equal 1, School.csg.id
  end

  test "re-running up on an existing table fails instead of accepting it" do
    assert_raises(ActiveRecord::StatementInvalid) { connection.transaction(requires_new: true) { migration.migrate(:up) } }
  end

  test "rollback refuses while memberships or non-CSG schools exist and allows a CSG-only table" do
    CsgSchoolBootstrap.new(apply: true).run
    demo = School.create!(name: "Synthetic demo", slug: "synthetic-demo", time_zone: "America/Chicago")
    user = User.create!(clerk_id: "migration_schools_member", email: "migration-schools-member@example.com")
    membership = School.csg.school_memberships.create!(user: user, role: "student")

    error = assert_raises(StandardError) { connection.transaction(requires_new: true) { migration.migrate(:down) } }
    assert_includes error.message, "school_memberships has rows"
    membership.destroy!

    error = assert_raises(StandardError) { connection.transaction(requires_new: true) { migration.migrate(:down) } }
    assert_includes error.message, "schools other than CSG exist"
    demo.destroy!

    migrate_school_schema(:down)
    assert_not connection.table_exists?(:schools)

    migrate_school_schema(:up)
    assert_equal "created", CsgSchoolBootstrap.new(apply: true).run[:status]
  end

  private

  def migrate_school_schema(direction)
    migration.migrate(direction)
  ensure
    reset_cache
  end

  def migration
    CreateSchoolsAndSchoolMemberships.new.tap { |migration| migration.verbose = false }
  end

  def connection
    ActiveRecord::Base.connection
  end

  def reset_cache
    # Discard prepared SELECT plans before models read a different column shape.
    ActiveRecord::Base.connection_handler.connection_pool_list.each { |pool| pool.with_connection(&:clear_cache!) }
    [ School, SchoolMembership, SchoolSetting, SchoolAuditEvent, RecordingPlay, RecordingShare, User ].each(&:reset_column_information)
    ActiveRecord::Base.connection.schema_cache.clear_data_source_cache!("school_audit_events")
    User.instance_variable_set(:@user_foreign_key_references, nil)
  end
end
