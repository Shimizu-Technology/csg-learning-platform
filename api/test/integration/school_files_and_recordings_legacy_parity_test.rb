require "test_helper"

class SchoolFilesAndRecordingsLegacyParityTest < ActionDispatch::IntegrationTest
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

  test "flag-off CSG bytes, signed-URL shape, and TTL survive equivalent memberships, other-school roles, and stale selectors" do
    travel_to Time.utc(2026, 11, 29, 10) do
      school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
      admin = User.create!(email: "p5-admin@example.test", clerk_id: "p5-admin", first_name: "Admin", last_name: "User", role: :admin)
      student = User.create!(email: "p5-student@example.test", clerk_id: "p5-student", first_name: "Student", last_name: "User", role: :student)
      teacher = User.create!(email: "p5-teacher@example.test", clerk_id: "p5-teacher", first_name: "Teacher", last_name: "User", role: :instructor)

      curriculum = Curriculum.create!(name: "CSG Curriculum", status: :draft)
      mod = curriculum.modules.create!(name: "Week 1", position: 0)
      lesson = mod.lessons.create!(title: "Lesson 1", release_day: 1, position: 0)
      block = lesson.content_blocks.create!(block_type: :video, title: "Lesson Video", position: 0,
        s3_video_key: "content_videos/block_1/20261129100000_demo.mp4", s3_video_duration_seconds: 120)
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
        [ :post, "/api/v1/uploads/multipart/part_url", teacher, { s3_key: rec_s3_key, upload_id: "mp-legacy", part_number: 1 } ],
        [ :patch, "/api/v1/watch_progress", student, { recording_id: recording.id, last_position_seconds: 120, total_watched_seconds: 120, duration_seconds: 600 } ],
        [ :get, "/api/v1/watch_progress/student/#{student.id}", admin ],
        [ :get, "/api/v1/watch_progress/student/#{student.id}/lesson_videos", admin ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/watch_progress", teacher ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/lesson_video_progress", teacher ]
      ]

      with_deterministic_s3(file_s3_key => PDF_BYTES, tpl_s3_key => MD_BYTES, res_s3_key => ZIP_BYTES, rec_s3_key => "mp4") do
        baseline = legacy_responses(requests)
        # Verify signed URL shape and exact CSG TTLs.
        cohort_dl = JSON.parse(baseline[2][1])
        assert_equal CohortFile::DOWNLOAD_EXPIRY, cohort_dl["expires_in"]
        assert_equal "https://s3.csg.test/#{file_s3_key}?expires_in=#{CohortFile::DOWNLOAD_EXPIRY}&disposition=attachment%3B+filename%3D%22syllabus.pdf%22", cohort_dl["url"]
        rec_stream = JSON.parse(baseline[17][1])
        assert_equal "https://s3.csg.test/#{rec_s3_key}?expires_in=#{S3Service::VIDEO_STREAM_EXPIRY}", rec_stream["stream_url"]
        assert_equal 0, S3ObjectGrant.count

        other = School.create!(name: "Other school", slug: "other", time_zone: "UTC")
        [ admin, student, teacher ].each do |user|
          school.school_memberships.create!(user: user, role: user.role, state: :active)
        end
        other.school_memberships.create!(user: admin, role: :student, state: :revoked)
        other.school_memberships.create!(user: student, role: :admin, state: :active)

        assert_equal baseline, legacy_responses(requests, selector: "stale-school")
        assert_equal 0, S3ObjectGrant.count
      end
    end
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

  def legacy_responses(requests, selector: nil)
    requests.map do |method, path, user, params|
      headers = { "Authorization" => "Bearer #{user.clerk_id}" }
      headers["X-School-Slug"] = selector if selector
      public_send(method, path, headers: headers, params: params, as: :json)
      assert_response :ok, "#{method} #{path}"
      [ response.status, response.body.dup ]
    end
  end

  def with_deterministic_s3(objects)
    originals = %i[configured? generate_presigned_url generate_presigned_upload_part_url read_prefix object_exists?].index_with { |m| S3Service.method(m) }
    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:object_exists?) { |key| objects.key?(key) }
    S3Service.define_singleton_method(:read_prefix) { |key, bytes: 512, **_opts| objects[key]&.byteslice(0, bytes) }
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
  end
end
