require "test_helper"

# Captured on origin/main at 92642b5f. To regenerate, fetch origin and create a
# disposable worktree at the chosen main commit. Copy this test to the same path
# in that worktree, guard and print a unique local test DATABASE_URL, then run
# RAILS_ENV=test bin/rails db:create db:schema:load and:
# CAPTURE_CURRICULUM_AUTHORING_GOLDENS=/absolute/path/to/school_curriculum_authoring_legacy.json \
#   bin/rails test test/integration/school_curriculum_authoring_legacy_parity_test.rb
# Point the output at api/test/fixtures in the PR worktree, update the baseline
# SHA above, and drop the disposable database. CI reads the committed fixture.
class SchoolCurriculumAuthoringLegacyParityTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @old_details = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @old_details
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "flag-off CSG curriculum authoring bytes survive equivalent memberships, other-school roles and stale selectors" do
    travel_to Time.utc(2026, 11, 29, 10) do
      school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
      admin = User.create!(id: 31001, email: "parity-c-admin@example.test", clerk_id: "parity-c-admin", role: :admin, first_name: "CSG", last_name: "Admin")
      teacher = User.create!(id: 31002, email: "parity-c-teacher@example.test", clerk_id: "parity-c-teacher", role: :instructor, first_name: "CSG", last_name: "Inst")
      student = User.create!(id: 31003, email: "parity-c-student@example.test", clerk_id: "parity-c-student", role: :student, first_name: "CSG", last_name: "Student")

      curriculum = Curriculum.create!(id: 31101, name: "CSG Parity Curriculum", status: :active)
      mod = curriculum.modules.create!(id: 31201, name: "Week One", position: 0, schedule_days: "daily")
      lesson = mod.all_lessons.create!(id: 31301, title: "Parity Lesson", lesson_type: :exercise, position: 0, release_day: 0, published: true)
      objective = curriculum.learning_objectives.create!(id: 31401, code: "PAR.1", title: "Parity Objective", success_criteria: "Pass parity")
      rubric = curriculum.rubrics.create!(
        id: 31501,
        title: "Parity Rubric",
        rubric_criteria_attributes: [ { title: "Quality", description: "Matches bytes", learning_objective: objective } ]
      )
      rubric.rubric_criteria.sole.update_columns(id: 31502)
      exercise = lesson.content_blocks.create!(
        id: 31601,
        block_type: :exercise, position: 0, title: "Parity Exercise",
        body: "Complete exercise", solution: "Parity secret solution",
        filename: "parity.rb", submission_type: :text_submission, rubric: rubric
      )
      checkpoint = lesson.content_blocks.create!(id: 31602, block_type: :checkpoint, position: 1, title: "Parity Check")
      checkpoint.create_knowledge_check!(
        id: 31701,
        prompt: "Parity question?", options: %w[Yes No], correct_option: 0, explanation: "Yes is right", learning_objective: objective
      )
      video = lesson.content_blocks.create!(
        id: 31603,
        block_type: :video, position: 2, title: "Parity Video",
        s3_video_key: "content_videos/00000000-0000-0000-0000-000000000001/parity.mp4",
        s3_video_content_type: "video/mp4", s3_video_size: 2048, s3_video_duration_seconds: 120,
        s3_video_uploaded_by: admin, s3_video_uploaded_at: Time.current
      )
      lesson.objective_alignments.create!(id: 31801, learning_objective: objective, content_block: exercise, position: 0)
      exercise.exercise_check_policies.create!(id: 31901, version: 1, active: true, required_checks: [ "rspec" ], allowed_app_slugs: [ "github-actions" ], created_by: admin)

      cohort = Cohort.create!(id: 32001, name: "CSG Cohort 1", curriculum: curriculum, start_date: Date.current - 2, status: :active)
      second_cohort = Cohort.create!(id: 32002, name: "CSG Cohort 2", curriculum: curriculum, start_date: Date.current - 1, status: :active)
      cohort.cohort_instructor_assignments.create!(id: 32101, user: teacher, can_edit_lessons: true, edit_granted_by: admin, edit_granted_at: Time.current)
      enrollment = cohort.enrollments.create!(id: 32201, user: student, status: :active)
      enrollment.mark_joined!
      enrollment.module_assignments.create!(id: 32301, curriculum_module: mod, unlocked: true)

      other_curriculum = Curriculum.create!(id: 31102, name: "Other Curriculum", status: :active)
      other_mod = other_curriculum.modules.create!(id: 31202, name: "Other Module", position: 0)
      old_lesson = other_mod.all_lessons.create!(id: 31302, title: "Old Lesson", position: 0, release_day: 0, published: true)
      old_video = old_lesson.content_blocks.create!(id: 31604, block_type: :video, position: 0, title: "Old Video")
      other_objective = other_curriculum.learning_objectives.create!(id: 31402, code: "OTHER", title: "Other Objective", success_criteria: "Pass")
      other_only = User.create!(id: 31004, email: "parity-other@example.test", clerk_id: "parity-other", role: :instructor)
      other = School.create!(id: 32501, name: "Other school", slug: "other", time_zone: "UTC")
      other.school_memberships.create!(user: other_only, role: :instructor, state: :active)
      copy = CurriculumCopy.create!(id: 32401, cohort: cohort, source_curriculum: other_curriculum, copy_curriculum: curriculum, created_by: admin)
      [ [ "Lesson", old_lesson, lesson ], [ "ContentBlock", old_video, video ] ].each do |type, from, to|
        copy.content_redirects.create!(id: from.id, cohort: cohort, record_type: type, old_id: from.id, new_id: to.id)
      end

      package = {
        "schema_version" => 1, "key" => "parity-pkg", "revision" => "1.0.0", "title" => "Parity Package", "total_weeks" => 1,
        "modules" => [ {
          "key" => "m1", "title" => "M1", "total_days" => 5, "schedule_days" => "weekdays",
          "lessons" => [ {
            "key" => "l1", "title" => "L1", "lesson_type" => "reading", "release_day" => 0, "required" => true,
            "blocks" => [ { "key" => "b1", "block_type" => "text", "title" => "B1", "body" => "Hello" } ]
          } ]
        } ]
      }

      requests = [
        [ :get, "/api/v1/curricula", admin, nil, :ok ],
        [ :get, "/api/v1/curricula", student, nil, :forbidden ],
        [ :get, "/api/v1/curricula/#{curriculum.id}", teacher, nil, :ok ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/curriculum_copy?source_curriculum_id=#{curriculum.id}", admin, nil, :ok ],
        [ :get, "/api/v1/curricula/#{curriculum.id}/modules", teacher, nil, :ok ],
        [ :get, "/api/v1/modules/#{mod.id}", admin, nil, :ok ],
        [ :get, "/api/v1/modules/#{mod.id}", student, nil, :ok ],
        [ :get, "/api/v1/modules/#{mod.id}/lessons", teacher, nil, :ok ],
        [ :get, "/api/v1/lessons/#{lesson.id}", admin, nil, :ok ],
        [ :get, "/api/v1/lessons/#{lesson.id}?cohort_id=#{cohort.id}&view=student", admin, nil, :ok ],
        [ :get, "/api/v1/lessons/#{lesson.id}", student, nil, :ok ],
        [ :get, "/api/v1/lessons/#{lesson.id}/block_editor", teacher, nil, :ok ],
        [ :get, "/api/v1/lessons/#{lesson.id}/content_blocks", teacher, nil, :ok ],
        [ :get, "/api/v1/content_blocks/#{exercise.id}", teacher, nil, :ok ],
        [ :get, "/api/v1/content_blocks/#{video.id}/video_stream", student, nil, :ok ],
        [ :patch, "/api/v1/content_blocks/#{video.id}/video_progress", student, { last_position_seconds: 15, total_watched_seconds: 15, duration_seconds: 120 }, :ok ],
        [ :get, "/api/v1/content_blocks/#{exercise.id}/check_policy", teacher, nil, :ok ],
        [ :get, "/api/v1/learning_objectives?curriculum_id=#{curriculum.id}", teacher, nil, :ok ],
        [ :get, "/api/v1/rubrics?curriculum_id=#{curriculum.id}", teacher, nil, :ok ],
        [ :post, "/api/v1/course_packages/preview", admin, { package: package }, :ok ],
        [ :post, "/api/v1/lessons/#{lesson.id}/move", admin, { module_id: mod.id, release_day: 0, position: 0, dry_run: true, base_updated_at: lesson.updated_at.iso8601(6) }, :ok ],
        [ :patch, "/api/v1/lessons/#{lesson.id}/editor", admin, { editor: { base_updated_at: Time.current.yesterday.iso8601 } }, :conflict ],
        [ :put, "/api/v1/lessons/#{lesson.id}/block_editor", admin, { lesson: { base_updated_at: Time.current.yesterday.iso8601 } }, :conflict ],
        [ :post, "/api/v1/lessons/#{lesson.id}/move", admin, { module_id: mod.id, release_day: 0, position: 0, base_updated_at: Time.current.yesterday.iso8601 }, :conflict ],
        [ :get, "/api/v1/lessons/#{old_lesson.id}?cohort_id=#{cohort.id}", student, nil, :ok ],
        [ :get, "/api/v1/content_blocks/#{old_video.id}/video_stream?cohort_id=#{cohort.id}", student, nil, :ok ],
        [ :post, "/api/v1/cohorts/#{second_cohort.id}/curriculum_copy", admin, { source_curriculum_id: other_curriculum.id }, :conflict ],
        [ :get, "/api/v1/lessons/#{lesson.id}/block_editor", other_only, nil, :forbidden ],
        [ :get, "/api/v1/lessons/39999", admin, nil, :not_found ],
        [ :get, "/api/v1/lessons/#{old_lesson.id}?cohort_id=#{second_cohort.id}", student, nil, :forbidden ],
        [ :get, "/api/v1/content_blocks/39999", admin, nil, :not_found ],
        [ :put, "/api/v1/lessons/#{lesson.id}/objective_alignments", admin, { alignments: [ { learning_objective_id: other_objective.id } ] }, :unprocessable_entity ],
        [ :put, "/api/v1/lessons/#{lesson.id}/objective_alignments", admin, { alignments: [ { learning_objective_id: 39999 } ] }, :unprocessable_entity ],
        [ :get, "/api/v1/content_blocks/#{video.id}/video_stream?version_id=unknown", student, nil, :service_unavailable, false ],
        [ :get, "/api/v1/content_blocks/#{video.id}/video_stream?version_id=unknown", student, nil, :not_found ],
        [ :post, "/api/v1/video_presign", admin, { filename: "parity clip.mp4", content_type: "video/mp4" }, :ok ],
        [ :post, "/api/v1/content_blocks/#{video.id}/video_presign", admin, { filename: "parity clip.mp4", content_type: "video/mp4" }, :ok ]
      ]

      baseline = legacy_responses(requests)
      [ admin, teacher, student ].each do |user|
        school.school_memberships.create!(user: user, role: user.role, state: :active)
      end
      other.school_memberships.create!(user: admin, role: :student, state: :revoked)
      other.school_memberships.create!(user: student, role: :admin, state: :active)
      stale_selector = legacy_responses(requests, selector: "stale-school")

      if (output = ENV["CAPTURE_CURRICULUM_AUTHORING_GOLDENS"]).present?
        File.write(output, JSON.pretty_generate(baseline) + "\n")
      end
      golden_path = output.presence || Rails.root.join("test/fixtures/school_curriculum_authoring_legacy.json")
      expected = JSON.parse(File.read(golden_path))
      assert_equal expected.size, baseline.size
      requests.each_with_index do |(method, path, _, _, _, _), idx|
        assert_equal expected[idx], baseline[idx], "#{method} #{path}"
        assert_equal expected[idx], stale_selector[idx], "#{method} #{path} with memberships and stale selector"
      end
    end
  end

  private

  VOLATILE_HEADERS = %w[x-request-id x-runtime date].freeze

  def legacy_responses(requests, selector: nil)
    captured = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      captured = requests.map do |method, path, user, params, expected_status, configured|
        headers = { "Authorization" => "Bearer #{user.clerk_id}" }
        headers["X-School-Slug"] = selector if selector
        with_stubbed_s3(configured: configured != false) do
          public_send(method, path, headers: headers, params: params, as: :json)
        end
        assert_response expected_status, "#{method} #{path}"
        [ response.status, response.body.dup, normalized_headers(response) ]
      end
      raise ActiveRecord::Rollback
    end
    captured
  end

  def normalized_headers(resp)
    resp.headers.to_h
      .reject { |key, _| VOLATILE_HEADERS.include?(key.downcase) }
      .sort.to_h
  end

  def with_stubbed_s3(configured:)
    configured_method = S3Service.method(:configured?)
    url_method = S3Service.method(:generate_presigned_url)
    post_method = S3Service.method(:generate_presigned_post)
    uuid = SecureRandom.method(:uuid)
    S3Service.define_singleton_method(:configured?) { configured }
    S3Service.define_singleton_method(:generate_presigned_post) do |key, content_type|
      Struct.new(:url, :fields).new("https://s3.example.test/uploads", { key: key, "Content-Type" => content_type })
    end
    SecureRandom.define_singleton_method(:uuid) { "00000000-0000-4000-8000-000000000010" }
    S3Service.define_singleton_method(:generate_presigned_url) { |key, **| "https://s3.example.test/#{key}" }
    yield
  ensure
    S3Service.define_singleton_method(:configured?, configured_method)
    S3Service.define_singleton_method(:generate_presigned_url, url_method)
    S3Service.define_singleton_method(:generate_presigned_post, post_method)
    SecureRandom.define_singleton_method(:uuid, uuid)
  end
end
