require "test_helper"
require_relative "../support/study_helper_eval_provider"

# The runner's start checks (design note G9): it prints the database it
# would use, then refuses production, any database not on this machine and
# any credential that isn't evaluation configuration, before it reads the
# export, opens the spend history or sends anything.
class StudyHelperEvalSafetyTest < ActiveSupport::TestCase
  include StudyHelperEvalTestSupport

  LOCAL = { database: "csg_eval_test", host: "localhost" }.freeze

  test "a local database passes, after its target is printed" do
    [ { host: "localhost" }, { host: "127.0.0.1" }, { host: "::1" }, {}, { host: "/var/run/postgresql" } ].each do |host|
      out = StringIO.new
      target = StudyHelperEval::StartCheck.run!(out: out, env: {}, rails_env: "test", db_config: { database: "csg_eval_test", **host })
      assert target.local?
      assert_equal "Evaluation target: #{target}\n", out.string
      assert_includes out.string, "csg_eval_test"
    end
  end

  test "production is refused, after the target is printed" do
    out = StringIO.new
    error = assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: out, env: {}, rails_env: ActiveSupport::StringInquirer.new("production"), db_config: LOCAL)
    end
    assert_match "never runs in production", error.message
    assert_equal "Evaluation target: database csg_eval_test on localhost (production)\n", out.string

    with_env("AI_ENV_MODE" => "production") do
      assert_raises(StudyHelperEval::StartCheck::Refused) do
        StudyHelperEval::StartCheck.run!(out: StringIO.new, env: {}, rails_env: "test", db_config: LOCAL)
      end
    end
  end

  test "a database that isn't on this machine is refused, after the target is printed" do
    out = StringIO.new
    error = assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: out, env: {}, rails_env: "test", db_config: { database: "neondb", host: "ep-cool-12345.ap-southeast-1.aws.neon.tech" })
    end
    assert_match "only against a database on this machine", error.message
    assert_equal "Evaluation target: database neondb on ep-cool-12345.ap-southeast-1.aws.neon.tech (test)\n", out.string

    # libpq's PGHOST counts when the config names no host, and hostaddr wins.
    assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: StringIO.new, env: { "PGHOST" => "db.example.test" }, rails_env: "test", db_config: { database: "x" })
    end
    assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: StringIO.new, env: {}, rails_env: "test", db_config: { database: "x", host: "localhost", hostaddr: "10.1.2.3" })
    end
  end

  test "production and delivery credentials are refused" do
    StudyHelperEval::StartCheck::FORBIDDEN_ENV.each do |key|
      error = assert_raises(StudyHelperEval::StartCheck::Refused) do
        StudyHelperEval::StartCheck.run!(out: StringIO.new, env: { key => "set" }, rails_env: "test", db_config: LOCAL)
      end
      assert_match key, error.message
    end
    assert StudyHelperEval::StartCheck.run!(out: StringIO.new, env: { "ANTHROPIC_API_KEY" => " " }, rails_env: "test", db_config: LOCAL)
  end

  test "a refused run reads nothing, writes nothing and sends nothing" do
    provider = StudyHelperEvalProvider.new.install!
    out = StringIO.new
    runner = StudyHelperEval::Runner.new(eval_settings, env: { "ANTHROPIC_API_KEY" => "production-key" }, out: out)
    schools = School.count

    assert_raises(StudyHelperEval::StartCheck::Refused) { runner.run }
    assert_match "Evaluation target:", out.string
    assert_empty provider.requests
    refute File.exist?(File.join(@eval_dir, "history.json"))
    refute Dir.exist?(File.join(@eval_dir, "reports"))
    assert_equal schools, School.count
  end

  test "settings come only from evaluation configuration, read after the start checks" do
    out = StringIO.new
    runner = StudyHelperEval::Runner.new(env: { "AI_EVAL_EXPORT_PATH" => EXPORT_PATH }, out: out)
    error = assert_raises(StudyHelperEval::StartCheck::Refused) { runner.run }
    assert_match "Evaluation configuration is incomplete", error.message
    assert_match "Evaluation target:", out.string

    settings = StudyHelperEval::Runner.settings_from_env(
      "AI_EVAL_EXPORT_PATH" => EXPORT_PATH, "ANTHROPIC_EVAL_API_KEY" => "eval-key", "AI_EVAL_ALLOWANCE_MICRODOLLARS" => "100000000",
      "AI_EVAL_APPROVAL_REF" => "Phase 1", "AI_EVAL_SPEND_HISTORY_PATH" => "/tmp/history.json", "AI_EVAL_SUITES" => "realistic"
    )
    assert_equal [ 100_000_000, "Phase 1", [ "realistic" ] ],
      [ settings.evaluation_config.allowance_microdollars, settings.evaluation_config.approval_reference, settings.suites ]
  end

  test "a second run can't share the spend history while one holds it" do
    path = File.join(@eval_dir, "history.json")
    first = StudyHelperEval::History.open(path)
    error = assert_raises(StudyHelperEval::StartCheck::Refused) { StudyHelperEval::History.open(path) }
    assert_match "Another evaluation run", error.message
  ensure
    first&.close
  end

  private

  def with_env(values)
    original = values.keys.to_h { |key| [ key, ENV[key] ] }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    original.each { |key, value| ENV[key] = value }
  end
end
