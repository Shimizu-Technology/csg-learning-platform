require "test_helper"

class SchoolFilesAndRecordingsLegacyParityTest < ActionDispatch::IntegrationTest
  GOLDENS = Rails.root.join("test/fixtures/school_files_and_recordings_legacy.json")
  # x-maintenance-mode reports the platform maintenance switch on every response; maintenance_mode_test covers it.
  VOLATILE_HEADERS = %w[date x-request-id x-runtime x-maintenance-mode].freeze
  PDF_BYTES = "%PDF-1.4\n1 0 obj\n<<>>\nendobj\n".b
  MD_BYTES = "# Notes\n\nLegacy CSG bytes.\n".b
  ZIP_BYTES = "PK\x03\x04\x14\x00\x00\x00\x08\x00zip".b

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

  %w[no_memberships csg_memberships].each do |scenario|
    test "flag off matches main with #{scenario}" do
      check_golden_scenario(scenario)
      assert_equal 0, S3ObjectGrant.count unless ENV["CAPTURE_FILE_RECORDING_GOLDENS"]
    end
  end

  private def check_golden_scenario(scenario)
    restart_fixture_sequences
    travel_to Time.utc(2026, 11, 29, 10) do
      school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
      admin = User.create!(email: "p5-admin@example.test", clerk_id: "p5-admin", first_name: "Admin", last_name: "User", role: :admin)
      student = User.create!(email: "p5-student@example.test", clerk_id: "p5-student", first_name: "Student", last_name: "User", role: :student)
      teacher = User.create!(email: "p5-teacher@example.test", clerk_id: "p5-teacher", first_name: "Teacher", last_name: "User", role: :instructor)

      curriculum = Curriculum.create!(name: "CSG Curriculum", status: :draft)
      mod = curriculum.modules.create!(name: "Week 1", position: 0)
      lesson = mod.lessons.create!(title: "Lesson 1", release_day: 1, position: 0)
      block = lesson.content_blocks.create!(block_type: :video, title: "Lesson Video", position: 0,
        s3_video_key: "content_videos/block_900001/20261129100000_demo.mp4", s3_video_duration_seconds: 120)
      cohort = Cohort.create!(name: "CSG Cohort", curriculum: curriculum, start_date: Date.current - 7,
        settings: { "class_resources" => [ { "title" => "Slides", "url" => "https://example.com/slides" } ] })
      cohort.cohort_instructor_assignments.create!(user: teacher, can_edit_lessons: true, edit_granted_by: admin, edit_granted_at: Time.current)
      enrollment = cohort.enrollments.create!(user: student)
      enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)

      file_s3_key = "cohort_files/cohort_#{cohort.id}/shared/00000000-0000-0000-0000-000000000001/syllabus.pdf"
      cohort_file = cohort.cohort_files.create!(
        uploaded_by: admin, kind: "file", title: "Syllabus", filename: "syllabus.pdf", content_type: "application/pdf",
        file_size: PDF_BYTES.bytesize, s3_key: file_s3_key,
        upload_key: "cohort_file_uploads/cohort_#{cohort.id}/00000000-0000-0000-0000-000000000001/syllabus.pdf",
        upload_expires_at: 1.hour.from_now, ready: true
      )
      doc_file = cohort.cohort_files.create!(
        student: student, uploaded_by: student, kind: "doc", title: "My Doc", doc_content: "# Hello",
        doc_updated_at: Time.current, doc_updated_by: student, ready: true
      )
      doc_file.comments.create!(user: student, body: "First comment")

      tpl_s3_key = "curriculum_files/curriculum_#{curriculum.id}/00000000-0000-0000-0000-000000000002/notes.md"
      tpl_file = curriculum.curriculum_files.create!(
        uploaded_by: admin, kind: "file", title: "Notes", filename: "notes.md", content_type: "text/markdown",
        file_size: MD_BYTES.bytesize, s3_key: tpl_s3_key,
        upload_key: "curriculum_file_uploads/curriculum_#{curriculum.id}/00000000-0000-0000-0000-000000000002/notes.md",
        upload_expires_at: 1.hour.from_now, ready: true
      )
      res_s3_key = "course_resources/curriculum_#{curriculum.id}/00000000-0000-0000-0000-000000000003/pack.zip"
      resource = curriculum.curriculum_resources.create!(
        title: "Starter Pack", filename: "pack.zip", file_size: ZIP_BYTES.bytesize, s3_key: res_s3_key,
        upload_key: "course_resource_uploads/curriculum_#{curriculum.id}/00000000-0000-0000-0000-000000000003/pack.zip",
        upload_expires_at: 1.hour.from_now, ready: true
      )
      rec_s3_key = "recordings/cohort_#{cohort.id}/20261129100000_abcd1234_day1.mp4"
      recording = cohort.recordings.create!(
        uploaded_by: admin, title: "Day 1", source_kind: "uploaded", s3_key: rec_s3_key,
        content_type: "video/mp4", file_size: 2048, duration_seconds: 600, status: :published
      )
      recording.lesson_recordings.create!(lesson: lesson, position: 0)
      WatchProgress.create!(user: student, recording: recording, duration_seconds: 600, last_position_seconds: 120, total_watched_seconds: 120, last_watched_at: Time.current)
      Progress.create!(user: student, enrollment: enrollment, content_block: block, video_last_position: 60, video_total_watched: 60, video_duration: 120, status: :in_progress)

      if scenario == "csg_memberships"
        [ admin, student, teacher ].each do |user|
          school.school_memberships.create!(user: user, role: user.role, state: :active)
        end
        other = School.create!(name: "Other school", slug: "other", time_zone: "UTC")
        other.school_memberships.create!(user: admin, role: :student, state: :revoked)
        other.school_memberships.create!(user: student, role: :admin, state: :active)
      end

      orphan_key = "recordings/cohort_#{cohort.id}/20261129100000_abcd5678_abandoned.mp4"
      requests = [
        [ :get, "/api/v1/cohorts/#{cohort.id}/files", admin ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/files", student ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/files/#{cohort_file.id}/download", student ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/files/#{cohort_file.id}/preview", student ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/files/#{cohort_file.id}/versions", student ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/files/#{doc_file.id}/doc", student ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/files/#{doc_file.id}/revisions", student ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/files/#{doc_file.id}/comments", student ],
        [ :get, "/api/v1/curricula/#{curriculum.id}/files", teacher ],
        [ :get, "/api/v1/curricula/#{curriculum.id}/files/#{tpl_file.id}/download", teacher ],
        [ :get, "/api/v1/curricula/#{curriculum.id}/files/#{tpl_file.id}/preview", teacher ],
        [ :get, "/api/v1/curricula/#{curriculum.id}/resources", student ],
        [ :post, "/api/v1/curricula/#{curriculum.id}/resources/#{resource.id}/download", student ],
        [ :get, "/api/v1/resources?include_course_files=true", student ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/recordings", student ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/recordings/lesson_options", teacher ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/recordings/#{recording.id}", student ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/recordings/#{recording.id}/stream_url", student ],
        [ :get, "/api/v1/recordings", student ],
        [ :post, "/api/v1/uploads/multipart/initiate", teacher, { cohort_id: cohort.id, filename: "day2.mp4", content_type: "video/mp4", file_size: 2048 } ],
        [ :post, "/api/v1/uploads/multipart/initiate", teacher, { content_block_id: block.id, filename: "block.mp4", content_type: "video/mp4", file_size: 2048 } ],
        [ :post, "/api/v1/uploads/multipart/initiate", teacher, { lesson_id: 999_999_999, filename: "stale_lesson.mp4", content_type: "video/mp4", file_size: 2048 } ],
        [ :post, "/api/v1/uploads/multipart/part_url", teacher, { s3_key: rec_s3_key, upload_id: "mp-legacy", part_number: 1 } ],
        [ :patch, "/api/v1/watch_progress", student, { recording_id: recording.id, last_position_seconds: 120, total_watched_seconds: 120, duration_seconds: 600 } ],
        [ :get, "/api/v1/watch_progress/student/#{student.id}", admin ],
        [ :get, "/api/v1/watch_progress/student/#{student.id}/lesson_videos", admin ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/watch_progress", teacher ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/lesson_video_progress", teacher ],
        [ :post, "/api/v1/uploads/multipart/complete", teacher, { s3_key: orphan_key, upload_id: "mp-legacy", parts: [ { part_number: 1, etag: "part-etag" } ] }, :no_content ],
        [ :delete, "/api/v1/uploads/multipart/abort", teacher, { s3_key: orphan_key, upload_id: "mp-legacy" }, :no_content ],
        [ :delete, "/api/v1/uploads/abandon", teacher, { s3_key: orphan_key }, :no_content ]
      ]

      with_deterministic_s3(file_s3_key => PDF_BYTES, tpl_s3_key => MD_BYTES, res_s3_key => ZIP_BYTES, rec_s3_key => "mp4") do
        actual = legacy_responses(requests)
        if (capture_dir = ENV["CAPTURE_FILE_RECORDING_GOLDENS"])
          File.write(File.join(capture_dir, "#{scenario}.json"), JSON.pretty_generate(actual) + "\n")
        else
          expected = JSON.parse(GOLDENS.read).fetch(scenario)
          assert_equal expected.size, actual.size
          requests.zip(expected, actual).each do |request, golden, observed|
            assert_equal golden, observed, "#{scenario} #{request[0]} #{request[1]} #{request[3]}"
          end
        end
      end
    end
  end

  test "flag-off writes on school-owned fixtures leave ownership columns null so non-member global admins and students still succeed" do
    school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    # Global admin and student have NO SchoolMembership rows (e.g. after a flag-off rollback).
    global_admin = User.create!(email: "p5-nomem-admin@example.test", clerk_id: "p5-nomem-admin", first_name: "Global", last_name: "Admin", role: :admin)
    global_student = User.create!(email: "p5-nomem-student@example.test", clerk_id: "p5-nomem-student", first_name: "Global", last_name: "Student", role: :student)
    member_owner = User.create!(email: "p5-member-owner@example.test", clerk_id: "p5-member-owner", first_name: "Member", last_name: "Owner", role: :admin)
    member_student = User.create!(email: "p5-member-student@example.test", clerk_id: "p5-member-student", first_name: "Member", last_name: "Student", role: :student)
    school.school_memberships.create!(user: member_owner, role: :admin, state: :active)
    school.school_memberships.create!(user: member_student, role: :student, state: :active)

    curriculum = Curriculum.create!(name: "Owned Curriculum", school_id: school.id, status: :draft)
    mod = curriculum.modules.create!(name: "Week 1", school_id: school.id, position: 0)
    lesson = mod.lessons.create!(title: "Lesson 1", school_id: school.id, curriculum_id: curriculum.id, release_day: 1, position: 0)
    cohort = Cohort.create!(name: "Owned Cohort", curriculum: curriculum, school_id: school.id, start_date: Date.current - 1)
    cohort.enrollments.create!(user: global_student)
    cohort.enrollments.create!(user: member_student, school_id: school.id, curriculum_id: curriculum.id)

    # 1. Global admin without membership creates a recording linked to a lesson on a school-owned cohort.
    post "/api/v1/cohorts/#{cohort.id}/recordings",
      params: { title: "Flag-Off Rec", source_url: "https://youtube.com/watch?v=flagoff", lesson_ids: [ lesson.id ], publish_immediately: true },
      headers: { "Authorization" => "Bearer #{global_admin.clerk_id}" }, as: :json
    assert_response :created
    rec = Recording.find(response.parsed_body.dig("recording", "id"))
    assert_nil rec.school_id
    link = rec.lesson_recordings.first
    assert_nil link.school_id
    assert_nil link.cohort_id
    assert_nil link.curriculum_id

    # 2. Global student without membership records watch progress on a school-owned recording.
    owned_rec = cohort.recordings.create!(school_id: school.id, uploaded_by: member_owner, title: "Owned Rec",
      source_kind: "youtube", source_url: "https://youtube.com/watch?v=owned", duration_seconds: 120, status: :published)
    patch "/api/v1/watch_progress",
      params: { recording_id: owned_rec.id, last_position_seconds: 40, total_watched_seconds: 40, duration_seconds: 120 },
      headers: { "Authorization" => "Bearer #{global_student.clerk_id}" }, as: :json
    assert_response :ok
    wp = WatchProgress.find_by!(user: global_student, recording: owned_rec)
    assert_nil wp.school_id

    # 3. Global admin without membership imports templates, comments on, and edits a school-owned student doc.
    owned_tpl = curriculum.curriculum_files.create!(school_id: school.id, uploaded_by: member_owner, kind: "link",
      title: "Owned Template", external_url: "https://example.com/tpl", ready: true)
    post "/api/v1/cohorts/#{cohort.id}/files/import_curriculum",
      headers: { "Authorization" => "Bearer #{global_admin.clerk_id}" }, as: :json
    assert_response :ok
    imported = cohort.cohort_files.find_by!(source_curriculum_file_id: owned_tpl.id)
    assert_nil imported.school_id
    assert_nil imported.curriculum_id

    owned_student_doc = cohort.cohort_files.create!(school_id: school.id, student: member_student, uploaded_by: member_owner,
      kind: "doc", title: "Owned Doc", doc_content: "# V1", doc_updated_at: Time.current, doc_updated_by: member_owner, ready: true)
    post "/api/v1/cohorts/#{cohort.id}/files/#{owned_student_doc.id}/comments",
      params: { body: "Flag-off comment" },
      headers: { "Authorization" => "Bearer #{global_admin.clerk_id}" }, as: :json
    assert_response :created
    assert_nil owned_student_doc.comments.last.school_id

    headers = { "Authorization" => "Bearer #{global_admin.clerk_id}" }
    file_path = "/api/v1/cohorts/#{cohort.id}/files/#{owned_student_doc.id}"
    patch "#{file_path}/doc",
      params: { doc_content: "# V2", base_doc_version: owned_student_doc.doc_version, save_revision: true },
      headers: headers, as: :json
    assert_response :ok
    assert_equal global_admin.id, owned_student_doc.reload.doc_updated_by_id
    assert_equal "# V2", owned_student_doc.doc_content
    assert_nil owned_student_doc.doc_revisions.last.school_id
    assert_equal global_admin.id, owned_student_doc.doc_revisions.last.edited_by_id

    revision = owned_student_doc.doc_revisions.find_by!(content: "# V1")
    post "#{file_path}/revisions/#{revision.id}/restore",
      params: { base_doc_version: owned_student_doc.doc_version }, headers: headers, as: :json
    assert_response :ok
    assert_equal "# V1", owned_student_doc.reload.doc_content
    assert_equal global_admin.id, owned_student_doc.doc_revisions.last.edited_by_id

    patch "#{file_path}/review", params: { review_status: "reviewed" }, headers: headers, as: :json
    assert_response :ok
    assert_equal "reviewed", owned_student_doc.reload.review_status
    assert_equal global_admin.id, owned_student_doc.reviewed_by_id
    assert_equal school.id, owned_student_doc.school_id

    template_doc = curriculum.curriculum_files.create!(school_id: school.id, uploaded_by: member_owner,
      kind: "doc", title: "Owned template doc", doc_content: "# V1", doc_updated_by: member_owner, ready: true)
    patch "/api/v1/curricula/#{curriculum.id}/files/#{template_doc.id}",
      params: { doc_content: "# V2", base_doc_version: template_doc.doc_version }, headers: headers, as: :json
    assert_response :ok
    assert_equal global_admin.id, template_doc.reload.doc_updated_by_id
    assert_equal "# V2", template_doc.doc_content

    post "/api/v1/cohorts/#{cohort.id}/files",
      params: { kind: "doc", title: "Flag-off Admin Doc", doc_content: "# Draft" },
      headers: { "Authorization" => "Bearer #{global_admin.clerk_id}" }, as: :json
    assert_response :created
    new_doc = CohortFile.find(response.parsed_body.dig("file", "id"))
    assert_nil new_doc.school_id
    patch "/api/v1/cohorts/#{cohort.id}/files/#{new_doc.id}/doc",
      params: { doc_content: "# Edited", base_doc_version: new_doc.doc_version, save_revision: true },
      headers: { "Authorization" => "Bearer #{global_admin.clerk_id}" }, as: :json
    assert_response :ok
    assert_nil new_doc.doc_revisions.last.school_id
  end

  test "flag-off CurriculumCopyForCohort succeeds on school-owned fixtures and remaps recording links and imported templates" do
    school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    admin = User.create!(email: "p5-copy-admin@example.test", clerk_id: "p5-copy-admin", first_name: "Copy", last_name: "Admin", role: :admin)
    school.school_memberships.create!(user: admin, role: :admin, state: :active)

    curriculum = Curriculum.create!(name: "Shared Owned Curriculum", school_id: school.id, status: :active)
    mod = curriculum.modules.create!(name: "Week 1", school_id: school.id, position: 0)
    lesson = mod.lessons.create!(title: "Lesson 1", school_id: school.id, curriculum_id: curriculum.id, release_day: 1, position: 0)
    cohort = Cohort.create!(name: "Cohort A", curriculum: curriculum, school_id: school.id, start_date: Date.current - 7)
    Cohort.create!(name: "Cohort B", curriculum: curriculum, school_id: school.id, start_date: Date.current - 7)

    recording = cohort.recordings.create!(school_id: school.id, uploaded_by: admin, title: "Day 1",
      source_kind: "youtube", source_url: "https://youtube.com/watch?v=copy1", status: :published)
    link = recording.lesson_recordings.create!(school_id: school.id, cohort_id: cohort.id, curriculum_id: curriculum.id, lesson: lesson, position: 0)

    template = curriculum.curriculum_files.create!(school_id: school.id, uploaded_by: admin, kind: "link",
      title: "Shared Template", external_url: "https://example.com/shared", ready: true)
    imported = cohort.cohort_files.create!(school_id: school.id, curriculum_id: curriculum.id, source_curriculum_file: template,
      uploaded_by: admin, kind: "link", title: "Shared Template", external_url: "https://example.com/shared", ready: true)

    result = CurriculumCopyForCohort.new(cohort: cohort, user: admin, source_curriculum_id: curriculum.id).copy!
    copy_curriculum = result.copy.copy_curriculum
    assert_equal copy_curriculum.id, cohort.reload.curriculum_id

    link.reload
    assert_equal copy_curriculum.id, link.curriculum_id
    assert_equal result.lesson_ids.fetch(lesson.id.to_s), link.lesson_id

    imported.reload
    assert_equal copy_curriculum.id, imported.curriculum_id
    copied_template = copy_curriculum.curriculum_files.find(imported.source_curriculum_file_id)
    assert_equal copy_curriculum.id, copied_template.curriculum_id
  end

  test "flag-off rollback abandons and deletes an orphaned object even when an unexpired grant row survives" do
    school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    admin = User.create!(email: "p5-rb-admin@example.test", clerk_id: "p5-rb-admin", first_name: "Admin", last_name: "User", role: :admin)
    school.school_memberships.create!(user: admin, role: :admin, state: :active)
    curriculum = Curriculum.create!(name: "Rollback Curriculum", status: :draft)
    cohort = Cohort.create!(name: "Rollback Cohort", curriculum: curriculum, start_date: Date.current)

    orphan_key = "recordings/cohort_#{cohort.id}/20261129100000_abcd1234_rollback.mp4"
    S3ObjectGrant.create!(
      school: school, actor: admin, s3_key: orphan_key,
      purpose: "recording_upload", parent_type: "Cohort", parent_id: cohort.id,
      state: "issued", expires_at: 2.hours.from_now
    )

    deleted = []
    originals = %i[configured? delete_object].index_with { |m| S3Service.method(m) }
    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:delete_object) { |key| deleted << key; true }
    begin
      delete "/api/v1/uploads/abandon",
        params: { s3_key: orphan_key },
        headers: { "Authorization" => "Bearer #{admin.clerk_id}" },
        as: :json
      assert_response :no_content
      assert_equal [ orphan_key ], deleted
    ensure
      originals.each { |name, method| S3Service.define_singleton_method(name, method) }
    end
  end

  private

  def restart_fixture_sequences
    # Transactional sequence resets keep IDs, response bytes and ETags stable
    # regardless of the order of the other tests.
    connection = ApplicationRecord.connection
    %w[users curricula modules lessons content_blocks cohorts enrollments
       cohort_instructor_assignments module_assignments cohort_files cohort_file_comments
       curriculum_files curriculum_resources recordings lesson_recordings watch_progresses progresses
       schools school_memberships].each do |table|
      connection.execute("ALTER SEQUENCE #{connection.quote_table_name("#{table}_id_seq")} RESTART WITH 900001")
    end
  end

  def legacy_responses(requests)
    requests.map do |method, path, user, params, expected_status|
      headers = { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => "stale-school" }
      public_send(method, path, headers: headers, params: params, as: :json)
      assert_response(expected_status || :ok, "#{method} #{path}")
      {
        "status" => response.status,
        "headers" => response.headers.to_h.transform_keys(&:downcase).except(*VOLATILE_HEADERS).sort.to_h,
        "body" => response.body.dup
      }.as_json
    end
  end

  def with_deterministic_s3(objects)
    originals = %i[configured? generate_presigned_url create_multipart_upload generate_presigned_upload_part_url complete_multipart_upload abort_multipart_upload delete_object read_prefix object_exists?].index_with { |m| S3Service.method(m) }
    orig_uuid = SecureRandom.method(:uuid)
    orig_hex = SecureRandom.method(:hex)
    SecureRandom.define_singleton_method(:uuid) { "00000000-0000-0000-0000-000000000099" }
    SecureRandom.define_singleton_method(:hex) { |n = 16| "a" * (n * 2) }
    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:complete_multipart_upload) { |_key, _upload_id, _parts| true }
    S3Service.define_singleton_method(:abort_multipart_upload) { |_key, _upload_id| true }
    S3Service.define_singleton_method(:delete_object) { |_key| true }
    S3Service.define_singleton_method(:object_exists?) { |key| objects.key?(key) }
    S3Service.define_singleton_method(:read_prefix) { |key, bytes: 512, **_opts| objects[key]&.byteslice(0, bytes) }
    S3Service.define_singleton_method(:create_multipart_upload) { |key, content_type| "mp-#{key}-#{content_type}" }
    S3Service.define_singleton_method(:generate_presigned_url) do |key, expires_in: S3Service::PRESIGN_EXPIRY, response_content_disposition: nil, response_content_type: nil|
      query = [ "expires_in=#{expires_in}" ]
      query << "disposition=#{CGI.escape(response_content_disposition)}" if response_content_disposition
      query << "type=#{CGI.escape(response_content_type)}" if response_content_type
      "https://s3.csg.test/#{key}?#{query.join('&')}"
    end
    S3Service.define_singleton_method(:generate_presigned_upload_part_url) do |key, upload_id, part_number, expires_in: S3Service::MULTIPART_PRESIGN_EXPIRY|
      "https://s3.csg.test/part/#{key}?upload_id=#{upload_id}&part=#{part_number}&expires_in=#{expires_in}"
    end
    yield
  ensure
    originals.each { |name, method| S3Service.define_singleton_method(name, method) }
    SecureRandom.define_singleton_method(:uuid, orig_uuid)
    SecureRandom.define_singleton_method(:hex, orig_hex)
  end
end
