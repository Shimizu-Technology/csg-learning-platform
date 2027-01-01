require "test_helper"
require "open3"
require "pg"
require "tempfile"
require "uri"

# Always local and disposable, even when the enclosing suite runs via PgBouncer.
class MigrationDatabaseProcessTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    url = URI.parse(ENV.fetch("MIGRATION_PROCESS_TEST_DATABASE_URL", "postgresql://postgres:postgres@127.0.0.1:5432/postgres"))
    raise "Migration process tests require local PostgreSQL" unless %w[postgres postgresql].include?(url.scheme) && %w[127.0.0.1 localhost].include?(url.host)
    prefix = url.path.delete_prefix("/")
    prefix = "csg_pooler_safety_process" unless prefix.match?(/\Acsg_[a-z0-9_]{1,32}\z/)
    @database = "#{prefix}_#{SecureRandom.hex(8)}"
    url.path = "/postgres"
    url.query = nil
    maintenance_url = url.to_s
    url.path = "/#{@database}"
    @url = url.to_s
    @env = { "RAILS_ENV" => "production", "SECRET_KEY_BASE" => "local-test-only-" * 8,
      "DATABASE_URL" => @url + "?pgbouncer=TRUE", "PRIMARY_DATABASE_URL" => @url + "?pgbouncer=TRUE", "MIGRATION_DATABASE_URL" => nil,
      "RAILS_LOG_LEVEL" => "fatal", "AWS_S3_BUCKET" => "", "AWS_ACCESS_KEY_ID" => "", "AWS_SECRET_ACCESS_KEY" => "" }
    assert_disposable_database!
    @admin = PG.connect(maintenance_url)
    @admin.exec("CREATE DATABASE #{@database}")
    @database_owned = true
  end

  teardown do
    if @database_owned
      assert_disposable_database!
      @admin.exec("DROP DATABASE #{@database} WITH (FORCE)")
    end
  ensure
    @admin&.close
  end

  test "real production prepare with valid secret uses direct locked connection" do
    @env["MIGRATION_DATABASE_URL"] = @url
    prepare_and_check(locks: true)
  end

  test "real production prepare rejects mismatched secret before schema load or seeds" do
    @env["MIGRATION_DATABASE_URL"] = @url.sub(@database, "postgres")
    _out, err, status = run_rails("db:prepare")
    refute status.success?
    assert_includes err, "Migration blocked"
    refute_includes err, @database
    with_probe_database do |db|
      assert_nil db.exec("SELECT to_regclass('public.schema_migrations')").getvalue(0, 0)
    end
  end

  test "real production prepare without secret warns and disables migration locks only" do
    prepare_and_check(locks: false)
  end

  test "production activation requires the school-scoped Drive delivery seam" do
    _out, err, status = run_rails("runner", "abort unless SchoolContext.enabled?", extra_env: { "ACTIVE_SCHOOL_SLUGS" => "csg" })
    assert status.success?, err

    script = <<~'RUBY'
      NotificationDeliveryService.singleton_class.undef_method(:cohort_file_for_school)
      ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
      DriveNotificationDispatch.ensure_activation_ready!
    RUBY
    _out, err, status = run_rails("runner", script, extra_env: { "ACTIVE_SCHOOL_SLUGS" => nil })
    refute status.success?
    assert_includes err, "ACTIVE_SCHOOL_SLUGS requires scoped Drive notifications"
  end

  CLAIM_LEASE_VERSION = "20261130060000"
  SITE_URL_VERSION = "20261130110000"
  SCHOOL_SETTINGS_VERSION = "20261130120000"
  OBSERVER_VERSION = "20261130150000"
  MAIL_DELIVERY_VERSION = "20261201010000"
  MAIL_RECOVERY_VERSION = "20261201011000"
  INVITATION_VERSIONS = %w[20261201040000 20261201040100].freeze
  CONTENT_REPORT_SCHOOL_VERSION = "20261201070000"
  COURSE_PURCHASE_SCHOOL_VERSION = "20261201080000"
  AUDIT_LEDGER_VERSION = "20261201100000"
  CHANNEL_SCHOOL_VERSION = "20261201110000"
  MUTABLE_ATTRIBUTION_VERSION = "20261201140000"
  SEND_BUDGET_VERSION = "20261201150000"
  ATTENDANCE_VERSION = "20261203020000"
  COHORT_EMAIL_SETTINGS_VERSION = "20261204010100"
  COHORT_EMAIL_TEMPLATES_VERSION = "20261204010200"
  COHORT_EMAIL_CONFIGURATIONS_VERSION = "20261204010300"
  CLASS_TEMPLATES_VERSION = "20261204030100"
  LEARNING_SKIP_DATES_VERSION = "20261204120000"
  CALENDAR_SUBSCRIPTIONS_VERSION = "20261204132100"
  VALIDATE_COHORTS_CLASS_TEMPLATE_FK_VERSION = "20261204152000"
  COHORT_EMAIL_ROLE_ASSIGNMENTS_VERSION = "20261205010300"
  COHORT_EMAIL_ACTIVATION_AND_PREFERENCE_VERSION = "20261205010400"
  COHORT_EMAIL_DISPATCH_CONTROLS_VERSION = "20261205020000"
  COHORT_EMAIL_SCHEDULE_REVISIONS_VERSION = "20261205030000"
  COHORT_EMAIL_TRIGGER_EVENTS_VERSION = "20261205040000"
  COHORT_EMAIL_OCCURRENCES_VERSION = "20261205050000"
  COHORT_EMAIL_RECIPIENT_DELIVERIES_VERSION = "20261205060000"
  COHORT_EMAIL_ATTENTION_ITEMS_VERSION = "20261205070000"
  STUDY_HELPER_TEST_COHORTS_VERSION = "20261206020000"
  STUDY_HELPER_GATE_RECORDS_VERSION = "20261206140000"
  STUDY_HELPER_CONVERSATIONS_VERSION = "20261207120000"
  STUDY_HELPER_LADDER_RECORDS_VERSION = "20261207180000"
  STUDY_HELPER_WORRYING_ALERTS_VERSION = "20261208010000"
  STUDY_HELPER_ALERT_CONSTRAINTS_VERSION = "20261208010100"
  STUDY_HELPER_REVIEW_MARKS_VERSION = "20261209010000"
  STUDY_HELPER_HELP_REQUEST_LINKS_VERSION = "20261209020000"
  STUDY_HELPER_HELP_REQUEST_LINK_KEYS_VERSION = "20261209020100"
  STUDY_HELPER_THREAD_MESSAGE_SOURCE_VERSION = "20261209030000"
  STUDY_HELPER_THREAD_MESSAGE_SOURCE_VALIDATE_VERSION = "20261209030100"
  COURSE_PAYMENT_ATTEMPTS_VERSION = "20261220050000"

  COHORT_EMAIL_HISTORY_VERSIONS = [
    COHORT_EMAIL_SCHEDULE_REVISIONS_VERSION, COHORT_EMAIL_TRIGGER_EVENTS_VERSION, COHORT_EMAIL_OCCURRENCES_VERSION,
    COHORT_EMAIL_RECIPIENT_DELIVERIES_VERSION, COHORT_EMAIL_ATTENTION_ITEMS_VERSION
  ].freeze

  WAVE2_VERSIONS = %w[
    20261129220000 20261129220100 20261129220200
    20261129230000 20261129230100 20261129230200
    20261129231000 20261129231100 20261129231200
    20261130021000 20261130021100 20261130021200
    20261130022000 20261130022100 20261130022200
  ].concat([ CLAIM_LEASE_VERSION, SITE_URL_VERSION, SCHOOL_SETTINGS_VERSION, OBSERVER_VERSION, MAIL_DELIVERY_VERSION, MAIL_RECOVERY_VERSION ], INVITATION_VERSIONS, [ CONTENT_REPORT_SCHOOL_VERSION, COURSE_PURCHASE_SCHOOL_VERSION, AUDIT_LEDGER_VERSION, CHANNEL_SCHOOL_VERSION, MUTABLE_ATTRIBUTION_VERSION, SEND_BUDGET_VERSION, ATTENDANCE_VERSION, COHORT_EMAIL_SETTINGS_VERSION, COHORT_EMAIL_TEMPLATES_VERSION, COHORT_EMAIL_CONFIGURATIONS_VERSION, CLASS_TEMPLATES_VERSION, LEARNING_SKIP_DATES_VERSION, CALENDAR_SUBSCRIPTIONS_VERSION, VALIDATE_COHORTS_CLASS_TEMPLATE_FK_VERSION, COHORT_EMAIL_ROLE_ASSIGNMENTS_VERSION, COHORT_EMAIL_ACTIVATION_AND_PREFERENCE_VERSION, COHORT_EMAIL_DISPATCH_CONTROLS_VERSION ], COHORT_EMAIL_HISTORY_VERSIONS, [ STUDY_HELPER_TEST_COHORTS_VERSION, STUDY_HELPER_GATE_RECORDS_VERSION, STUDY_HELPER_CONVERSATIONS_VERSION, STUDY_HELPER_LADDER_RECORDS_VERSION,
    STUDY_HELPER_WORRYING_ALERTS_VERSION, STUDY_HELPER_ALERT_CONSTRAINTS_VERSION, STUDY_HELPER_REVIEW_MARKS_VERSION,
    STUDY_HELPER_HELP_REQUEST_LINKS_VERSION, STUDY_HELPER_HELP_REQUEST_LINK_KEYS_VERSION,
    STUDY_HELPER_THREAD_MESSAGE_SOURCE_VERSION, STUDY_HELPER_THREAD_MESSAGE_SOURCE_VALIDATE_VERSION,
    COURSE_PAYMENT_ATTEMPTS_VERSION, "20261220060000", "20270101010000" ]).freeze

  def test_r3_m4_fresh_schema_load_sequence_capture_direct_migration_url_and_reverse_rollback
    @env["MIGRATION_DATABASE_URL"] = @url
    assert_migration_succeeds("db:schema:load")

    capture = <<~'RUBY'
      school = School.find_or_create_by!(slug: "sequence-check", name: "Sequence Check", time_zone: "UTC")
      curriculum = Curriculum.find_or_create_by!(school_id: school.id, name: "Sequence check")
      cohort = Cohort.find_or_create_by!(school_id: school.id, curriculum: curriculum, name: "Sequence check") do |record|
        record.start_date = Date.current
      end
      cohort.with_lock("FOR SHARE") do
        event = CohortEmailTriggerEvent.create!(school: school, cohort: cohort, kind: "first_enrollment",
          recipient_key: "v1:#{"a" * 64}", source_key: "v1:#{"b" * 64}", occurred_at: Time.current,
          capture_seq: CohortEmails::OrderSequence.next_value)
        abort unless event.reload.capture_seq == 1
      end
    RUBY
    assert_migration_succeeds("runner", capture)

    relations = {
      COHORT_EMAIL_DISPATCH_CONTROLS_VERSION => %w[cohort_email_dispatch_controls],
      COHORT_EMAIL_SCHEDULE_REVISIONS_VERSION => %w[cohort_email_order_sequences cohort_email_order_sequences_id_seq cohort_email_schedule_revisions],
      COHORT_EMAIL_TRIGGER_EVENTS_VERSION => %w[cohort_email_trigger_events],
      COHORT_EMAIL_OCCURRENCES_VERSION => %w[cohort_email_occurrences],
      COHORT_EMAIL_RECIPIENT_DELIVERIES_VERSION => %w[cohort_email_recipient_deliveries],
      COHORT_EMAIL_ATTENTION_ITEMS_VERSION => %w[cohort_email_attention_items]
    }
    with_probe_database do |db|
      metadata = <<~SQL
        SELECT data_type, start_value, increment_by, cache_size, last_value
        FROM pg_sequences WHERE schemaname = 'public' AND sequencename = 'cohort_email_order_sequences_id_seq'
      SQL
      assert_equal [ "bigint", "1", "1", "1", "1" ], db.exec(metadata).values.sole
      assert_equal "0", db.exec("SELECT count(*) FROM cohort_email_order_sequences").getvalue(0, 0)
      assert_equal [ "1", "f", "f" ], db.exec("SELECT capture_seq, planned, scrubbed FROM cohort_email_trigger_events").values.sole

      relations.keys.reverse_each do |version|
        assert_migration_succeeds("db:migrate:down", "VERSION=#{version}")
        relations.fetch(version).each do |relation|
          assert_nil db.exec_params("SELECT to_regclass($1)", [ relation ]).getvalue(0, 0)
        end
      end

      assert_migration_succeeds("db:migrate:down", "VERSION=#{COHORT_EMAIL_ACTIVATION_AND_PREFERENCE_VERSION}")
      assert_migration_succeeds("db:migrate:up", "VERSION=#{COHORT_EMAIL_ACTIVATION_AND_PREFERENCE_VERSION}")

      relations.each_key do |version|
        assert_migration_succeeds("db:migrate:up", "VERSION=#{version}")
        relations.fetch(version).each do |relation|
          assert_equal relation, db.exec_params("SELECT to_regclass($1)", [ relation ]).getvalue(0, 0)
        end
      end
      assert_equal [ "bigint", "1", "1", "1", nil ], db.exec(metadata).values.sole
      assert_equal "0", db.exec("SELECT count(*) FROM cohort_email_order_sequences").getvalue(0, 0)
    end
    assert_migration_succeeds("runner", capture)
  end

  test "cohort email activation, preferences and controls round trip on the direct migration connection" do
    @env["MIGRATION_DATABASE_URL"] = @url
    assert_migration_succeeds("db:schema:load")
    assert_migration_succeeds("db:migrate:down", "VERSION=#{COHORT_EMAIL_DISPATCH_CONTROLS_VERSION}")

    with_probe_database do |db|
      assert_nil db.exec("SELECT to_regclass('cohort_email_dispatch_controls')").getvalue(0, 0)
      assert_migration_succeeds("db:migrate:down", "VERSION=#{COHORT_EMAIL_ACTIVATION_AND_PREFERENCE_VERSION}")
      columns = <<~SQL
        SELECT column_name FROM information_schema.columns
        WHERE table_schema = 'public' AND
          ((table_name = 'school_settings' AND column_name = 'cohort_email_activation_version') OR
           (table_name = 'school_memberships' AND column_name = 'optional_cohort_email_enabled'))
      SQL
      assert_empty db.exec(columns).values

      db.exec(<<~SQL)
        INSERT INTO schools (id, name, slug, time_zone, created_at, updated_at)
        VALUES (42, 'Storage Test School', 'storage-test-school', 'UTC', NOW(), NOW());
        INSERT INTO school_settings (id, school_id, created_at, updated_at)
        VALUES (42, 42, NOW(), NOW());
        WITH learner AS (
          INSERT INTO users (clerk_id, email, learner_nudges_enabled, created_at, updated_at)
          VALUES ('cohort-preference', 'cohort-preference@example.test', false, NOW(), NOW()) RETURNING id
        )
        INSERT INTO school_memberships (school_id, user_id, role, created_at, updated_at)
        SELECT 42, id, 'student', NOW(), NOW() FROM learner;
      SQL
      table_files = <<~SQL
        SELECT pg_relation_filenode('school_settings'), pg_relation_filenode('school_memberships')
      SQL
      before = db.exec(table_files).values
      assert_migration_succeeds("db:migrate:up", "VERSION=#{COHORT_EMAIL_ACTIVATION_AND_PREFERENCE_VERSION}")
      assert_equal before, db.exec(table_files).values
      assert_equal "0", db.exec("SELECT cohort_email_activation_version FROM school_settings WHERE school_id = 42").getvalue(0, 0)
      assert_nil db.exec("SELECT optional_cohort_email_enabled FROM school_memberships WHERE school_id = 42").getvalue(0, 0)
      assert_equal "f", db.exec("SELECT learner_nudges_enabled FROM users WHERE clerk_id = 'cohort-preference'").getvalue(0, 0)
      assert_raises(PG::CheckViolation) do
        db.exec("UPDATE school_settings SET cohort_email_activation_version = -1 WHERE school_id = 42")
      end

      assert_migration_succeeds("db:migrate:up", "VERSION=#{COHORT_EMAIL_DISPATCH_CONTROLS_VERSION}")
      assert_equal "cohort_email_dispatch_controls", db.exec("SELECT to_regclass('cohort_email_dispatch_controls')").getvalue(0, 0)
    end
  end

  test "purchase school ownership explicitly rolls back and restores the unvalidated foreign key" do
    assert_migration_succeeds("db:schema:load")
    version = COURSE_PURCHASE_SCHOOL_VERSION
    # The payment tables reference course_purchases by school, so they roll back first.
    assert_migration_succeeds("db:migrate:down", "VERSION=#{COURSE_PAYMENT_ATTEMPTS_VERSION}")
    assert_migration_succeeds("db:migrate:down", "VERSION=#{version}")
    with_probe_database do |db|
      assert_equal 0, db.exec("SELECT 1 FROM information_schema.columns WHERE table_name = 'course_purchases' AND column_name = 'school_id'").ntuples
      assert_nil db.exec("SELECT to_regclass('index_course_purchases_on_school_id')").getvalue(0, 0)
    end
    assert_migration_succeeds("db:migrate:up", "VERSION=#{version}")
    with_probe_database do |db|
      assert_equal "YES", db.exec("SELECT is_nullable FROM information_schema.columns WHERE table_name = 'course_purchases' AND column_name = 'school_id'").getvalue(0, 0)
      assert_equal "index_course_purchases_on_school_id", db.exec("SELECT to_regclass('index_course_purchases_on_school_id')").getvalue(0, 0)
      assert_equal [ "schools", "f" ], db.exec(<<~SQL).values.sole
        SELECT confrelid::regclass::text, convalidated
        FROM pg_constraint WHERE conrelid = 'course_purchases'::regclass AND conname = 'fk_course_purchases_school'
      SQL
    end
  end

  test "channel ownership constraint rolls back by explicit version and reinstalls without validating old rows" do
    assert_migration_succeeds("db:schema:load")
    assert_migration_succeeds("db:migrate:down", "VERSION=#{CHANNEL_SCHOOL_VERSION}")
    with_probe_database do |db|
      assert_equal 0, db.exec("SELECT 1 FROM pg_constraint WHERE conname = 'fk_channels_legacy_workspace'").ntuples
      assert_nil db.exec("SELECT to_regclass('idx_workspaces_id_legacy_school')").getvalue(0, 0)
      db.exec(<<~SQL)
        INSERT INTO schools (id, slug, name, time_zone, created_at, updated_at)
        VALUES (2, 'actualize', 'Actualize', 'America/Chicago', NOW(), NOW());
        INSERT INTO workspaces (id, name, slug, workspace_type, school_id, created_at, updated_at)
        VALUES (21, 'Owned workspace', 'owned-workspace', 1, 2, NOW(), NOW());
        INSERT INTO channels (workspace_id, name, created_at, updated_at)
        VALUES (21, 'Existing unowned channel', NOW(), NOW());
      SQL
    end
    assert_migration_succeeds("db:migrate:up", "VERSION=#{CHANNEL_SCHOOL_VERSION}")
    with_probe_database do |db|
      assert_equal [ "f", "t", "f" ], db.exec(<<~SQL).values.sole
        SELECT convalidated, condeferrable, condeferred
        FROM pg_constraint WHERE conname = 'fk_channels_legacy_workspace'
      SQL
      assert_equal 1, db.exec("SELECT 1 FROM channels WHERE workspace_id = 21 AND school_id IS NULL").ntuples
      assert_raises(PG::ForeignKeyViolation) { db.exec("ALTER TABLE channels VALIDATE CONSTRAINT fk_channels_legacy_workspace") }
      db.exec("UPDATE channels SET school_id = 2 WHERE workspace_id = 21")
      db.exec("ALTER TABLE channels VALIDATE CONSTRAINT fk_channels_legacy_workspace")
      assert_equal "t", db.exec("SELECT convalidated FROM pg_constraint WHERE conname = 'fk_channels_legacy_workspace'").getvalue(0, 0)
    end
  end

  test "mutable staff membership keys round trip with explicit version and leave validated user keys alone" do
    assert_migration_succeeds("db:schema:load")
    version = MUTABLE_ATTRIBUTION_VERSION
    with_probe_database do |db|
      attribution_keys = ->(parent) {
        db.exec_params(<<~SQL, [ parent ]).values
          SELECT conrelid::regclass::text, conname, convalidated, condeferrable,
                 condeferred, confmatchtype, pg_get_constraintdef(c.oid)
          FROM pg_constraint c
          WHERE contype = 'f' AND confrelid = $1::regclass
            AND (conrelid::regclass::text, (
              SELECT a.attname FROM pg_attribute a
              WHERE a.attrelid = c.conrelid AND a.attnum = c.conkey[array_upper(c.conkey, 1)]
            )) IN (
              ('submissions', 'graded_by_id'),
              ('submission_audit_reviews', 'reviewed_by_id'),
              ('submission_grade_suggestions', 'decided_by_id'),
              ('help_requests', 'owner_id'),
              ('interventions', 'owner_id'),
              ('recovery_plans', 'owner_id'),
              ('learner_extensions', 'granted_by_id'),
              ('private_meeting_configs', 'instructor_id')
            )
          ORDER BY 1, 2
        SQL
      }
      member_keys = attribution_keys.call("school_memberships")
      user_keys = attribution_keys.call("users")
      assert_equal 8, member_keys.size
      assert_equal 8, user_keys.size
      assert_equal %w[f f f s], member_keys.map { |row| row[2, 4] }.uniq.sole
      assert_equal [ "t" ], user_keys.map { |row| row[2] }.uniq
      member_keys.each do |row|
        assert_match(/FOREIGN KEY \(school_id, \w+\) REFERENCES school_memberships\(school_id, user_id\)/, row.last)
      end

      assert_migration_succeeds("db:migrate:down", "VERSION=#{version}")
      assert_empty attribution_keys.call("school_memberships")
      assert_equal user_keys, attribution_keys.call("users")

      assert_migration_succeeds("db:migrate:up", "VERSION=#{version}")
      assert_equal member_keys, attribution_keys.call("school_memberships")
      assert_equal user_keys, attribution_keys.call("users")
    end
  end

  test "observer migration explicitly rolls back and restores the role and audit boundary" do
    assert_migration_succeeds("db:schema:load")
    version = OBSERVER_VERSION
    rollback_wave2_from(version)
    with_probe_database do |db|
      assert_nil db.exec("SELECT to_regclass('school_access_audits')").getvalue(0, 0)
      assert_equal 1, db.exec("SELECT 1 FROM pg_constraint WHERE conname = 'school_memberships_role_valid'").ntuples
    end
    assert_migration_succeeds("db:migrate:up", "VERSION=#{version}")
    with_probe_database do |db|
      assert_equal "school_access_audits", db.exec("SELECT to_regclass('school_access_audits')").getvalue(0, 0)
      assert_equal "f", db.exec("SELECT convalidated FROM pg_constraint WHERE conname = 'school_memberships_observer_role_valid'").getvalue(0, 0)
      foreign_keys = db.exec(<<~SQL).map { |row| [ row.fetch("target"), row.fetch("convalidated"), row.fetch("confdeltype") ] }
        SELECT confrelid::regclass::text AS target, convalidated, confdeltype
        FROM pg_constraint WHERE conrelid = 'school_access_audits'::regclass AND contype = 'f'
        ORDER BY target
      SQL
      assert_equal [ [ "cohorts", "f", "n" ], [ "schools", "f", "a" ], [ "users", "f", "n" ] ], foreign_keys
      %w[actor_reference_id cohort_reference_id].each do |column|
        index = "index_school_access_audits_on_#{column}"
        assert_equal index, db.exec_params("SELECT to_regclass($1)", [ index ]).getvalue(0, 0)
      end
    end
  end

  test "school audit ledger migration explicitly rolls back, refuses to drop history and restores" do
    assert_migration_succeeds("db:schema:load")
    with_probe_database do |db|
      db.exec("INSERT INTO schools (id, slug, name, time_zone, created_at, updated_at) VALUES (1, 'csg', 'CSG', 'UTC', NOW(), NOW())")
      db.exec(<<~SQL)
        INSERT INTO school_audit_events (school_id, actor_kind, action, subject_type, created_at)
        VALUES (1, 'system', 'school.created', 'School', NOW())
      SQL
      assert_raises(PG::CheckViolation) do
        db.exec("INSERT INTO school_audit_events (school_id, actor_kind, action, subject_type, created_at) VALUES (1, 'user', 'x', 'School', NOW())")
      end
      assert_raises(PG::ForeignKeyViolation) do
        db.exec("INSERT INTO school_audit_events (school_id, actor_kind, action, subject_type, created_at) VALUES (999, 'system', 'x', 'School', NOW())")
      end
      _out, err, status = run_rails("db:migrate:down", "VERSION=#{AUDIT_LEDGER_VERSION}")
      refute status.success?
      assert_includes err, "Preserve school audit history"
      db.exec("DELETE FROM school_audit_events")
    end
    assert_migration_succeeds("db:migrate:down", "VERSION=#{AUDIT_LEDGER_VERSION}")
    with_probe_database { |db| assert_nil db.exec("SELECT to_regclass('school_audit_events')").getvalue(0, 0) }
    assert_migration_succeeds("db:migrate:up", "VERSION=#{AUDIT_LEDGER_VERSION}")
    with_probe_database do |db|
      foreign_keys = db.exec(<<~SQL).map { |row| row.values_at("target", "convalidated") }
        SELECT confrelid::regclass::text AS target, convalidated
        FROM pg_constraint WHERE conrelid = 'school_audit_events'::regclass AND contype = 'f'
      SQL
      assert_equal [ %w[schools f] ], foreign_keys
      %w[idx_school_audit_events_school_created idx_school_audit_events_school_action].each do |index|
        assert_equal index, db.exec_params("SELECT to_regclass($1)", [ index ]).getvalue(0, 0)
      end
    end
  end

  test "content report ownership migration explicitly rolls back and restores the nullable school and NOT VALID keys" do
    assert_migration_succeeds("db:schema:load")
    version = CONTENT_REPORT_SCHOOL_VERSION
    assert_migration_succeeds("db:migrate:down", "VERSION=#{version}")
    with_probe_database do |db|
      assert_equal 0, db.exec("SELECT 1 FROM information_schema.columns WHERE table_name = 'content_reports' AND column_name = 'school_id'").ntuples
      assert_equal 0, db.exec("SELECT 1 FROM pg_constraint WHERE conname IN ('fk_content_reports_school', 'fk_content_reports_message_school')").ntuples
      assert_nil db.exec("SELECT to_regclass('idx_content_reports_school_id_status_created_at')").getvalue(0, 0)
    end
    # The message key depends on the communications index, so that rollback now waits for this one.
    _out, err, status = run_rails("db:migrate:up", "VERSION=#{version}")
    assert status.success?, err
    _out, err, status = run_rails("db:migrate:down", "VERSION=20261130022100")
    refute status.success?
    assert_includes err, "fk_content_reports_message_school"
    with_probe_database do |db|
      assert_equal "YES", db.exec("SELECT is_nullable FROM information_schema.columns WHERE table_name = 'content_reports' AND column_name = 'school_id'").getvalue(0, 0)
      keys = db.exec(<<~SQL).map { |row| row.values_at("conname", "target", "convalidated") }
        SELECT conname, confrelid::regclass::text AS target, convalidated FROM pg_constraint
        WHERE conrelid = 'content_reports'::regclass AND conname IN ('fk_content_reports_school', 'fk_content_reports_message_school')
        ORDER BY conname
      SQL
      assert_equal [ [ "fk_content_reports_message_school", "messages", "f" ], [ "fk_content_reports_school", "schools", "f" ] ], keys
      assert_equal "idx_content_reports_school_id_status_created_at",
        db.exec("SELECT to_regclass('idx_content_reports_school_id_status_created_at')").getvalue(0, 0)
    end
  end

  test "invitation migrations fail on a held lock and round trip newest first" do
    assert_migration_succeeds("db:schema:load")
    rollback_wave2_from(INVITATION_VERSIONS.first)

    with_probe_database do |db|
      columns = <<~SQL
        SELECT column_name, data_type, is_nullable, column_default
        FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'school_memberships'
          AND column_name IN ('invitation_sent_at', 'invitation_dispatch')
        ORDER BY column_name
      SQL
      assert_empty db.exec(columns).to_a

      INVITATION_VERSIONS.each do |version|
        db.transaction do |locked|
          locked.exec("LOCK TABLE school_memberships IN ACCESS SHARE MODE")
          _out, err, status = run_rails("db:migrate:up", "VERSION=#{version}")
          refute status.success?
          assert_includes err, "lock timeout"
          assert_equal 0, locked.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ version ]).ntuples
        end
        assert_migration_succeeds("db:migrate:up", "VERSION=#{version}")
      end

      assert_equal [
        [ "invitation_dispatch", "jsonb", "YES", nil ],
        [ "invitation_sent_at", "timestamp without time zone", "YES", nil ]
      ], db.exec(columns).values
      rollback_wave2_from(INVITATION_VERSIONS.first)
      assert_empty db.exec(columns).to_a
    end
  end

  test "production upgrades an existing teaching spine through the pooler-style URL" do
    assert_migration_succeeds("db:schema:load")
    # Out-of-order rollback of #405's index migration while #411's FKs are still applied
    # must fail fast with a clear message before dropping any index.
    _out, err, status = run_rails("db:migrate:down", "VERSION=20261129220100")
    refute status.success?
    assert_includes err, "fk_lesson_recordings_lesson_school"
    assert_includes err, "newest-first"

    _out, err, status = run_rails("db:migrate:down", "VERSION=20261129230100")
    refute status.success?
    assert_includes err, "ActiveRecord::IrreversibleMigration"
    assert_includes err, "fk_lesson_recordings_recording_school"
    assert_includes err, "newest-first"
    with_probe_database do |db|
      assert_equal "idx_recordings_school_id_cohort_id_id",
        db.exec("SELECT to_regclass('idx_recordings_school_id_cohort_id_id')").getvalue(0, 0)
    end

    rollback_wave2_from(WAVE2_VERSIONS.first)

    WAVE2_VERSIONS.each do |version|
      err = assert_migration_succeeds("db:migrate:up", "VERSION=#{version}")
      assert_includes err, "ADVISORY LOCKS DISABLED"
      with_probe_database do |db|
        assert_equal 1, db.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ version ]).ntuples
      end
    end
  end

  test "school settings stamp CSG, enforce school isolation and roll back newest-first" do
    assert_migration_succeeds("db:schema:load")
    rollback_wave2_from(SCHOOL_SETTINGS_VERSION)

    with_probe_database do |db|
      db.exec(<<~SQL)
        INSERT INTO schools (id, slug, name, time_zone, created_at, updated_at)
        VALUES (1, 'csg', 'CSG', 'Pacific/Guam', NOW(), NOW());
        INSERT INTO school_settings (id, features, public_catalog_mode, review_response_time, created_at, updated_at)
        VALUES (1, '{"self_paced_peer_space":true,"future_key":false}', 'always', 'within 3 days', NOW(), NOW());
        INSERT INTO feature_switch_changes ("before", "after", created_at, updated_at)
        VALUES ('{"features":{}}', '{"features":{"self_paced_peer_space":true}}', NOW(), NOW());
      SQL
      audit_before = db.exec('SELECT id, "before", "after" FROM feature_switch_changes').to_a
      legacy_values = db.exec("SELECT features, public_catalog_mode, review_response_time FROM school_settings").first
      db.transaction do |locked|
        locked.exec("LOCK TABLE school_settings IN ACCESS SHARE MODE")
        _out, err, status = run_rails("db:migrate:up", "VERSION=#{SCHOOL_SETTINGS_VERSION}")
        refute status.success?
        assert_includes err, "lock timeout"
        assert_equal 0, locked.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ SCHOOL_SETTINGS_VERSION ]).ntuples
      end
      out, err, status = run_rails("db:migrate:up", "VERSION=#{SCHOOL_SETTINGS_VERSION}")
      assert status.success?, err
      assert_includes out, "Stamped 1 school_settings row(s) for CSG"
      assert_includes out, "Stamped 1 feature_switch_changes row(s) for CSG"
      csg = db.exec("SELECT id FROM schools WHERE slug = 'csg'").first.fetch("id")
      assert_equal [ legacy_values.merge("school_id" => csg) ],
        db.exec("SELECT features, public_catalog_mode, review_response_time, school_id FROM school_settings").to_a

      assert_equal audit_before.map { |row| row.merge("school_id" => csg) },
        db.exec('SELECT id, "before", "after", school_id FROM feature_switch_changes').to_a
      assert_equal 2, db.exec(<<~SQL).ntuples
        SELECT 1 FROM pg_constraint
        WHERE confrelid = 'schools'::regclass AND NOT convalidated
          AND conrelid IN ('school_settings'::regclass, 'feature_switch_changes'::regclass)
      SQL
      assert_raises(PG::ForeignKeyViolation) { db.exec("INSERT INTO school_settings (school_id, created_at, updated_at) VALUES (99999, NOW(), NOW())") }
      other = db.exec(<<~SQL).first.fetch("id")
        INSERT INTO schools (slug, name, time_zone, created_at, updated_at)
        VALUES ('other', 'Other', 'Pacific/Guam', NOW(), NOW()) RETURNING id
      SQL
      db.exec_params("INSERT INTO school_settings (school_id, created_at, updated_at) VALUES ($1, NOW(), NOW())", [ other ])
      assert_raises(PG::UniqueViolation) { db.exec_params("INSERT INTO school_settings (school_id, created_at, updated_at) VALUES ($1, NOW(), NOW())", [ other ]) }

      _out, err, status = run_rails("db:migrate:down", "VERSION=#{SCHOOL_SETTINGS_VERSION}")
      refute status.success?
      assert_includes err, "Non-CSG settings or audit rows exist"
      db.exec_params("DELETE FROM school_settings WHERE school_id = $1", [ other ])
      db.exec_params(<<~SQL, [ other ])
        INSERT INTO feature_switch_changes (school_id, "before", "after", created_at, updated_at)
        VALUES ($1, '{}', '{}', NOW(), NOW())
      SQL
      _out, err, status = run_rails("db:migrate:down", "VERSION=#{SCHOOL_SETTINGS_VERSION}")
      refute status.success?
      assert_includes err, "Non-CSG settings or audit rows exist"
      db.exec_params("DELETE FROM feature_switch_changes WHERE school_id = $1", [ other ])

      assert_migration_succeeds("db:migrate:up", "VERSION=#{OBSERVER_VERSION}")
      rollback_wave2_from(CLAIM_LEASE_VERSION)
      assert_equal [ legacy_values ], db.exec("SELECT features, public_catalog_mode, review_response_time FROM school_settings").to_a
      assert_equal audit_before, db.exec('SELECT id, "before", "after" FROM feature_switch_changes').to_a
      assert_raises(PG::UndefinedColumn) { db.exec("SELECT school_id FROM school_settings") }
      assert_raises(PG::UndefinedColumn) { db.exec("SELECT school_id FROM feature_switch_changes") }
      assert_raises(PG::CheckViolation) { db.exec("INSERT INTO school_settings (id, created_at, updated_at) VALUES (2, NOW(), NOW())") }
    end
  end

  test "teaching spine index rollback names dependent foreign keys before dropping indexes" do
    version = "20261129220100"
    assert_migration_succeeds("db:schema:load")
    rollback_wave2_from("20261129220200")

    with_probe_database do |db|
      db.exec(<<~SQL)
        CREATE TABLE teaching_spine_rollback_probe (
          school_id bigint, curriculum_id bigint, lesson_id bigint,
          CONSTRAINT fk_teaching_spine_rollback_probe_lesson
            FOREIGN KEY (school_id, curriculum_id, lesson_id)
            REFERENCES lessons (school_id, curriculum_id, id)
        )
      SQL
      _out, err, status = run_rails("db:migrate:down", "VERSION=#{version}")
      refute status.success?
      assert_includes err, "ActiveRecord::IrreversibleMigration"
      assert_includes err, "fk_teaching_spine_rollback_probe_lesson"
      assert_includes err, "newest-first"
      assert_equal 1, db.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ version ]).ntuples
      assert_equal "idx_rubric_criteria_school_id_rubric_id_id",
        db.exec("SELECT to_regclass('idx_rubric_criteria_school_id_rubric_id_id')").getvalue(0, 0)

      db.exec("DROP TABLE teaching_spine_rollback_probe")
      assert_migration_succeeds("db:migrate:down", "VERSION=#{version}")
      assert_nil db.exec("SELECT to_regclass('idx_rubric_criteria_school_id_rubric_id_id')").getvalue(0, 0)
    end
  end

  test "head cron writers tolerate the old schema and a held lock rolls index deployment back" do
    assert_migration_succeeds("db:schema:load")
    rollback_wave2_from(WAVE2_VERSIONS.first)

    script = <<~'RUBY'
      require "active_support/testing/time_helpers"
      extend ActiveSupport::Testing::TimeHelpers
      first_tick_at = Time.utc(2026, 11, 30, 4)
      travel_to first_tick_at
      ENV.delete("ACTIVE_SCHOOL_SLUGS")
      curriculum = Curriculum.create!(name: "Old schema")
      cohort = Cohort.create!(name: "Cron cohort", curriculum: curriculum, start_date: Date.current)
      user = User.create!(email: "cron@example.test", clerk_id: "cron_user", role: :student)
      enrollment = cohort.enrollments.create!(user: user)
      enrollment.send(:copy_auto_copy_files)
      abort unless enrollment.persisted? && !cohort.has_attribute?(:school_id) && !enrollment.has_attribute?(:school_id)
      abort if S3ObjectGrant.table_exists? || PendingS3Deletion.column_names.include?("school_id")
      nonce = SecureRandom.uuid
      upload_key = "cohort_file_uploads/cohort_#{cohort.id}/#{nonce}/old.pdf"
      object_key = "cohort_files/cohort_#{cohort.id}/shared/#{nonce}/old.pdf"
      file = cohort.cohort_files.create!(kind: "file", title: "Old file", filename: "old.pdf",
        content_type: "application/pdf", file_size: 1024, ready: false, s3_key: object_key,
        upload_key: upload_key, upload_expires_at: 1.hour.ago)
      task = ScheduledTick::TASKS.find { |entry| entry.name == "s3_cleanup_retries" }
      abort "old-schema cleanup task failed" unless ScheduledTick.new(tasks: [ task ]).call
      abort "expired upload survived" if CohortFile.exists?(file.id)
      pending_keys = [ upload_key, object_key ]
      abort "deletion did not queue both keys" unless PendingS3Deletion.where(key: pending_keys).count == 2
      deleted = []
      S3Service.define_singleton_method(:configured?) { true }
      S3Service.define_singleton_method(:delete_object) { |key| deleted << key; true }
      # The queue becomes due before the scheduler permits another run of this hourly task.
      same_hour = first_tick_at + 10.minutes
      abort "both keys should be due during the first hour" unless PendingS3Deletion.due(same_hour).where(key: pending_keys).count == 2
      abort "same-hour tick failed" unless ScheduledTick.new(now: same_hour, tasks: [ task ]).call
      abort "cleanup ran twice in one hour" unless deleted.empty?

      travel_to first_tick_at + 1.hour
      abort "old-schema cleanup drain failed" unless ScheduledTick.new(tasks: [ task ]).call
      abort "cleanup did not delete both objects" unless deleted.sort == pending_keys.sort
      abort "confirmed deletions stayed queued" if PendingS3Deletion.exists?(key: pending_keys)
    RUBY
    assert_migration_succeeds("runner", script)
    assert_migration_succeeds("db:migrate:up", "VERSION=#{WAVE2_VERSIONS[0]}")

    with_probe_database do |lock|
      lock.transaction do |locked|
        locked.exec("LOCK TABLE content_blocks IN ROW EXCLUSIVE MODE")
        _out, err, status = run_rails("db:migrate:up", "VERSION=#{WAVE2_VERSIONS[1]}")
        refute status.success?
        assert_includes err, "lock timeout"
        assert_equal 0, locked.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ WAVE2_VERSIONS[1] ]).ntuples
        assert_nil locked.exec("SELECT to_regclass('idx_curricula_school_id_id')").getvalue(0, 0)
      end

      assert_migration_succeeds("db:migrate:up", "VERSION=#{WAVE2_VERSIONS[1]}")
      assert_migration_succeeds("db:migrate:up", "VERSION=#{WAVE2_VERSIONS[2]}")
      assert_migration_succeeds("db:migrate:up", "VERSION=#{WAVE2_VERSIONS[3]}")

      lock.transaction do |locked|
        locked.exec("LOCK TABLE cohort_files IN ROW EXCLUSIVE MODE")
        _out, err, status = run_rails("db:migrate:up", "VERSION=#{WAVE2_VERSIONS[4]}")
        refute status.success?
        assert_includes err, "lock timeout"
        assert_equal 0, locked.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ WAVE2_VERSIONS[4] ]).ntuples
        assert_nil locked.exec("SELECT to_regclass('idx_curriculum_files_school_id_id')").getvalue(0, 0)
      end

      WAVE2_VERSIONS.drop(4).take_while { |version| version < CLAIM_LEASE_VERSION }.each { |version| assert_migration_succeeds("db:migrate:up", "VERSION=#{version}") }
      lock.transaction do |locked|
        locked.exec("LOCK TABLE s3_object_grants IN ACCESS SHARE MODE")
        _out, err, status = run_rails("db:migrate:up", "VERSION=#{CLAIM_LEASE_VERSION}")
        refute status.success?
        assert_includes err, "lock timeout"
        assert_equal 0, locked.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ CLAIM_LEASE_VERSION ]).ntuples
      end

      lock.transaction do |locked|
        locked.exec("LOCK TABLE schools IN ACCESS SHARE MODE")
        _out, err, status = run_rails("db:migrate:up", "VERSION=#{SITE_URL_VERSION}")
        refute status.success?
        assert_includes err, "lock timeout"
        assert_equal 0, locked.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ SITE_URL_VERSION ]).ntuples
      end

      assert_includes assert_migration_succeeds("db:prepare"), "ADVISORY LOCKS DISABLED"
      site_column = lock.exec(<<~SQL).first
        SELECT is_nullable, column_default FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'schools' AND column_name = 'site_url'
      SQL
      assert_equal({ "is_nullable" => "YES", "column_default" => nil }, site_column)
      claim_column = lock.exec(<<~SQL).first
        SELECT is_nullable, column_default FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 's3_object_grants' AND column_name = 'completion_claimed_at'
      SQL
      assert_equal({ "is_nullable" => "YES", "column_default" => nil }, claim_column)
      placeholders = (1..WAVE2_VERSIONS.size).map { |i| "$#{i}" }.join(", ")
      assert_equal WAVE2_VERSIONS.size, lock.exec_params("SELECT 1 FROM schema_migrations WHERE version IN (#{placeholders})", WAVE2_VERSIONS).ntuples
    end
  end

  test "communications index rollback names dependent foreign keys before dropping indexes" do
    version = "20261130022100"
    assert_migration_succeeds("db:schema:load")
    rollback_wave2_from(CLAIM_LEASE_VERSION)

    with_probe_database do |db|
      _out, err, status = run_rails("db:migrate:down", "VERSION=#{version}")
      refute status.success?
      assert_includes err, "ActiveRecord::IrreversibleMigration"
      assert_includes err, "fk_channels_workspace_school"
      assert_includes err, "newest-first"
      assert_equal 1, db.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ version ]).ntuples
      assert_equal "idx_workspaces_school_id_id",
        db.exec("SELECT to_regclass('idx_workspaces_school_id_id')").getvalue(0, 0)

      assert_migration_succeeds("db:migrate:down", "VERSION=20261130022200")
      assert_migration_succeeds("db:migrate:down", "VERSION=#{version}")
      assert_nil db.exec("SELECT to_regclass('idx_workspaces_school_id_id')").getvalue(0, 0)
    end
  end

  test "communications index rollback reports duplicate retry keys across schools" do
    version = "20261130022100"
    assert_migration_succeeds("db:schema:load")
    rollback_wave2_from(CLAIM_LEASE_VERSION)
    assert_migration_succeeds("db:migrate:down", "VERSION=20261130022200")
    with_probe_database do |db|
      db.exec(<<~SQL)
        INSERT INTO users (id, email, clerk_id, created_at, updated_at)
        VALUES (1, 'rollback@example.test', 'rollback_author', NOW(), NOW());

        INSERT INTO announcements (school_id, author_id, client_request_id, audience, title, body, created_at, updated_at)
        VALUES (1, 1, 'shared-retry-key', 1, 'CSG', 'Body', NOW(), NOW()),
               (2, 1, 'shared-retry-key', 1, 'Other school', 'Body', NOW(), NOW());
      SQL

      _out, err, status = run_rails("db:migrate:down", "VERSION=#{version}")
      refute status.success?
      assert_includes err, "ActiveRecord::IrreversibleMigration"
      assert_includes err, "duplicate (author_id, client_request_id) pairs exist across school scopes"
      assert_equal "idx_announcements_school_id_author_client_request",
        db.exec("SELECT to_regclass('idx_announcements_school_id_author_client_request')").getvalue(0, 0)

      db.exec("UPDATE announcements SET client_request_id = 'other-school-retry-key' WHERE school_id = 2")
      assert_migration_succeeds("db:migrate:down", "VERSION=#{version}")
      assert_equal "index_announcements_on_author_and_client_request_id",
        db.exec("SELECT to_regclass('index_announcements_on_author_and_client_request_id')").getvalue(0, 0)
    end
  end

  test "head comms writers tolerate the pre-deploy schema and a held lock rolls index deployment back" do
    comms_versions = %w[20261130022000 20261130022100 20261130022200]
    assert_migration_succeeds("db:schema:load")
    rollback_wave2_from(comms_versions.first)

    script = <<~RUBY
      ENV.delete("ACTIVE_SCHOOL_SLUGS")
      curriculum = Curriculum.create!(name: "Pre-comms schema")
      cohort = Cohort.create!(name: "Pre-comms cohort", curriculum: curriculum, start_date: Date.current)
      admin = User.create!(email: "precomms-admin@example.test", clerk_id: "precomms_admin", role: :admin)
      workspace = cohort.reload.workspace
      channel = workspace.channels.first
      message = channel.messages.create!(author: admin, body: "Pre-deploy message")
      ann = Announcement.create!(author: admin, title: "Pre-deploy", body: "Body", audience: :global, status: :published)
      abort unless message.persisted? && ann.persisted? && !workspace.has_attribute?(:school_id) && !message.has_attribute?(:school_id)
    RUBY
    assert_migration_succeeds("runner", script)
    assert_migration_succeeds("db:migrate:up", "VERSION=#{comms_versions.first}")

    with_probe_database do |lock|
      lock.transaction do |locked|
        locked.exec("LOCK TABLE messages IN ROW EXCLUSIVE MODE")
        _out, err, status = run_rails("db:migrate:up", "VERSION=#{comms_versions[1]}")
        refute status.success?
        assert_includes err, "lock timeout"
        assert_equal 0, locked.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ comms_versions[1] ]).ntuples
        assert_nil locked.exec("SELECT to_regclass('idx_workspaces_school_id_id')").getvalue(0, 0)
      end
      assert_includes assert_migration_succeeds("db:prepare"), "ADVISORY LOCKS DISABLED"
      assert_equal 3, lock.exec_params("SELECT 1 FROM schema_migrations WHERE version = ANY($1)", [ "{#{comms_versions.join(',')}}" ]).ntuples
    end
  end

  test "grading index and column rollbacks fail fast before dropping indexes or columns" do
    assert_migration_succeeds("db:schema:load")
    assert_migration_succeeds("db:migrate:down", "VERSION=#{MUTABLE_ATTRIBUTION_VERSION}")

    with_probe_database do |db|
      _out, err, status = run_rails("db:migrate:down", "VERSION=20261130021100")
      refute status.success?
      assert_includes err, "ActiveRecord::IrreversibleMigration"
      assert_includes err, "fk_pm_bookings_enrollment_school"
      assert_includes err, "fk_attendance_enrollment_school_cohort_user"
      assert_includes err, "newest-first"
      assert_equal 1, db.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ "20261130021100" ]).ntuples
      assert_equal "idx_enrollments_school_cohort_id_user",
        db.exec("SELECT to_regclass('idx_enrollments_school_cohort_id_user')").getvalue(0, 0)

      _out, err, status = run_rails("db:migrate:down", "VERSION=20261130021000")
      refute status.success?
      assert_includes err, "ActiveRecord::IrreversibleMigration"
      assert_includes err, "20261130021200"
      assert_includes err, "20261130021100"
      assert_includes err, "newest-first"
      assert_equal 1, db.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ "20261130021000" ]).ntuples

      rollback_wave2_from(ATTENDANCE_VERSION)
      assert_migration_succeeds("db:migrate:down", "VERSION=20261130021200")

      _out, err, status = run_rails("db:migrate:down", "VERSION=20261130021000")
      refute status.success?
      assert_includes err, "ActiveRecord::IrreversibleMigration"
      assert_includes err, "20261130021100"

      assert_migration_succeeds("db:migrate:down", "VERSION=20261130021100")
      assert_nil db.exec("SELECT to_regclass('idx_enrollments_school_cohort_id_user')").getvalue(0, 0)

      # A future migration can attach a foreign key even after both known
      # dependent versions have gone. The column guard must inspect the catalog.
      db.exec(<<~SQL)
        ALTER TABLE submissions ADD CONSTRAINT fk_grading_rollback_probe_school
          FOREIGN KEY (school_id) REFERENCES schools (id);
      SQL
      _out, err, status = run_rails("db:migrate:down", "VERSION=20261130021000")
      refute status.success?
      assert_includes err, "ActiveRecord::IrreversibleMigration"
      assert_includes err, "fk_grading_rollback_probe_school"
      assert_includes err, "newest-first"
      assert_equal "submission_grade_notification_intents",
        db.exec("SELECT to_regclass('submission_grade_notification_intents')").getvalue(0, 0)

      db.exec("ALTER TABLE submissions DROP CONSTRAINT fk_grading_rollback_probe_school")
      # The known delivery stages each block removal; fully settled rows do not.
      db.exec(<<~SQL)
        INSERT INTO submission_grade_notification_intents
          (school_id, submission_id, recipient_id, grade_version, status, email_status, push_available_at, created_at, updated_at)
        VALUES
          (1, 1, 1, 'v1', 'pending', 'not_required', NULL, NOW(), NOW()),
          (1, 2, 1, 'v1', 'sent', 'pending', NULL, NOW(), NOW()),
          (1, 3, 1, 'v1', 'sent', 'not_required', NOW(), NOW(), NOW()),
          (1, 4, 1, 'v1', 'sent', 'sent', NULL, NOW(), NOW());
      SQL
      _out, err, status = run_rails("db:migrate:down", "VERSION=20261130021000")
      refute status.success?
      assert_includes err, "ActiveRecord::IrreversibleMigration"
      assert_includes err, "3 grade notification intent(s) still have pending delivery"
      reconciled = db.exec(<<~SQL).to_a
        UPDATE submission_grade_notification_intents
        SET status = CASE WHEN status = 'pending' THEN 'abandoned' ELSE status END,
            last_error = CASE WHEN status = 'pending' THEN 'rollback_abandoned' ELSE last_error END,
            push_error = CASE WHEN push_available_at IS NOT NULL THEN 'rollback_abandoned' ELSE push_error END,
            push_available_at = NULL,
            email_error = CASE WHEN email_status = 'pending' THEN 'rollback_abandoned' ELSE email_error END,
            email_status = CASE WHEN email_status = 'pending' THEN 'failed' ELSE email_status END,
            email_available_at = NULL,
            updated_at = CURRENT_TIMESTAMP
        WHERE status = 'pending'
           OR (status = 'sent' AND (email_status = 'pending' OR push_available_at IS NOT NULL))
        RETURNING id, school_id, status, last_error, push_error, email_status, email_error;
      SQL
      assert_equal 3, reconciled.size
      assert_equal [
        [ "abandoned", "rollback_abandoned", nil, "not_required", nil ],
        [ "sent", nil, nil, "failed", "rollback_abandoned" ],
        [ "sent", nil, "rollback_abandoned", "not_required", nil ]
      ], reconciled.sort_by { |row| row.fetch("id").to_i }
        .map { |row| row.values_at("status", "last_error", "push_error", "email_status", "email_error") }
      assert_migration_succeeds("db:migrate:down", "VERSION=20261130021000")
      assert_nil db.exec("SELECT to_regclass('submission_grade_notification_intents')").getvalue(0, 0)
    end
  end

  test "grading index migration rolls back on held lock and retries cleanly via db:prepare" do
    grading_versions = [ *%w[20261130021000 20261130021100 20261130021200], MUTABLE_ATTRIBUTION_VERSION ]
    assert_migration_succeeds("db:schema:load")
    rollback_wave2_from(grading_versions.first)

    assert_migration_succeeds("db:migrate:up", "VERSION=#{grading_versions.first}")

    with_probe_database do |lock|
      lock.transaction do |locked|
        locked.exec("LOCK TABLE private_meeting_bookings IN ROW EXCLUSIVE MODE")
        _out, err, status = run_rails("db:migrate:up", "VERSION=#{grading_versions[1]}")
        refute status.success?
        assert_includes err, "lock timeout"
        assert_equal 0, locked.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ grading_versions[1] ]).ntuples
        assert_nil locked.exec("SELECT to_regclass('idx_enrollments_school_cohort_id_user')").getvalue(0, 0)
      end
      assert_includes assert_migration_succeeds("db:prepare"), "ADVISORY LOCKS DISABLED"
      assert_equal grading_versions.size, lock.exec_params("SELECT 1 FROM schema_migrations WHERE version = ANY($1)", [ "{#{grading_versions.join(',')}}" ]).ntuples
    end
  end

  private

  def rollback_wave2_from(first_version)
    WAVE2_VERSIONS.reverse_each do |version|
      break if version < first_version

      assert_migration_succeeds("db:migrate:down", "VERSION=#{version}")
    end
  end

  def assert_disposable_database!
    expected = @url + "?pgbouncer=TRUE"
    unless @database.match?(/\Acsg_[a-z0-9_]{1,32}_[0-9a-f]{16}\z/) && URI.parse(@url).path == "/#{@database}" &&
        @env.values_at("DATABASE_URL", "PRIMARY_DATABASE_URL") == [ expected, expected ]
      raise "Migration process test requires matching disposable database URLs"
    end

    safe_url = URI.parse(expected)
    safe_url.password = nil
    puts "DATABASE_URL=#{safe_url}\nPRIMARY_DATABASE_URL=#{safe_url}"
  end

  def with_probe_database(&block)
    assert_disposable_database!
    PG.connect(@url, &block)
  end

  def run_rails(*args, extra_env: {})
    assert_disposable_database!
    Open3.capture3(@env.merge(extra_env), Rails.root.join("bin/rails").to_s, *args)
  end

  def assert_migration_succeeds(*args)
    _out, err, status = run_rails(*args)
    assert status.success?, "#{args.join(' ')} failed: #{err}"
    err
  end

  def prepare_and_check(locks:)
    # schema:load exercises the same early guard and avoids seeds in the fixture.
    _out, _err, status = run_rails("db:schema:load")
    assert status.success?, "production schema load failed"
    probe = 'c = ActiveRecord::Base.connection; puts "POLICY:#{c.advisory_locks_enabled?}:#{c.prepared_statements}"'
    Tempfile.create([ "migration-policy", ".rb" ]) do |file|
      file.write("at_exit { #{probe} if defined?(ActiveRecord::Base) && !$! }")
      file.flush
      out, err, status = run_rails("db:prepare", extra_env: { "RUBYOPT" => "-r#{file.path}" })
      assert status.success?, "production db:prepare failed"
      assert_equal !locks, err.include?("WARNING:")
      assert_includes out, "POLICY:#{locks}:false"
    end
    assert_disposable_database!
    _out, _err, status = Open3.capture3(@env, "bundle", "exec", "rails", "db:prepare", chdir: Rails.root)
    assert status.success?, "exact native build migration command failed"
    assert_migration_succeeds("db:migrate:status")
    rollback_wave2_from(OBSERVER_VERSION)
    WAVE2_VERSIONS.drop_while { |version| version < OBSERVER_VERSION }.each do |version|
      assert_migration_succeeds("db:migrate:up", "VERSION=#{version}")
    end
    with_probe_database { |db| assert_equal "0", db.exec("SELECT count(*) FROM users").getvalue(0, 0) }
    # A fresh runtime process ignores the migration secret and keeps runtime locks.
    out, err, status = run_rails("runner", probe)
    assert status.success?, "runtime policy probe failed"
    assert_includes out, "POLICY:true:false"
    refute_includes err, "WARNING:"
  end
end
