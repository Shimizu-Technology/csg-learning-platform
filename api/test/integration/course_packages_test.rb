require "test_helper"
require_relative "../support/course_package_fixture"

class CoursePackagesTest < ActionDispatch::IntegrationTest
  include CoursePackageFixture
  def setup
    @admin = User.create!(clerk_id: "package-admin", email: "package-admin@example.com", role: :admin)
    @instructor = User.create!(clerk_id: "package-instructor", email: "package-instructor@example.com", role: :instructor)
    @student = User.create!(clerk_id: "package-student", email: "package-student@example.com", role: :student)
    @package = package
  end

  test "only admin can preview or import and response does not expose solutions" do
    [ @student, @instructor ].each do |user|
      as_user(user) { post "/api/v1/course_packages/preview", params: { package: @package }, headers: auth_headers, as: :json }
      assert_response :forbidden
      as_user(user) { post "/api/v1/course_packages", params: { package: @package }, headers: auth_headers, as: :json }
      assert_response :forbidden
    end
    as_user(@admin) { post "/api/v1/course_packages/preview", params: { package: @package }, headers: auth_headers, as: :json }
    assert_response :success
    refute_includes response.body, "Staff answer"
    as_user(@admin) { post "/api/v1/course_packages", params: { package: @package }, headers: auth_headers, as: :json }
    assert_response :created
    assert Curriculum.find(JSON.parse(response.body).dig("import", "curriculum_id")).draft?
    refute_includes response.body, "Staff answer"
  end

  test "learner reading imported content cannot see the staff solution" do
    imported = CoursePackageImporter.new(@package).call
    curriculum = Curriculum.find(imported[:curriculum_id])
    cohort = Cohort.create!(curriculum: curriculum, name: "Package learner QA", start_date: Date.current - 2, end_date: Date.current + 18)
    enrollment = Enrollment.create!(user: @student, cohort: cohort, status: :active)
    mod = curriculum.modules.first
    enrollment.module_assignments.find_or_create_by!(curriculum_module: mod) { |assignment| assignment.unlocked = true }
    lesson = mod.lessons.last
    as_user(@student) { get "/api/v1/lessons/#{lesson.id}", headers: auth_headers }
    assert_response :success
    refute_includes response.body, "Staff answer"
    refute JSON.parse(response.body).dig("lesson", "content_blocks", 0).key?("solution")
    as_user(@student) { get "/api/v1/content_blocks/#{lesson.content_blocks.first.id}", headers: auth_headers }
    assert_response :forbidden
  end

  test "malformed and oversized packages are rejected without mutation" do
    [ nil, "bad", {}, { schema_version: 99 }, { body: "x" * (CoursePackageImporter::MAX_BYTES + 1) } ].each do |data|
      assert_no_difference "Curriculum.count" do
        as_user(@admin) { post "/api/v1/course_packages", params: { package: data }, headers: auth_headers, as: :json }
      end
      assert_response :unprocessable_entity
    end
  end

  test "encoded imports preserve unicode and literal teaching code with identical validation" do
    body = "Håfa adai — 海: curl -X DELETE http://localhost:3000/items/1; SELECT * FROM studies; <script>example</script>"
    @package["modules"][0]["lessons"][0]["blocks"][1]["body"] = body
    encoded = Base64.strict_encode64(JSON.generate(@package))
    as_user(@admin) { post "/api/v1/course_packages/preview", params: { package_base64: encoded }, headers: auth_headers, as: :json }
    assert_response :success
    assert_nil JSON.parse(response.body).dig("preview", "existing_curriculum_id")
    as_user(@admin) { post "/api/v1/course_packages", params: { package_base64: encoded }, headers: auth_headers, as: :json }
    assert_response :created
    curriculum = Curriculum.find(JSON.parse(response.body).dig("import", "curriculum_id"))
    assert curriculum.draft?
    assert_equal body, curriculum.modules.first.lessons.first.content_blocks.ordered.second.body
    assert_empty curriculum.cohorts
    as_user(@admin) { post "/api/v1/course_packages", params: { package: @package }, headers: auth_headers, as: :json }
    assert_response :created
    assert JSON.parse(response.body).dig("import", "unchanged")
  end

  test "encoded payload cannot bypass roles or decoded file limits" do
    encoded = Base64.strict_encode64(JSON.generate(@package))
    [ @student, @instructor ].each do |user|
      as_user(user) { post "/api/v1/course_packages", params: { package_base64: encoded }, headers: auth_headers, as: :json }
      assert_response :forbidden
    end
    invalid = [ nil, [], "not base64!", Base64.strict_encode64("[]"), Base64.strict_encode64("{"),
                Base64.strict_encode64([ 255 ].pack("C")), Base64.strict_encode64("x" * (CoursePackageImporter::MAX_BYTES + 1)) ]
    invalid.each do |data|
      assert_no_difference "Curriculum.count" do
        as_user(@admin) { post "/api/v1/course_packages", params: { package_base64: data }, headers: auth_headers, as: :json }
      end
      assert_response :unprocessable_entity
    end
    as_user(@admin) { post "/api/v1/course_packages", params: { package: @package, package_base64: encoded }, headers: auth_headers, as: :json }
    assert_response :unprocessable_entity
  end

  test "admin can preview and import packages with video_segments over base64 and JSON" do
    @package["key"] = "api-video-segments"
    @package["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = "recording"
    @package["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [
      { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 120, "required" => true },
      { "label" => "Bonus Q&A", "start_seconds" => 120, "end_seconds" => 300, "required" => false }
    ]
    encoded = Base64.strict_encode64(JSON.generate(@package))

    as_user(@admin) { post "/api/v1/course_packages/preview", params: { package_base64: encoded }, headers: auth_headers, as: :json }
    assert_response :success

    as_user(@admin) { post "/api/v1/course_packages", params: { package_base64: encoded }, headers: auth_headers, as: :json }
    assert_response :created
    curriculum = Curriculum.find(JSON.parse(response.body).dig("import", "curriculum_id"))
    block = curriculum.modules.ordered.first.lessons.ordered.first.content_blocks.ordered.first
    assert_equal [
      { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 120, "required" => true },
      { "label" => "Bonus Q&A", "start_seconds" => 120, "end_seconds" => 300, "required" => false }
    ], block.metadata["video_segments"]
    assert_equal VideoSegmentSet::CURRENT_VERSION, block.metadata["video_segments_version"]

    # Idempotent re-import over JSON payload
    as_user(@admin) { post "/api/v1/course_packages", params: { package: @package }, headers: auth_headers, as: :json }
    assert_response :created
    assert JSON.parse(response.body).dig("import", "unchanged")
  end

  test "both legacy JSON and base64 transports reject [null] video_segments and NUL labels without mutating existing sections" do
    @package["key"] = "null-segment-parity"
    @package["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = "recording"
    @package["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [
      { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 120, "required" => true }
    ]

    as_user(@admin) { post "/api/v1/course_packages", params: { package: @package }, headers: auth_headers, as: :json }
    assert_response :created
    curriculum = Curriculum.find(JSON.parse(response.body).dig("import", "curriculum_id"))
    block = curriculum.modules.ordered.first.lessons.ordered.first.content_blocks.ordered.first

    null_revision = @package.deep_dup
    null_revision["revision"] = "2026-10-05"
    null_revision["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ nil ]
    encoded_null = Base64.strict_encode64(JSON.generate(null_revision))

    [ "/api/v1/course_packages/preview", "/api/v1/course_packages" ].each do |endpoint|
      as_user(@admin) { post endpoint, params: { package: null_revision }, headers: auth_headers, as: :json }
      assert_response :unprocessable_entity
      assert_includes JSON.parse(response.body).fetch("errors").first, "Recording section 1 must be an object"

      as_user(@admin) { post endpoint, params: { package_base64: encoded_null }, headers: auth_headers, as: :json }
      assert_response :unprocessable_entity
      assert_includes JSON.parse(response.body).fetch("errors").first, "Recording section 1 must be an object"
    end

    # Existing sections remain untouched (not cleared as [])
    assert_equal [ { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 120, "required" => true } ], block.reload.metadata["video_segments"]

    # Embedded NUL character in section label is rejected before saving over both transports
    nul_label = @package.deep_dup
    nul_label["revision"] = "2026-10-06"
    nul_label["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [
      { "label" => "Intro\u0000Bad", "start_seconds" => 0, "end_seconds" => 120, "required" => true }
    ]
    encoded_nul = Base64.strict_encode64(JSON.generate(nul_label))

    [ "/api/v1/course_packages/preview", "/api/v1/course_packages" ].each do |endpoint|
      as_user(@admin) { post endpoint, params: { package: nul_label }, headers: auth_headers, as: :json }
      assert_response :unprocessable_entity
      assert_includes JSON.parse(response.body).fetch("errors").first, "NUL"

      as_user(@admin) { post endpoint, params: { package_base64: encoded_nul }, headers: auth_headers, as: :json }
      assert_response :unprocessable_entity
      assert_includes JSON.parse(response.body).fetch("errors").first, "NUL"
    end
  end

  test "controller preserves main parameter handling for mixed formats, query params, malformed JSON, and empty bodies on both routes" do
    encoded = Base64.strict_encode64(JSON.generate(@package))
    json_headers = auth_headers.merge("CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json")

    [ "/api/v1/course_packages/preview", "/api/v1/course_packages" ].each do |endpoint|
      # 1. Mixed formats in body or across body + query return 422 "Choose one package format"
      assert_no_difference "Curriculum.count" do
        as_user(@admin) do
          post endpoint,
            params: JSON.generate(package: @package, package_base64: encoded),
            headers: json_headers
        end
      end
      assert_response :unprocessable_entity
      assert_equal [ "Choose one package format" ], JSON.parse(response.body).fetch("errors")

      assert_no_difference "Curriculum.count" do
        as_user(@admin) do
          post "#{endpoint}?package[key]=from-query",
            params: JSON.generate(package_base64: encoded),
            headers: json_headers
        end
      end
      assert_response :unprocessable_entity
      assert_equal [ "Choose one package format" ], JSON.parse(response.body).fetch("errors")

      assert_no_difference "Curriculum.count" do
        as_user(@admin) do
          post "#{endpoint}?package_base64=#{CGI.escape(encoded)}",
            params: JSON.generate(package: @package),
            headers: json_headers
        end
      end
      assert_response :unprocessable_entity
      assert_equal [ "Choose one package format" ], JSON.parse(response.body).fetch("errors")

      # 2. Query-only package with JSON body {} behaves identically to main (merges query params)
      as_user(@admin) do
        post "#{endpoint}?package[schema_version]=99",
          params: "{}",
          headers: json_headers
      end
      assert_response :unprocessable_entity
      assert_equal [ "Unsupported schema version" ], JSON.parse(response.body).fetch("errors")

      # 3. Malformed JSON returns 400 Bad Request (same as Rails ActionDispatch::Http::Parameters::ParseError on main)
      assert_no_difference "Curriculum.count" do
        as_user(@admin) do
          post endpoint,
            params: "{bad json",
            headers: json_headers
        end
      end
      assert_response :bad_request

      # 4. Empty JSON body returns 422 Unprocessable Entity (same as ActionController::ParameterMissing on main)
      assert_no_difference "Curriculum.count" do
        as_user(@admin) do
          post endpoint,
            params: "",
            headers: json_headers
        end
      end
      assert_response :unprocessable_entity
    end

    # Query-only package_base64 with JSON body {} succeeds on both routes as on main
    as_user(@admin) do
      post "/api/v1/course_packages/preview?package_base64=#{CGI.escape(encoded)}",
        params: "{}",
        headers: json_headers
    end
    assert_response :success
    assert_equal @package["key"], JSON.parse(response.body).dig("preview", "key")

    as_user(@admin) do
      post "/api/v1/course_packages?package_base64=#{CGI.escape(encoded)}",
        params: "{}",
        headers: json_headers
    end
    assert_response :created
    assert JSON.parse(response.body).dig("import", "curriculum_id").present?
  end

  test "preview response matches OpenAPI contract when reporting skipped study_helper changes" do
    pkg = @package.deep_dup
    pkg["modules"][0]["lessons"][1]["blocks"][0]["study_helper"] = "no_ai_help"
    as_user(@admin) { post "/api/v1/course_packages", params: { package: pkg }, headers: auth_headers, as: :json }
    assert_response :created

    revised = pkg.deep_dup
    revised["revision"] = "2026-10-05"
    revised["modules"][0]["lessons"][1]["blocks"][0]["study_helper"] = "hints_on"
    as_user(@admin) { post "/api/v1/course_packages/preview", params: { package: revised }, headers: auth_headers, as: :json }
    assert_response :success
    body = response.parsed_body
    assert_equal [ {
      "lesson_key" => "exercise-1",
      "lesson_title" => "E1",
      "block_key" => "answer",
      "block_title" => "answer",
      "current" => "no_ai_help",
      "requested" => "hints_on"
    } ], body.dig("preview", "skipped_study_helper_changes")
  end

  test "preview response matches OpenAPI contract when the package's final-project mark would be skipped" do
    pkg = @package.deep_dup
    pkg["modules"][0]["lessons"][1]["blocks"][0]["study_helper_final_project"] = true
    pkg["modules"][0]["lessons"][1]["blocks"] << { "key" => "owner-pick", "block_type" => "exercise", "title" => "Owner pick", "body" => "Build it." }
    as_user(@admin) { post "/api/v1/course_packages", params: { package: pkg }, headers: auth_headers, as: :json }
    assert_response :created
    other = ContentBlock.find_by!(title: "Owner pick")
    StudyHelperFinalProjectMark.new(other).call(marked: true)

    revised = pkg.deep_dup
    revised["revision"] = "2026-10-05"
    as_user(@admin) { post "/api/v1/course_packages/preview", params: { package: revised }, headers: auth_headers, as: :json }
    assert_response :success
    assert_equal({
      "lesson_key" => "exercise-1", "lesson_title" => "E1", "block_key" => "answer", "block_title" => "answer",
      "marked_lesson_id" => other.lesson_id, "marked_lesson_title" => other.lesson.title, "marked_block_title" => "Owner pick"
    }, response.parsed_body.dig("preview", "skipped_final_project_mark"))
  end

  private


  def auth_headers
    { "Authorization" => "Bearer test_token" }
  end

  def as_user(user)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email } }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
