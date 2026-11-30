require "test_helper"

class SchoolCurriculumAuthoringLegacyParityTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "flag-off CSG curriculum authoring bytes survive equivalent memberships, other-school roles and stale selectors" do
    travel_to Time.utc(2026, 11, 29, 10) do
      school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
      admin = User.create!(email: "parity-c-admin@example.test", clerk_id: "parity-c-admin", role: :admin, first_name: "CSG", last_name: "Admin")
      teacher = User.create!(email: "parity-c-teacher@example.test", clerk_id: "parity-c-teacher", role: :instructor, first_name: "CSG", last_name: "Inst")
      student = User.create!(email: "parity-c-student@example.test", clerk_id: "parity-c-student", role: :student, first_name: "CSG", last_name: "Student")

      curriculum = Curriculum.create!(name: "CSG Parity Curriculum", status: :active)
      mod = curriculum.modules.create!(name: "Week One", position: 0, schedule_days: "daily")
      lesson = mod.all_lessons.create!(title: "Parity Lesson", lesson_type: :exercise, position: 0, release_day: 0, published: true)
      objective = curriculum.learning_objectives.create!(code: "PAR.1", title: "Parity Objective", success_criteria: "Pass parity")
      rubric = curriculum.rubrics.create!(
        title: "Parity Rubric",
        rubric_criteria_attributes: [ { title: "Quality", description: "Matches bytes", learning_objective: objective } ]
      )
      exercise = lesson.content_blocks.create!(
        block_type: :exercise, position: 0, title: "Parity Exercise",
        body: "Complete exercise", solution: "Parity secret solution",
        filename: "parity.rb", submission_type: :text_submission, rubric: rubric
      )
      checkpoint = lesson.content_blocks.create!(block_type: :checkpoint, position: 1, title: "Parity Check")
      checkpoint.create_knowledge_check!(
        prompt: "Parity question?", options: %w[Yes No], correct_option: 0, explanation: "Yes is right", learning_objective: objective
      )
      video = lesson.content_blocks.create!(
        block_type: :video, position: 2, title: "Parity Video",
        s3_video_key: "content_videos/00000000-0000-0000-0000-000000000001/parity.mp4",
        s3_video_content_type: "video/mp4", s3_video_size: 2048, s3_video_duration_seconds: 120,
        s3_video_uploaded_by: admin, s3_video_uploaded_at: Time.current
      )
      lesson.objective_alignments.create!(learning_objective: objective, content_block: exercise, position: 0)
      ExerciseCheckPolicy.create_version!(content_block: exercise, required_checks: [ "rspec" ], created_by: admin)

      cohort = Cohort.create!(name: "CSG Cohort 1", curriculum: curriculum, start_date: Date.current - 2, status: :active)
      Cohort.create!(name: "CSG Cohort 2", curriculum: curriculum, start_date: Date.current - 1, status: :active)
      cohort.cohort_instructor_assignments.create!(user: teacher, can_edit_lessons: true, edit_granted_by: admin, edit_granted_at: Time.current)
      enrollment = cohort.enrollments.create!(user: student, status: :active)
      enrollment.mark_joined!
      enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)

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
        [ :post, "/api/v1/lessons/#{lesson.id}/move", admin, { module_id: mod.id, release_day: 0, position: 0, dry_run: true, base_updated_at: lesson.updated_at.iso8601(6) }, :ok ]
      ]

      with_stubbed_s3 do
        baseline = legacy_responses(requests)
        # Student lesson omits solution; admin lesson (including flag-off ?view=student) keeps exact base payload.
        refute_includes baseline[10][1], "Parity secret solution"
        assert_includes baseline[8][1], "Parity secret solution"
        assert_equal baseline[8], baseline[9], "flag-off ?view=student must match base status, body, and headers"

        # Flag-off headers must match Rails base defaults and never inject Cache-Control: no-store
        baseline.each_with_index do |(status, _body, headers), idx|
          method, path = requests[idx]
          refute_includes headers["cache-control"].to_s, "no-store",
            "flag-off #{method} #{path} (#{status}) must not inject Cache-Control: no-store"
          if status == 200
            assert_equal "max-age=0, private, must-revalidate", headers["cache-control"],
              "flag-off #{method} #{path} changed Cache-Control header"
          elsif status == 403
            assert_equal "no-cache", headers["cache-control"],
              "flag-off denied #{method} #{path} changed Cache-Control header"
          end
        end

        other = School.create!(name: "Other school", slug: "other", time_zone: "UTC")
        [ admin, teacher, student ].each do |user|
          school.school_memberships.create!(user: user, role: user.role, state: :active)
        end
        other.school_memberships.create!(user: admin, role: :student, state: :revoked)
        other.school_memberships.create!(user: student, role: :admin, state: :active)

        assert_equal baseline, legacy_responses(requests, selector: "stale-school")
      end
    end
  end

  private

  VOLATILE_HEADERS = %w[x-request-id x-runtime date].freeze

  def legacy_responses(requests, selector: nil)
    captured = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      captured = requests.map do |method, path, user, params, expected_status|
        headers = { "Authorization" => "Bearer #{user.clerk_id}" }
        headers["X-School-Slug"] = selector if selector
        public_send(method, path, headers: headers, params: params, as: :json)
        assert_response expected_status, "#{method} #{path}"
        [ response.status, response.body.dup, normalized_headers(response) ]
      end
      raise ActiveRecord::Rollback
    end
    captured
  end

  def normalized_headers(resp)
    resp.headers.to_h
      .transform_keys(&:downcase)
      .reject { |key, _| VOLATILE_HEADERS.include?(key) }
      .sort.to_h
  end

  def with_stubbed_s3
    configured = S3Service.method(:configured?)
    url_method = S3Service.method(:generate_presigned_url)
    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:generate_presigned_url) { |key, **| "https://s3.example.test/#{key}" }
    yield
  ensure
    S3Service.define_singleton_method(:configured?, configured)
    S3Service.define_singleton_method(:generate_presigned_url, url_method)
  end
end
