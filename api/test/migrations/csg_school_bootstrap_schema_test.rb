require "test_helper"

# Bootstrap cases that change the schema inside the test transaction. They live
# under test/migrations so the pooler suite runs them on a direct connection.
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

class CsgSchoolBootstrapSchemaTest < ActiveSupport::TestCase
  teardown { reset_cache }

  test "a partial schema with schools but no memberships is refused as schema_not_ready" do
    roll_back_school_ownership
    connection.drop_table :school_memberships
    reset_cache

    error = assert_raises(CsgSchoolBootstrap::Refused) { CsgSchoolBootstrap.new(apply: true).run }

    assert_equal "schema_not_ready", error.reason
    assert_includes error.message, "school_memberships"
    assert_equal 0, School.count, "the transaction is still usable and nothing was written"
  end

  test "a missing guard constraint is refused as schema_not_ready" do
    connection.remove_check_constraint :schools, name: CsgSchoolBootstrap::REQUIRED_CONSTRAINT

    error = assert_raises(CsgSchoolBootstrap::Refused) { CsgSchoolBootstrap.new(apply: true).run }

    assert_equal "schema_not_ready", error.reason
    assert_includes error.message, "guard_constraint"
    assert_equal 0, School.count
  end

  test "missing tables are refused as schema_not_ready" do
    roll_back_school_ownership
    connection.drop_table :school_memberships
    connection.drop_table :schools
    reset_cache

    error = assert_raises(CsgSchoolBootstrap::Refused) { CsgSchoolBootstrap.new.run }

    assert_equal "schema_not_ready", error.reason
    assert_equal 1, connection.select_value("SELECT 1"), "the transaction is still usable"
  end

  test "another school holding ID 1 or the csg slug is refused when the guard constraint is bypassed" do
    connection.remove_check_constraint :schools, name: CsgSchoolBootstrap::REQUIRED_CONSTRAINT
    unchecked = Class.new(CsgSchoolBootstrap) { define_method(:check_schema!) { } }
    now = Time.current

    School.insert!({ id: 1, name: "Lookalike", slug: "csg-lookalike", time_zone: "Pacific/Guam", created_at: now, updated_at: now })
    error = assert_raises(CsgSchoolBootstrap::Refused) { unchecked.new(apply: true).run }
    assert_equal "id_taken", error.reason

    School.where(id: 1).delete_all
    School.insert!({ id: 9, name: "Lookalike", slug: "csg", time_zone: "Pacific/Guam", created_at: now, updated_at: now })
    error = assert_raises(CsgSchoolBootstrap::Refused) { unchecked.new(apply: true).run }
    assert_equal "slug_taken", error.reason
    assert_equal [ 9 ], School.pluck(:id)
  end

  private

  # The incomplete bootstrap schema predates Wave 2 ownership references.
  def roll_back_school_ownership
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
  end

  def connection
    ActiveRecord::Base.connection
  end

  # Dropped tables would otherwise linger in memoized FK and column caches.
  def reset_cache
    ActiveRecord::Base.connection_handler.connection_pool_list.each { |pool| pool.with_connection(&:clear_cache!) }
    [ School, SchoolMembership, SchoolSetting, SchoolAuditEvent, RecordingPlay, RecordingShare, User ].each(&:reset_column_information)
    ActiveRecord::Base.connection.schema_cache.clear_data_source_cache!("school_audit_events")
    User.instance_variable_set(:@user_foreign_key_references, nil)
  end
end
