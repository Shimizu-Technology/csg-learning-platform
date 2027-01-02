require "test_helper"

class FilterParameterLoggingTest < ActionDispatch::IntegrationTest
  def setup
    @curriculum = Curriculum.create!(name: "Synthetic Log Filter Course")
    @cohort = Cohort.create!(curriculum: @curriculum, name: "QA Log Filter Cohort", start_date: Date.current, status: :active)
    @module = CurriculumModule.create!(
      curriculum: @curriculum,
      name: "QA Module",
      position: 0,
      day_offset: 0,
      schedule_days: "weekdays"
    )
    @lesson = Lesson.create!(curriculum_module: @module, title: "QA Lesson", position: 0, release_day: 0)
    @exercise = @lesson.content_blocks.create!(
      block_type: :exercise,
      position: 0,
      title: "QA Text Exercise",
      body: "Write a solution.",
      filename: "solution.rb",
      submission_type: :text_submission
    )
    @repo_exercise = @lesson.content_blocks.create!(
      block_type: :exercise,
      position: 1,
      title: "QA Repo Exercise",
      body: "Submit a repository URL.",
      submission_type: :repo_url_submission
    )

    @student = User.create!(
      clerk_id: "clerk_qa_logfilter_student",
      email: "student+qa-logfilter@example.invalid",
      first_name: "Student",
      last_name: "QaLogFilter",
      role: :student
    )
    @admin = User.create!(
      clerk_id: "clerk_qa_logfilter_admin",
      email: "admin+qa-logfilter@example.invalid",
      first_name: "Admin",
      last_name: "QaLogFilter",
      role: :admin
    )

    @enrollment = Enrollment.create!(user: @student, cohort: @cohort, status: :active)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: @module, unlocked: true)
  end

  test "exact-match parameter filters scrub code fields including nested files content while preserving ids" do
    parameter_filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    filtered = parameter_filter.filter(
      "content_block_id" => @exercise.id,
      "content_type" => "video/mp4",
      "s3_video_content_type" => "video/mp4",
      "github_code_url" => "https://github.com/org/repo",
      "source_code" => "visible_non_exact",
      "text_format" => "markdown",
      "notes_count" => 3,
      "files_count" => 2,
      "stdin_mode" => "pipe",
      "starter_code_language" => "ruby",
      "include_solution" => true,
      "code" => "QA_MARKER_UNIT_CODE_1a2b",
      "text" => "QA_MARKER_UNIT_TEXT_3c4d",
      "notes" => "QA_MARKER_UNIT_NOTES_5e6f",
      "content" => "QA_MARKER_UNIT_CONTENT_7a8b",
      "files" => [ { "path" => "main.rb", "content" => "QA_MARKER_UNIT_FILE_9c0d" } ],
      "attachments" => [ { "path" => "helper.rb", "content" => "QA_MARKER_UNIT_NESTED_CONTENT_2e3f" } ],
      "stdin" => "QA_MARKER_UNIT_STDIN_4a5b",
      "starter_code" => "QA_MARKER_UNIT_STARTER_6c7d",
      "solution" => "QA_MARKER_UNIT_SOLUTION_5d1c",
      "submission_config" => {
        "runner" => {
          "enabled" => true,
          "language" => "ruby",
          "starter_code" => "QA_MARKER_UNIT_RUNNER_STARTER_8e9f",
          "checks" => [ { "id" => "c1", "name" => "Check", "code" => "QA_MARKER_UNIT_CHECK_CODE_0a1b" } ]
        }
      }
    )

    assert_equal @exercise.id, filtered["content_block_id"]
    assert_equal "video/mp4", filtered["content_type"]
    assert_equal "video/mp4", filtered["s3_video_content_type"]
    assert_equal "https://github.com/org/repo", filtered["github_code_url"]
    assert_equal "visible_non_exact", filtered["source_code"]
    assert_equal "markdown", filtered["text_format"]
    assert_equal 3, filtered["notes_count"]
    assert_equal 2, filtered["files_count"]
    assert_equal "pipe", filtered["stdin_mode"]
    assert_equal "ruby", filtered["starter_code_language"]
    assert_equal true, filtered["include_solution"]

    %w[code text notes content files stdin starter_code solution].each do |key|
      assert_equal "[FILTERED]", filtered[key], "Expected #{key} to be filtered"
    end
    assert_equal [ { "path" => "helper.rb", "content" => "[FILTERED]" } ], filtered["attachments"]
    assert_equal "[FILTERED]", filtered.dig("submission_config", "runner", "starter_code")
    assert_equal "[FILTERED]", filtered.dig("submission_config", "runner", "checks", 0, "code")

    # Confirm Rails filters nested files[][content] by key name as well as files itself.
    content_only_filter = ActiveSupport::ParameterFilter.new([ /\Acontent\z/ ])
    nested_files = content_only_filter.filter(
      "content_block_id" => @exercise.id,
      "files" => [ { "path" => "main.rb", "content" => "QA_MARKER_NESTED_FILE_CONTENT_f1e2" } ]
    )
    assert_equal @exercise.id, nested_files["content_block_id"]
    assert_equal [ { "path" => "main.rb", "content" => "[FILTERED]" } ], nested_files["files"]
  end

  test "accepted hand-in filters learner code markers from request logs while logging content_block_id" do
    markers = build_markers("ACCEPTED_HANDIN")

    logs = capture_request_logs do
      as_user(@student) do
        post "/api/v1/submissions",
          params: {
            content_block_id: @exercise.id,
            cohort_id: @cohort.id,
            text: "def solve; '#{markers[:text]}'; end",
            notes: "Learner note #{markers[:notes]}",
            content: "Direct content #{markers[:content]}",
            files: [ { path: "solution.rb", content: "puts '#{markers[:file_content]}'" } ],
            stdin: "input #{markers[:stdin]}",
            starter_code: "def starter; '#{markers[:starter_code]}'; end"
          },
          headers: auth_headers,
          as: :json
      end
    end

    assert_response :created
    assert_request_logs_scrubbed(logs, markers: markers, content_block_id: @exercise.id)
  end

  test "refused hand-in (422) filters learner code markers from request logs while logging content_block_id" do
    markers = build_markers("REFUSED_HANDIN")

    logs = capture_request_logs do
      as_user(@student) do
        post "/api/v1/submissions",
          params: {
            content_block_id: @repo_exercise.id,
            cohort_id: @cohort.id,
            text: "def solve; '#{markers[:text]}'; end",
            notes: "Refused note #{markers[:notes]}",
            content: "Refused content #{markers[:content]}",
            files: [ { path: "solution.rb", content: "puts '#{markers[:file_content]}'" } ],
            stdin: "refused #{markers[:stdin]}",
            starter_code: "def starter; '#{markers[:starter_code]}'; end"
          },
          headers: auth_headers,
          as: :json
      end
    end

    assert_response :unprocessable_entity
    assert_request_logs_scrubbed(logs, markers: markers, content_block_id: @repo_exercise.id)
  end

  test "accepted author save of a content block filters code markers from request logs while logging content_block_id" do
    markers = build_markers("ACCEPTED_AUTHOR")

    logs = capture_request_logs do
      as_user(@admin) do
        patch "/api/v1/content_blocks/#{@exercise.id}",
          params: {
            content_block_id: @exercise.id,
            title: "Updated QA Exercise",
            solution: "def reference_solution\n  '#{markers[:solution]}'\nend",
            text: "Author text #{markers[:text]}",
            notes: "Author notes #{markers[:notes]}",
            content: "Author content #{markers[:content]}",
            files: [ { path: "starter.rb", content: "puts '#{markers[:file_content]}'" } ],
            stdin: "author stdin #{markers[:stdin]}",
            submission_config: {
              runner: {
                enabled: true,
                language: "ruby",
                starter_code: "def greet\n  '#{markers[:starter_code]}'\nend",
                checks: [ { id: "c1", name: "Greets", code: "assert_equal '#{markers[:code]}', greet" } ]
              }
            }
          },
          headers: auth_headers,
          as: :json
      end
    end

    assert_response :success
    @exercise.reload
    assert_includes @exercise.solution, markers[:solution]
    assert_includes @exercise.submission_config.dig("runner", "starter_code"), markers[:starter_code]
    assert_request_logs_scrubbed(logs, markers: markers, content_block_id: @exercise.id, filtered_keys: AUTHOR_FILTERED_KEYS)
  end

  test "refused author save of a content block filters code markers from request logs while logging content_block_id" do
    markers = build_markers("REFUSED_AUTHOR")

    logs = capture_request_logs do
      as_user(@admin) do
        patch "/api/v1/content_blocks/#{@exercise.id}",
          params: {
            content_block_id: @exercise.id,
            title: "Refused QA Exercise",
            solution: "def reference_solution\n  '#{markers[:solution]}'\nend",
            text: "Refused author text #{markers[:text]}",
            notes: "Refused author notes #{markers[:notes]}",
            content: "Refused author content #{markers[:content]}",
            files: [ { path: "starter.rb", content: "puts '#{markers[:file_content]}'" } ],
            stdin: "refused author stdin #{markers[:stdin]}",
            submission_config: {
              runner: {
                enabled: true,
                language: "unsupported_lang",
                starter_code: "def greet\n  '#{markers[:starter_code]}'\nend",
                checks: [ { id: "c1", name: "Greets", code: "assert_equal '#{markers[:code]}', greet" } ]
              }
            }
          },
          headers: auth_headers,
          as: :json
      end
    end

    assert_response :unprocessable_entity
    assert_request_logs_scrubbed(logs, markers: markers, content_block_id: @exercise.id, filtered_keys: AUTHOR_FILTERED_KEYS)
  end

  private

  HANDIN_FILTERED_KEYS = %w[text notes content files stdin starter_code].freeze
  AUTHOR_FILTERED_KEYS = %w[text notes content files stdin starter_code solution].freeze

  def build_markers(tag)
    {
      text: "QA_MARKER_#{tag}_TEXT_7f3a",
      notes: "QA_MARKER_#{tag}_NOTES_9b2c",
      content: "QA_MARKER_#{tag}_CONTENT_6a1f",
      file_content: "QA_MARKER_#{tag}_FILE_CONTENT_4d8e",
      stdin: "QA_MARKER_#{tag}_STDIN_3c5b",
      starter_code: "QA_MARKER_#{tag}_STARTER_CODE_8e4d",
      solution: "QA_MARKER_#{tag}_SOLUTION_5d1c",
      code: "QA_MARKER_#{tag}_CODE_2f9a"
    }
  end

  def capture_request_logs
    io = StringIO.new
    original_rails = Rails.logger
    original_ac = ActionController::Base.logger
    logger = ActiveSupport::Logger.new(io)
    logger.level = :debug
    Rails.logger = logger
    ActionController::Base.logger = logger
    yield
    io.string
  ensure
    Rails.logger = original_rails
    ActionController::Base.logger = original_ac
  end

  def assert_request_logs_scrubbed(logs, markers:, content_block_id:, filtered_keys: HANDIN_FILTERED_KEYS)
    assert_includes logs, "Parameters:"
    assert_match(/"content_block_id"\s*=>\s*#{content_block_id}\b/, logs)

    filtered_keys.each do |key|
      assert_match(/"#{key}"\s*=>\s*"\[FILTERED\]"/, logs, "Expected #{key} to be logged as [FILTERED]")
    end

    markers.each do |field, marker|
      refute_includes logs, marker, "Expected #{field} marker #{marker} to be filtered from request logs"
    end
  end

  def auth_headers = { "Authorization" => "Bearer test_token" }

  def as_user(person)
    payload = {
      "sub" => person.clerk_id,
      "email" => person.email,
      "first_name" => person.first_name,
      "last_name" => person.last_name
    }
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
