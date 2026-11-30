require "test_helper"
require "open3"
require "pg"
require "securerandom"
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
    @database = "#{prefix}_#{SecureRandom.hex(5)}"
    url.path = "/postgres"
    url.query = nil
    @admin = PG.connect(url.to_s)
    @admin.exec("CREATE DATABASE #{@database}")
    url.path = "/#{@database}"
    @url = url.to_s
    @env = { "RAILS_ENV" => "production", "SECRET_KEY_BASE" => "local-test-only-" * 8,
      "DATABASE_URL" => @url + "?pgbouncer=TRUE", "PRIMARY_DATABASE_URL" => @url + "?pgbouncer=TRUE",
      "MIGRATION_DATABASE_URL" => nil,
      "RAILS_LOG_LEVEL" => "fatal", "AWS_S3_BUCKET" => "", "AWS_ACCESS_KEY_ID" => "", "AWS_SECRET_ACCESS_KEY" => "" }
  end

  teardown do
    @admin&.exec("DROP DATABASE IF EXISTS #{@database} WITH (FORCE)")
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
    PG.connect(@url) do |db|
      assert_nil db.exec("SELECT to_regclass('public.schema_migrations')").getvalue(0, 0)
    end
  end

  test "real production prepare without secret warns and disables migration locks only" do
    prepare_and_check(locks: false)
  end

  test "production upgrades an existing teaching spine through the pooler-style URL" do
    versions = %w[
      20261129220000 20261129220100 20261129220200
      20261129231000 20261129231100 20261129231200
      20261130021000 20261130021100 20261130021200
      20261130022000 20261130022100 20261130022200
    ]
    assert_migration_succeeds("db:schema:load")
    versions.reverse_each { |version| assert_migration_succeeds("db:migrate:down", "VERSION=#{version}") }

    versions.each do |version|
      err = assert_migration_succeeds("db:migrate:up", "VERSION=#{version}")
      assert_includes err, "ADVISORY LOCKS DISABLED"
      PG.connect(@url) do |db|
        assert_equal 1, db.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ version ]).ntuples
      end
    end
  end

  test "teaching spine index rollback names dependent foreign keys before dropping indexes" do
    version = "20261129220100"
    assert_migration_succeeds("db:schema:load")
    %w[
      20261130022200 20261130022100 20261130022000
      20261130021200 20261130021100 20261130021000
      20261129231200 20261129231100 20261129231000
      20261129220200
    ].each do |later_version|
      assert_migration_succeeds("db:migrate:down", "VERSION=#{later_version}")
    end

    PG.connect(@url) do |db|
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

  test "communications index rollback names dependent foreign keys before dropping indexes" do
    version = "20261130022100"
    assert_migration_succeeds("db:schema:load")

    PG.connect(@url) do |db|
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

  test "head cron writers tolerate the old schema and a held lock rolls index deployment back" do
    teaching_versions = %w[20261129220000 20261129220100 20261129220200]
    curriculum_versions = %w[20261129231000 20261129231100 20261129231200]
    grading_versions = %w[20261130021000 20261130021100 20261130021200]
    comms_versions = %w[20261130022000 20261130022100 20261130022200]
    all_versions = teaching_versions + curriculum_versions + grading_versions + comms_versions
    assert_migration_succeeds("db:schema:load")
    all_versions.reverse_each { |version| assert_migration_succeeds("db:migrate:down", "VERSION=#{version}") }

    script = <<~RUBY
      ENV.delete("ACTIVE_SCHOOL_SLUGS")
      curriculum = Curriculum.create!(name: "Old schema")
      cohort = Cohort.create!(name: "Cron cohort", curriculum: curriculum, start_date: Date.current)
      user = User.create!(email: "cron@example.test", clerk_id: "cron_user", role: :student)
      enrollment = cohort.enrollments.create!(user: user)
      enrollment.send(:copy_auto_copy_files)
      abort unless enrollment.persisted? && !cohort.has_attribute?(:school_id) && !enrollment.has_attribute?(:school_id)
    RUBY
    assert_migration_succeeds("runner", script)
    assert_migration_succeeds("db:migrate:up", "VERSION=#{teaching_versions.first}")

    PG.connect(@url) do |lock|
      lock.transaction do |locked|
        locked.exec("LOCK TABLE content_blocks IN ROW EXCLUSIVE MODE")
        _out, err, status = run_rails("db:migrate:up", "VERSION=#{teaching_versions[1]}")
        refute status.success?
        assert_includes err, "lock timeout"
        assert_equal 0, locked.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ teaching_versions[1] ]).ntuples
        assert_nil locked.exec("SELECT to_regclass('idx_curricula_school_id_id')").getvalue(0, 0)
      end
      assert_includes assert_migration_succeeds("db:prepare"), "ADVISORY LOCKS DISABLED"
      assert_equal all_versions.length, lock.exec_params("SELECT 1 FROM schema_migrations WHERE version = ANY($1)", [ "{#{all_versions.join(',')}}" ]).ntuples
    end
  end

  test "head comms writers tolerate the pre-deploy schema and a held lock rolls index deployment back" do
    comms_versions = %w[20261130022000 20261130022100 20261130022200]
    assert_migration_succeeds("db:schema:load")
    comms_versions.reverse_each { |version| assert_migration_succeeds("db:migrate:down", "VERSION=#{version}") }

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

    PG.connect(@url) do |lock|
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

    PG.connect(@url) do |db|
      _out, err, status = run_rails("db:migrate:down", "VERSION=20261130021100")
      refute status.success?
      assert_includes err, "ActiveRecord::IrreversibleMigration"
      assert_includes err, "fk_pm_bookings_enrollment_school"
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
      assert_migration_succeeds("db:migrate:down", "VERSION=20261130021000")
      assert_nil db.exec("SELECT to_regclass('submission_grade_notification_intents')").getvalue(0, 0)
    end
  end

  test "grading index migration rolls back on held lock and retries cleanly via db:prepare" do
    grading_versions = %w[20261130021000 20261130021100 20261130021200]
    comms_versions = %w[20261130022000 20261130022100 20261130022200]
    assert_migration_succeeds("db:schema:load")
    (grading_versions + comms_versions).reverse_each { |version| assert_migration_succeeds("db:migrate:down", "VERSION=#{version}") }

    assert_migration_succeeds("db:migrate:up", "VERSION=#{grading_versions.first}")

    PG.connect(@url) do |lock|
      lock.transaction do |locked|
        locked.exec("LOCK TABLE private_meeting_bookings IN ROW EXCLUSIVE MODE")
        _out, err, status = run_rails("db:migrate:up", "VERSION=#{grading_versions[1]}")
        refute status.success?
        assert_includes err, "lock timeout"
        assert_equal 0, locked.exec_params("SELECT 1 FROM schema_migrations WHERE version = $1", [ grading_versions[1] ]).ntuples
        assert_nil locked.exec("SELECT to_regclass('idx_enrollments_school_cohort_id_user')").getvalue(0, 0)
      end
      assert_includes assert_migration_succeeds("db:prepare"), "ADVISORY LOCKS DISABLED"
      assert_equal 3, lock.exec_params("SELECT 1 FROM schema_migrations WHERE version = ANY($1)", [ "{#{grading_versions.join(',')}}" ]).ntuples
    end
  end

  private

  def run_rails(*args, env: @env, command: [ Rails.root.join("bin/rails").to_s ])
    %w[DATABASE_URL PRIMARY_DATABASE_URL].each do |key|
      uri = URI.parse(env.fetch(key))
      assert_equal "/#{@database}", uri.path
      if @database.start_with?("csg_414p2_")
        uri.userinfo = nil
        puts "#{key}=#{uri}"
      end
    end
    Open3.capture3(env, *command, *args, chdir: Rails.root)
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
      out, err, status = run_rails("db:prepare", env: @env.merge("RUBYOPT" => "-r#{file.path}"))
      assert status.success?, "production db:prepare failed"
      assert_equal !locks, err.include?("WARNING:")
      assert_includes out, "POLICY:#{locks}:false"
    end
    _out, _err, status = run_rails("db:prepare", command: %w[bundle exec rails])
    assert status.success?, "exact native build migration command failed"
    %w[db:migrate:status db:rollback db:migrate].each do |task|
      _out, _err, status = run_rails(task)
      assert status.success?, "production emergency task failed"
    end
    PG.connect(@url) { |db| assert_equal "0", db.exec("SELECT count(*) FROM users").getvalue(0, 0) }
    # A fresh runtime process ignores the migration secret and keeps runtime locks.
    out, err, status = run_rails("runner", probe)
    assert status.success?, "runtime policy probe failed"
    assert_includes out, "POLICY:true:false"
    refute_includes err, "WARNING:"
  end
end
