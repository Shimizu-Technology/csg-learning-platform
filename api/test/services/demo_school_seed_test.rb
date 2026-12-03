require "test_helper"

class DemoSchoolSeedTest < ActiveSupport::TestCase
  Config = Struct.new(:database, :configuration_hash)

  test "refuses production whatever the database" do
    error = assert_raises(DemoSchoolSeed::Refused) do
      DemoSchoolSeed.check_target!(env: ActiveSupport::EnvironmentInquirer.new("production"), config: Config.new("csg_qa_1_2", { host: "localhost" }))
    end
    assert_equal "production", error.reason
  end

  test "refuses databases that are not local QA or Hafa build databases" do
    test_env = ActiveSupport::EnvironmentInquirer.new("test")
    [ [ "csg_learning_development", "localhost" ], [ "csg_learning_test", nil ], [ "csg_production", "localhost" ], [ "csg_qa_1_2", "db.example.com" ] ].each do |database, host|
      error = assert_raises(DemoSchoolSeed::Refused, database) do
        DemoSchoolSeed.check_target!(env: test_env, config: Config.new(database, { host: host }))
      end
      assert_equal "unsafe_database", error.reason
    end
    local = Object.new.tap { |c| c.define_singleton_method(:select_one) { |_sql| { "database" => "hafa_w3a_brand_test", "address" => nil } } }
    assert_nil DemoSchoolSeed.check_target!(env: test_env, config: Config.new("csg_qa_hafa_w3a_42_1700000000", { host: "localhost" }), connection: local)
    assert_nil DemoSchoolSeed.check_target!(env: test_env, config: Config.new("hafa_w3a_brand_test", {}), connection: local)
  end

  test "refuses when the live connection is not the local QA database the config names" do
    test_env = ActiveSupport::EnvironmentInquirer.new("test")
    config = Config.new("hafa_w3a_brand_test", { host: "localhost" })
    live = ->(database, address) { Object.new.tap { |c| c.define_singleton_method(:select_one) { |_sql| { "database" => database, "address" => address } } } }

    [ [ "csg_learning_development", nil ], [ "hafa_w3a_brand_test", "10.0.0.5" ], [ "neondb", "54.1.2.3" ] ].each do |database, address|
      error = assert_raises(DemoSchoolSeed::Refused) { DemoSchoolSeed.check_target!(env: test_env, config: config, connection: live.call(database, address)) }
      assert_equal "unsafe_connection", error.reason
    end
    [ nil, "127.0.0.1", "::1" ].each do |address|
      assert_nil DemoSchoolSeed.check_target!(env: test_env, config: config, connection: live.call("csg_qa_hafa_w3a_1_2", address))
    end
  end

  test "dry run writes nothing and apply needs the confirmation every time" do
    with_any_target do
      assert_equal "would_create", DemoSchoolSeed.new.run[:status]
      assert_equal 0, School.count

      error = assert_raises(DemoSchoolSeed::Refused) { DemoSchoolSeed.new(apply: true).run }
      assert_equal "confirmation_missing", error.reason
      assert_raises(DemoSchoolSeed::Refused) { DemoSchoolSeed.new(apply: true, confirm: "yes").run }
      assert_equal 0, School.count
    end
  end

  test "apply creates the synthetic school after CSG and is repeat-safe" do
    student = User.create!(clerk_id: "demo_seed_student", email: "demo-seed-student@example.com")
    with_any_target do
      result = DemoSchoolSeed.new(apply: true, confirm: DemoSchoolSeed::CONFIRMATION, members: { student => "student" }).run
      assert_equal "created", result[:status]
      assert_equal "updated", DemoSchoolSeed.new(apply: true, confirm: DemoSchoolSeed::CONFIRMATION, members: { student => "student" }).run[:status]
    end

    school = School.find_by!(slug: "actualize-demo")
    assert_operator school.id, :>, School::CSG_ID
    assert School.csg
    assert_equal [ "Actualize", "America/Chicago", "#0f766e", "support@example.com", "Actualize via Hafa Class", nil ],
                 school.slice(:name, :time_zone, :accent_color, :support_email, :email_sender_name, :logo_url).values
    assert_equal [ [ "student", "active" ] ], school.school_memberships.pluck(:role, :state)
    assert_equal "school", SchoolBranding.for(student).source
  end

  test "brand comes from env or a local folder, with neutral fallbacks and no committed asset" do
    assert_equal [ "#0f766e", nil, [] ], DemoSchoolSeed.brand({}).then { |attrs, warnings| [ attrs[:accent_color], attrs[:logo_url], warnings ] }

    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "client-logo.png"), "png")
      File.write(File.join(dir, "client-favicon.png"), "png")
      File.write(File.join(dir, "notes.txt"), "ignored")
      File.write(File.join(dir, "accent.txt"), "Primary: #1D4ED8\n")
      attrs, warnings = DemoSchoolSeed.brand("DEMO_SCHOOL_BRAND_DIR" => dir)
      assert_equal [ "#1d4ed8", "/qa-demo-brand/client-logo.png", [] ], [ attrs[:accent_color], attrs[:logo_url], warnings ]
      assert School.new(attrs.merge(slug: "actualize-demo")).valid?

      File.write(File.join(dir, "accent.txt"), "#ffcc00")
      attrs, warnings = DemoSchoolSeed.brand("DEMO_SCHOOL_BRAND_DIR" => dir)
      assert_equal "#0f766e", attrs[:accent_color], "too light for white text falls back"
      assert_match(/3:1/, warnings.join)

      attrs, = DemoSchoolSeed.brand("DEMO_SCHOOL_BRAND_DIR" => dir, "DEMO_SCHOOL_ACCENT" => "#7c2d12", "DEMO_SCHOOL_LOGO_URL" => "https://example.com/mark.svg")
      assert_equal [ "#7c2d12", "https://example.com/mark.svg" ], attrs.values_at(:accent_color, :logo_url)
    end

    attrs, warnings = DemoSchoolSeed.brand("DEMO_SCHOOL_LOGO_URL" => "javascript:alert(1)", "DEMO_SCHOOL_BRAND_DIR" => "/nonexistent")
    assert_nil attrs[:logo_url]
    assert_match(/letter tile/, warnings.join)
  end

  private

  # The suite's own database is not a QA one; the target check has its own test.
  def with_any_target
    original = DemoSchoolSeed.method(:check_target!)
    DemoSchoolSeed.define_singleton_method(:check_target!) { |**| nil }
    yield
  ensure
    DemoSchoolSeed.define_singleton_method(:check_target!, original)
  end
end
