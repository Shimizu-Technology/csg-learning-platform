require "test_helper"
require "zip"

class SchoolFilesAndRecordingsTest < ActionDispatch::IntegrationTest
  PDF_BYTES = "%PDF-1.4\n1 0 obj\n<<>>\nendobj\n".b
  ZIP_BYTES = "PK\x03\x04\x14\x00\x00\x00\x08\x00demo".b
  MD_BYTES = "# Course Notes\n\nWelcome!\n".b
  MP4_BYTES = "\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42".b

  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @hafa = School.create!(slug: "hafa", name: "Hafa Academy", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,hafa"

    @csg_admin = User.create!(email: "s5-csg-admin@example.test", clerk_id: "s5-csg-admin", first_name: "CSG", last_name: "Admin", role: :admin)
    @csg_admin_2 = User.create!(email: "s5-csg-admin2@example.test", clerk_id: "s5-csg-admin2", first_name: "CSG", last_name: "Peer", role: :admin)
    @csg_instructor = User.create!(email: "s5-csg-inst@example.test", clerk_id: "s5-csg-inst", first_name: "CSG", last_name: "Inst", role: :instructor)
    @dual_learner = User.create!(email: "s5-dual@example.test", clerk_id: "s5-dual", first_name: "Dual", last_name: "Learner", role: :student)
    @hafa_admin = User.create!(email: "s5-hafa-admin@example.test", clerk_id: "s5-hafa-admin", first_name: "Hafa", last_name: "Admin", role: :student)
    @hafa_only_student = User.create!(email: "s5-hafa-only@example.test", clerk_id: "s5-hafa-only", first_name: "Hafa", last_name: "Only", role: :student)

    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_admin_2, role: :admin, state: :active)
    @csg_inst_membership = @csg.school_memberships.create!(user: @csg_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @dual_learner, role: :student, state: :active)
    # Dual learner is also enrolled in Hafa; Hafa admin is global student role to prove local school role wins.
    @hafa.school_memberships.create!(user: @dual_learner, role: :student, state: :active)
    @hafa.school_memberships.create!(user: @hafa_admin, role: :admin, state: :active)
    @hafa.school_memberships.create!(user: @hafa_only_student, role: :student, state: :active)

    @csg_curriculum = Curriculum.create!(name: "CSG Course", school_id: @csg.id, status: :draft)
    @csg_mod = @csg_curriculum.modules.create!(name: "Week 1", school_id: @csg.id, position: 0)
    @csg_lesson = @csg_mod.lessons.create!(title: "Intro", school_id: @csg.id, curriculum_id: @csg_curriculum.id, release_day: 1, position: 0)
    @csg_block = @csg_lesson.content_blocks.create!(school_id: @csg.id, curriculum_id: @csg_curriculum.id, block_type: :video, title: "CSG Video",
      position: 0, s3_video_duration_seconds: 120)
    @csg_block.update!(s3_video_key: "content_videos/block_#{@csg_block.id}/20261129100000_csg.mp4")
    @csg_cohort = Cohort.create!(name: "CSG Cohort", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current - 7,
      settings: { "class_resources" => [ { "title" => "CSG Guide", "url" => "https://example.com/csg" } ] })
    @csg_cohort_2 = Cohort.create!(name: "CSG Cohort 2", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current - 3)
    @csg_cohort.cohort_instructor_assignments.create!(user: @csg_instructor, can_edit_lessons: true, edit_granted_by: @csg_admin, edit_granted_at: Time.current)
    @csg_enrollment = @csg_cohort.enrollments.create!(user: @dual_learner)
    @csg_enrollment.module_assignments.create!(curriculum_module: @csg_mod, unlocked: true)

    @hafa_curriculum = Curriculum.create!(name: "Hafa Course", school_id: @hafa.id, status: :draft)
    @hafa_mod = @hafa_curriculum.modules.create!(name: "Hafa Week 1", school_id: @hafa.id, position: 0)
    @hafa_lesson = @hafa_mod.lessons.create!(title: "Hafa Intro", school_id: @hafa.id, curriculum_id: @hafa_curriculum.id, release_day: 1, position: 0)
    @hafa_block = @hafa_lesson.content_blocks.create!(school_id: @hafa.id, curriculum_id: @hafa_curriculum.id, block_type: :video, title: "Hafa Video",
      position: 0, s3_video_duration_seconds: 180)
    @hafa_block.update!(s3_video_key: "content_videos/block_#{@hafa_block.id}/20261129100000_hafa.mp4")
    @hafa_cohort = Cohort.create!(name: "Hafa Cohort", curriculum: @hafa_curriculum, school_id: @hafa.id, start_date: Date.current - 7,
      settings: { "class_resources" => [ { "title" => "Hafa Secret", "url" => "https://example.com/hafa" } ] })
    @hafa_enrollment = @hafa_cohort.enrollments.create!(user: @dual_learner)
    @hafa_enrollment.module_assignments.create!(curriculum_module: @hafa_mod, unlocked: true)
    @hafa_cohort.enrollments.create!(user: @hafa_only_student)
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "a new school cohort gets only its curriculum's ready templates with school ownership" do
    doc = @hafa_curriculum.curriculum_files.create!(kind: "doc", title: "Starter guide", doc_content: "# Welcome", ready: true)
    link = @hafa_curriculum.curriculum_files.create!(kind: "link", title: "Starter links", external_url: "https://example.test/start", ready: true)
    token = SecureRandom.uuid
    upload = @hafa_curriculum.curriculum_files.create!(kind: "file", title: "Starter handout",
      filename: "handout.pdf", content_type: "application/pdf", file_size: PDF_BYTES.bytesize,
      s3_key: "curriculum_files/curriculum_#{@hafa_curriculum.id}/#{token}/handout.pdf",
      upload_key: "curriculum_file_uploads/curriculum_#{@hafa_curriculum.id}/#{token}/handout.pdf",
      upload_expires_at: 1.hour.from_now, ready: true)
    @hafa_curriculum.curriculum_files.create!(kind: "doc", title: "Draft guide", doc_content: "# Draft", ready: false)
    @csg_curriculum.curriculum_files.create!(kind: "doc", title: "Other school guide", doc_content: "# Other school", ready: true)

    with_fake_storage do |store|
      store.put(upload.s3_key, PDF_BYTES, "application/pdf")
      post "/api/v1/cohorts",
        params: { name: "New Hafa cohort", curriculum_id: @hafa_curriculum.id, start_date: Date.current },
        headers: headers_for(@hafa_admin, "hafa"), as: :json
      assert_response :created

      cohort = Cohort.find(response.parsed_body.dig("cohort", "id"))
      assert_equal @hafa.id, cohort.workspace.school_id
      files = cohort.cohort_files.class_files.index_by(&:source_curriculum_file_id)
      assert_equal [ doc.id, link.id, upload.id ].sort, files.keys.sort
      files.each_value do |file|
        assert file.ready?
        assert_equal [ @hafa.id, @hafa_curriculum.id ], file.values_at(:school_id, :curriculum_id)
      end
      assert_equal doc.doc_content, files.fetch(doc.id).doc_content
      assert_equal link.external_url, files.fetch(link.id).external_url
      copy = files.fetch(upload.id)
      assert_match %r{\Acohort_files/cohort_#{cohort.id}/shared/}, copy.s3_key
      assert_equal PDF_BYTES, store.objects.fetch(copy.s3_key).fetch(:bytes)
    end
  end

  test "cohort files full lifecycle: grant, complete, retry, wrong recipient, stale grant, versions, docs, reviews, comments, copy, import, export, and foreign denials" do
    with_fake_storage do |store|
      # 1. Create + grant + complete + idempotent retry + wrong recipient + download + preview
      post "/api/v1/cohorts/#{@csg_cohort.id}/files",
        params: { kind: "file", filename: "syllabus.pdf", content_type: "application/pdf", file_size: PDF_BYTES.bytesize, title: "Syllabus" },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :created
      file_id = response.parsed_body.dig("file", "id")
      file = CohortFile.find(file_id)
      assert_equal @csg.id, file.school_id
      grant = S3ObjectGrant.find_by!(s3_key: file.upload_key)
      assert_equal @csg.id, grant.school_id
      assert_equal @csg_admin.id, grant.actor_id
      assert_equal "cohort_file_upload", grant.purpose

      store.put(file.upload_key, PDF_BYTES, "application/pdf")

      # Wrong recipient (peer admin in same school) cannot complete someone else's upload grant.
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/complete", headers: headers_for(@csg_admin_2, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_wrong_actor", response.parsed_body["code"]

      # Foreign school gets 404 on cohort.
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/complete", headers: headers_for(@hafa_admin, "hafa"), as: :json
      assert_response :not_found

      # Original actor completes, then retries idempotently.
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/complete", headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      assert grant.reload.completed?
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/complete", headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok

      # Download & preview work in same school and fail 404 in foreign school.
      get "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/download", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      assert_includes response.parsed_body["url"], file.s3_key
      get "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/preview", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      assert_equal "pdf", response.parsed_body["preview_mode"]
      get "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/download", headers: headers_for(@hafa_admin, "hafa")
      assert_response :not_found

      # 2. Versions: create_version + wrong actor + complete_version + versions list
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/versions",
        params: { filename: "syllabus-v2.pdf", content_type: "application/pdf", file_size: PDF_BYTES.bytesize, note: "Updated" },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :created
      version_id = response.parsed_body.dig("version", "id")
      version = CohortFileVersion.find(version_id)
      store.put(version.upload_key, PDF_BYTES, "application/pdf")

      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/versions/#{version_id}/complete",
        headers: headers_for(@csg_admin_2, "csg"), as: :json
      assert_response :forbidden
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/versions/#{version_id}/complete",
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      get "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/versions", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      assert_equal 2, response.parsed_body["versions"].size

      # 3. Stale grant rejected on complete
      post "/api/v1/cohorts/#{@csg_cohort.id}/files",
        params: { kind: "file", filename: "stale.pdf", content_type: "application/pdf", file_size: PDF_BYTES.bytesize },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :created
      stale_file = CohortFile.find(response.parsed_body.dig("file", "id"))
      S3ObjectGrant.find_by!(s3_key: stale_file.upload_key).update!(state: "aborted", aborted_at: Time.current)
      store.put(stale_file.upload_key, PDF_BYTES, "application/pdf")
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{stale_file.id}/complete", headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_stale", response.parsed_body["code"]

      # 4. Copy to students, rename folder, update, index, export_zip
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/copy_to_students", headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      assert_equal 1, response.parsed_body["copied_count"]

      patch "/api/v1/cohorts/#{@csg_cohort.id}/files/rename_folder",
        params: { from_folder: "General", to_folder: "Handouts" }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      assert_equal 2, response.parsed_body["updated_count"]

      patch "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}",
        params: { title: "Syllabus Final" }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok

      get "/api/v1/cohorts/#{@csg_cohort.id}/files", headers: headers_for(@csg_admin, "csg")
      assert_response :ok
      assert_equal 1, response.parsed_body["class_files"].size
      get "/api/v1/cohorts/#{@csg_cohort.id}/files", headers: headers_for(@hafa_admin, "hafa")
      assert_response :not_found

      get "/api/v1/cohorts/#{@csg_cohort.id}/files/export_zip", params: { scope: "class" }, headers: headers_for(@csg_admin, "csg")
      assert_response :ok
      assert_equal "application/zip", response.media_type
      get "/api/v1/cohorts/#{@csg_cohort.id}/files/export_zip", params: { scope: "my_files" }, headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      # Staff cannot export a foreign school's student folder.
      get "/api/v1/cohorts/#{@csg_cohort.id}/files/export_zip",
        params: { scope: "student", student_id: @hafa_only_student.id }, headers: headers_for(@csg_admin, "csg")
      assert_response :unprocessable_entity

      # 5. Docs, revisions, restore_revision, reviews, comments (with DriveNotificationDispatch seam)
      post "/api/v1/cohorts/#{@csg_cohort.id}/files",
        params: { kind: "doc", title: "Student Notes", doc_content: "# Initial" },
        headers: headers_for(@dual_learner, "csg"), as: :json
      assert_response :created
      doc_id = response.parsed_body.dig("file", "id")

      get "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc_id}/doc", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      base_version = response.parsed_body["doc_version"]

      patch "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc_id}/doc",
        params: { doc_content: "# Revised", base_doc_version: base_version, save_revision: true },
        headers: headers_for(@dual_learner, "csg"), as: :json
      assert_response :ok
      next_version = response.parsed_body["doc_version"]

      get "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc_id}/revisions", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      rev_id = response.parsed_body["revisions"].last["id"]
      get "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc_id}/revisions/#{rev_id}", headers: headers_for(@dual_learner, "csg")
      assert_response :ok

      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc_id}/revisions/#{rev_id}/restore",
        params: { base_doc_version: next_version }, headers: headers_for(@dual_learner, "csg"), as: :json
      assert_response :ok

      recipients = [ @csg_admin.id, @csg_admin_2.id, @csg_instructor.id ].sort
      notices = Notification.where(notifiable_type: "CohortFile", notifiable_id: doc_id)

      assert_difference "Notification.count", recipients.size do
        patch "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc_id}/review",
          params: { review_status: "needs_review" }, headers: headers_for(@dual_learner, "csg"), as: :json
        assert_response :ok
      end
      assert_equal recipients.map { |id| [ id, @csg.id, "File ready for review" ] },
        notices.order(:user_id).pluck(:user_id, :school_id, :title)

      assert_no_difference "Notification.count" do
        post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc_id}/comments",
          params: { body: "Please take a look" }, headers: headers_for(@dual_learner, "csg"), as: :json
        assert_response :created
      end
      assert_equal recipients.map { |id| [ id, @csg.id, "New file comment" ] },
        notices.order(:user_id).pluck(:user_id, :school_id, :title)
      comment_id = response.parsed_body.dig("comment", "id")
      get "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc_id}/comments", headers: headers_for(@csg_admin, "csg")
      assert_response :ok
      assert_equal 1, response.parsed_body["comments"].size
      delete "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc_id}/comments/#{comment_id}", headers: headers_for(@csg_admin, "csg")
      assert_response :no_content

      # 6. Import from curriculum & copy from cohort (same-school ok, foreign source cohort rejected!)
      @csg_curriculum.curriculum_files.create!(school_id: @csg.id, kind: "link", title: "Template Link",
        external_url: "https://example.com/tpl", uploaded_by: @csg_admin, ready: true)
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/import_curriculum", headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      assert_equal 1, response.parsed_body["imported_count"]

      post "/api/v1/cohorts/#{@csg_cohort_2.id}/files/copy_from_cohort",
        params: { source_cohort_id: @csg_cohort.id }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      assert_operator response.parsed_body["copied_count"], :>=, 1

      # Foreign source cohort returns 404 and copies nothing.
      assert_no_difference "CohortFile.count" do
        post "/api/v1/cohorts/#{@csg_cohort_2.id}/files/copy_from_cohort",
          params: { source_cohort_id: @hafa_cohort.id }, headers: headers_for(@csg_admin, "csg"), as: :json
        assert_response :not_found
      end

      # 7. Destroy cleans up stored keys
      delete "/api/v1/cohorts/#{@csg_cohort.id}/files/#{stale_file.id}", params: { pending_only: true }, headers: headers_for(@csg_admin, "csg")
      assert_response :no_content
    end
  end

  test "curriculum files and curriculum resources scope grants, reads, retries, and foreign curriculum denials" do
    with_fake_storage do |store|
      # CurriculumFiles: create, wrong actor complete, complete, retry, download, preview, link, doc, update, destroy
      post "/api/v1/curricula/#{@csg_curriculum.id}/files",
        params: { filename: "guide.md", content_type: "text/markdown", file_size: MD_BYTES.bytesize, title: "Guide" },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :created
      tpl = CurriculumFile.find(response.parsed_body.dig("file", "id"))
      store.put(tpl.upload_key, MD_BYTES, "text/markdown")

      post "/api/v1/curricula/#{@csg_curriculum.id}/files/#{tpl.id}/complete", headers: headers_for(@csg_admin_2, "csg"), as: :json
      assert_response :forbidden
      post "/api/v1/curricula/#{@csg_curriculum.id}/files/#{tpl.id}/complete", headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      post "/api/v1/curricula/#{@csg_curriculum.id}/files/#{tpl.id}/complete", headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok

      get "/api/v1/curricula/#{@csg_curriculum.id}/files", headers: headers_for(@csg_instructor, "csg")
      assert_response :ok
      get "/api/v1/curricula/#{@csg_curriculum.id}/files/#{tpl.id}/download", headers: headers_for(@csg_instructor, "csg")
      assert_response :ok
      get "/api/v1/curricula/#{@csg_curriculum.id}/files/#{tpl.id}/preview", headers: headers_for(@csg_instructor, "csg")
      assert_response :ok
      assert_equal "markdown", response.parsed_body["preview_mode"]
      assert_includes response.parsed_body["text"], "Course Notes"

      post "/api/v1/curricula/#{@csg_curriculum.id}/files/links",
        params: { external_url: "https://example.com/docs", title: "Docs" }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :created
      post "/api/v1/curricula/#{@csg_curriculum.id}/files/docs",
        params: { title: "Template Doc", doc_content: "# Hello" }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :created
      doc_tpl_id = response.parsed_body.dig("file", "id")
      get "/api/v1/curricula/#{@csg_curriculum.id}/files/#{doc_tpl_id}/doc", headers: headers_for(@csg_instructor, "csg")
      assert_response :ok
      patch "/api/v1/curricula/#{@csg_curriculum.id}/files/#{doc_tpl_id}",
        params: { title: "Renamed Doc", base_doc_version: 1 }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      delete "/api/v1/curricula/#{@csg_curriculum.id}/files/#{doc_tpl_id}", headers: headers_for(@csg_admin, "csg")
      assert_response :no_content

      # Foreign school admin (even with admin role in Hafa) gets 404 on CSG curriculum.
      get "/api/v1/curricula/#{@csg_curriculum.id}/files", headers: headers_for(@hafa_admin, "hafa")
      assert_response :not_found

      # CurriculumResources: create, wrong actor complete, complete, retry, index, download, and destroy
      post "/api/v1/curricula/#{@csg_curriculum.id}/resources",
        params: { title: "Starter ZIP", filename: "starter.zip", file_size: ZIP_BYTES.bytesize },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :created
      res = CurriculumResource.find(response.parsed_body.dig("resource", "download_id"))
      store.put(res.upload_key, ZIP_BYTES, "application/zip")

      post "/api/v1/curricula/#{@csg_curriculum.id}/resources/#{res.id}/complete", headers: headers_for(@csg_admin_2, "csg"), as: :json
      assert_response :forbidden
      post "/api/v1/curricula/#{@csg_curriculum.id}/resources/#{res.id}/complete", headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      post "/api/v1/curricula/#{@csg_curriculum.id}/resources/#{res.id}/complete", headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok

      get "/api/v1/curricula/#{@csg_curriculum.id}/resources", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      assert_equal 1, response.parsed_body["resources"].size
      post "/api/v1/curricula/#{@csg_curriculum.id}/resources/#{res.id}/download", headers: headers_for(@dual_learner, "csg"), as: :json
      assert_response :ok
      assert_includes response.parsed_body["url"], res.s3_key

      # Foreign school admin gets 404.
      post "/api/v1/curricula/#{@csg_curriculum.id}/resources/#{res.id}/download", headers: headers_for(@hafa_admin, "hafa"), as: :json
      assert_response :not_found

      # Pending resource abandon works for admin even after original uploader loses access.
      post "/api/v1/curricula/#{@csg_curriculum.id}/resources",
        params: { title: "Pending ZIP", filename: "pending.zip", file_size: ZIP_BYTES.bytesize },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :created
      pending_res_id = response.parsed_body.dig("resource", "download_id")
      @csg.school_memberships.find_by!(user: @csg_admin).update!(state: :revoked)
      delete "/api/v1/curricula/#{@csg_curriculum.id}/resources/#{pending_res_id}", headers: headers_for(@csg_admin_2, "csg")
      assert_response :no_content
      refute CurriculumResource.exists?(pending_res_id)
    end
  end

  test "uploads multipart lifecycle, recordings, lesson links, resources, student recordings, and cleanup after owner removal" do
    with_fake_storage do |store|
      # 1. Multipart upload bound to CSG cohort by instructor
      post "/api/v1/uploads/multipart/initiate",
        params: { cohort_id: @csg_cohort.id, filename: "week1.mp4", content_type: "video/mp4", file_size: MP4_BYTES.bytesize },
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :ok
      mp_key = response.parsed_body["s3_key"]
      mp_id = response.parsed_body["upload_id"]

      # Foreign cohort returns 404 on initiate; foreign content_block returns 404 on initiate.
      post "/api/v1/uploads/multipart/initiate",
        params: { cohort_id: @hafa_cohort.id, filename: "x.mp4", content_type: "video/mp4", file_size: 100 },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :not_found
      post "/api/v1/uploads/multipart/initiate",
        params: { content_block_id: @hafa_block.id, filename: "x.mp4", content_type: "video/mp4", file_size: 100 },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :not_found

      # Wrong actor and wrong upload_id denied on part_url
      post "/api/v1/uploads/multipart/part_url",
        params: { s3_key: mp_key, upload_id: mp_id, part_number: 1 },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :forbidden
      post "/api/v1/uploads/multipart/part_url",
        params: { s3_key: mp_key, upload_id: "wrong-id", part_number: 1 },
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :forbidden
      post "/api/v1/uploads/multipart/part_url",
        params: { s3_key: mp_key, upload_id: mp_id, part_number: 1 },
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :ok

      # Cannot create recording before multipart_complete
      store.put(mp_key, MP4_BYTES, "video/mp4")
      post "/api/v1/cohorts/#{@csg_cohort.id}/recordings",
        params: { title: "Too Early", s3_key: mp_key, content_type: "video/mp4", file_size: MP4_BYTES.bytesize },
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_incomplete", response.parsed_body["code"]

      # Complete multipart + idempotent retry
      post "/api/v1/uploads/multipart/complete",
        params: { s3_key: mp_key, upload_id: mp_id, parts: [ { part_number: 1, etag: "\"etag-1\"" } ] },
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :no_content
      post "/api/v1/uploads/multipart/complete",
        params: { s3_key: mp_key, upload_id: mp_id, parts: [ { part_number: 1, etag: "\"etag-1\"" } ] },
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :no_content

      # The uploader teaches both cohorts. Only the grant's parent blocks this attachment.
      @csg_cohort_2.cohort_instructor_assignments.create!(user: @csg_instructor)
      post "/api/v1/cohorts/#{@csg_cohort_2.id}/recordings",
        params: { title: "Wrong Cohort", s3_key: mp_key, content_type: "video/mp4", file_size: MP4_BYTES.bytesize },
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_parent_mismatch", response.parsed_body["code"]

      # Attach to correct cohort with same-school lesson_ids (and verify foreign lesson_id returns 404 and does nothing)
      assert_no_difference "Recording.count" do
        post "/api/v1/cohorts/#{@csg_cohort.id}/recordings",
          params: { title: "Week 1", s3_key: mp_key, content_type: "video/mp4", file_size: MP4_BYTES.bytesize,
                    lesson_ids: [ @hafa_lesson.id ], publish_immediately: true },
          headers: headers_for(@csg_instructor, "csg"), as: :json
        assert_response :not_found
      end
      assert_equal "uploaded", S3ObjectGrant.find_by!(s3_key: mp_key).state

      post "/api/v1/cohorts/#{@csg_cohort.id}/recordings",
        params: { title: "Week 1", s3_key: mp_key, content_type: "video/mp4", file_size: MP4_BYTES.bytesize,
                  lesson_ids: [ @csg_lesson.id ], publish_immediately: true },
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :created
      rec_id = response.parsed_body.dig("recording", "id")
      rec = Recording.find(rec_id)
      assert_equal @csg.id, rec.school_id
      assert_equal @csg_curriculum.id, rec.lesson_recordings.first.curriculum_id

      # Presign, index, lesson_options, show, update, stream_url, reorder, destroy
      post "/api/v1/cohorts/#{@csg_cohort.id}/recordings_presign",
        params: { filename: "clip.mp4", content_type: "video/mp4" },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      presigned_key = response.parsed_body["s3_key"]
      assert S3ObjectGrant.exists?(school_id: @csg.id, s3_key: presigned_key, purpose: "recording_upload")

      get "/api/v1/cohorts/#{@csg_cohort.id}/recordings", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      assert_equal [ rec_id ], response.parsed_body["recordings"].map { |r| r["id"] }
      get "/api/v1/cohorts/#{@csg_cohort.id}/recordings/lesson_options", headers: headers_for(@csg_admin, "csg")
      assert_response :ok
      get "/api/v1/cohorts/#{@csg_cohort.id}/recordings/#{rec_id}", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      get "/api/v1/cohorts/#{@csg_cohort.id}/recordings/#{rec_id}/stream_url", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      assert_includes response.parsed_body["stream_url"], mp_key
      get "/api/v1/cohorts/#{@csg_cohort.id}/recordings/#{rec_id}/stream_url", headers: headers_for(@hafa_admin, "hafa")
      assert_response :not_found

      patch "/api/v1/cohorts/#{@csg_cohort.id}/recordings/#{rec_id}",
        params: { title: "Week 1 Updated" }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      patch "/api/v1/cohorts/#{@csg_cohort.id}/recordings_reorder",
        params: { recording_ids: [ rec_id ] }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok

      # Cleanup after owner removal: instructor starts an upload, gets revoked, admin aborts & abandons!
      post "/api/v1/uploads/multipart/initiate",
        params: { cohort_id: @csg_cohort.id, filename: "orphan.mp4", content_type: "video/mp4", file_size: 100 },
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :ok
      orphan_key = response.parsed_body["s3_key"]
      orphan_upload_id = response.parsed_body["upload_id"]
      store.put(orphan_key, MP4_BYTES, "video/mp4")

      @csg_inst_membership.update!(state: :revoked)
      # Foreign admin cannot abort or abandon CSG's orphan.
      delete "/api/v1/uploads/multipart/abort",
        params: { s3_key: orphan_key, upload_id: orphan_upload_id }, headers: headers_for(@hafa_admin, "hafa"), as: :json
      assert_response :forbidden
      delete "/api/v1/uploads/abandon", params: { s3_key: orphan_key }, headers: headers_for(@hafa_admin, "hafa"), as: :json
      assert_response :forbidden

      # Same-school admin can abort & abandon after the original uploader is revoked.
      delete "/api/v1/uploads/multipart/abort",
        params: { s3_key: orphan_key, upload_id: orphan_upload_id }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :no_content
      delete "/api/v1/uploads/abandon", params: { s3_key: orphan_key }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :no_content
      assert_includes store.deleted, orphan_key

      # Resources & StudentRecordings isolate per school even for dual-enrolled learner!
      @hafa_cohort.recordings.create!(school_id: @hafa.id, title: "Hafa Rec", source_kind: "youtube",
        source_url: "https://youtube.com/watch?v=hafa", uploaded_by: @hafa_admin, status: :published)
      get "/api/v1/resources", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      assert_equal [ "CSG Guide" ], response.parsed_body["resources"].map { |r| r["title"] }
      get "/api/v1/resources", params: { cohort_id: @hafa_cohort.id }, headers: headers_for(@dual_learner, "csg")
      assert_response :not_found

      get "/api/v1/recordings", headers: headers_for(@dual_learner, "csg")
      assert_response :ok
      assert_equal [ rec_id ], response.parsed_body["items"].map { |r| r["id"] }
      get "/api/v1/recordings", params: { cohort_id: @hafa_cohort.id }, headers: headers_for(@dual_learner, "csg")
      assert_response :not_found

      delete "/api/v1/cohorts/#{@csg_cohort.id}/recordings/#{rec_id}", headers: headers_for(@csg_admin, "csg")
      assert_response :no_content
    end
  end

  test "watch progresses scope update, cohort matrices, and BOTH per-learner media progress lists even without a cohort filter" do
    csg_rec = @csg_cohort.recordings.create!(school_id: @csg.id, title: "CSG Recording", source_kind: "youtube",
      source_url: "https://youtube.com/watch?v=csg1", duration_seconds: 100, uploaded_by: @csg_admin, status: :published)
    hafa_rec = @hafa_cohort.recordings.create!(school_id: @hafa.id, title: "Hafa Recording", source_kind: "youtube",
      source_url: "https://youtube.com/watch?v=hafa1", duration_seconds: 100, uploaded_by: @hafa_admin, status: :published)

    # Dual learner updates CSG watch progress, cannot update Hafa recording under CSG selector.
    legacy_progress = WatchProgress.create!(user: @dual_learner, recording: csg_rec, last_position_seconds: 10, total_watched_seconds: 10)
    WatchProgress.where(id: legacy_progress.id).update_all(school_id: nil)
    patch "/api/v1/watch_progress",
      params: { recording_id: csg_rec.id, last_position_seconds: 50, total_watched_seconds: 50, duration_seconds: 100 },
      headers: headers_for(@dual_learner, "csg"), as: :json
    assert_response :ok
    assert_equal @csg.id, legacy_progress.reload.school_id
    refute legacy_progress.update(school_id: @hafa.id)

    patch "/api/v1/watch_progress",
      params: { recording_id: hafa_rec.id, last_position_seconds: 50, total_watched_seconds: 50, duration_seconds: 100 },
      headers: headers_for(@dual_learner, "csg"), as: :json
    assert_response :not_found

    # Dual learner also updates Hafa watch progress under Hafa selector.
    patch "/api/v1/watch_progress",
      params: { recording_id: hafa_rec.id, last_position_seconds: 80, total_watched_seconds: 80, duration_seconds: 100 },
      headers: headers_for(@dual_learner, "hafa"), as: :json
    assert_response :ok

    # Seed lesson video progress in BOTH schools for the dual learner.
    Progress.create!(user: @dual_learner, enrollment: @csg_enrollment, content_block: @csg_block,
      video_last_position: 30, video_total_watched: 30, video_duration: 120, status: :in_progress)
    Progress.create!(user: @dual_learner, enrollment: @hafa_enrollment, content_block: @hafa_block,
      video_last_position: 90, video_total_watched: 90, video_duration: 180, status: :in_progress)

    # WITHOUT cohort_id filter: CSG admin sees ONLY CSG recordings and CSG lesson videos for @dual_learner!
    get "/api/v1/watch_progress/student/#{@dual_learner.id}", headers: headers_for(@csg_admin, "csg")
    assert_response :ok
    assert_equal [ csg_rec.id ], response.parsed_body["watch_progresses"].map { |r| r["recording_id"] }

    get "/api/v1/watch_progress/student/#{@dual_learner.id}/lesson_videos", headers: headers_for(@csg_admin, "csg")
    assert_response :ok
    assert_equal [ @csg_block.id ], response.parsed_body["lesson_videos"].map { |v| v["content_block_id"] }

    # Foreign-only user returns 404 on both student progress endpoints.
    get "/api/v1/watch_progress/student/#{@hafa_only_student.id}", headers: headers_for(@csg_admin, "csg")
    assert_response :not_found
    get "/api/v1/watch_progress/student/#{@hafa_only_student.id}/lesson_videos", headers: headers_for(@csg_admin, "csg")
    assert_response :not_found

    # Foreign cohort_id returns 404 on both student progress endpoints.
    get "/api/v1/watch_progress/student/#{@dual_learner.id}", params: { cohort_id: @hafa_cohort.id }, headers: headers_for(@csg_admin, "csg")
    assert_response :not_found
    get "/api/v1/watch_progress/student/#{@dual_learner.id}/lesson_videos", params: { cohort_id: @hafa_cohort.id }, headers: headers_for(@csg_admin, "csg")
    assert_response :not_found

    # Cohort watch progress & lesson video progress matrices: same school ok, foreign cohort 404.
    get "/api/v1/cohorts/#{@csg_cohort.id}/watch_progress", headers: headers_for(@csg_admin, "csg")
    assert_response :ok
    assert_equal [ csg_rec.id ], response.parsed_body["recordings"].map { |r| r["id"] }
    get "/api/v1/cohorts/#{@hafa_cohort.id}/watch_progress", headers: headers_for(@csg_admin, "csg")
    assert_response :not_found

    get "/api/v1/cohorts/#{@csg_cohort.id}/lesson_video_progress", headers: headers_for(@csg_admin, "csg")
    assert_response :ok
    assert_equal [ @csg_block.id ], response.parsed_body["videos"].map { |v| v["id"] }
    get "/api/v1/cohorts/#{@hafa_cohort.id}/lesson_video_progress", headers: headers_for(@csg_admin, "csg")
    assert_response :not_found
  end

  test "cleanup authorizes before mutating, allows admin cleanup after parent deletion, and reports storage delete failure honestly" do
    with_fake_storage do |store|
      # 1. Instructor starts a multipart upload, then loses cohort assignment: abandon gets 403 and does NOT abort the grant.
      post "/api/v1/uploads/multipart/initiate",
        params: { cohort_id: @csg_cohort.id, filename: "lost_access.mp4", content_type: "video/mp4", file_size: MP4_BYTES.bytesize },
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :ok
      lost_key = response.parsed_body["s3_key"]
      lost_upload_id = response.parsed_body["upload_id"]
      store.put(lost_key, MP4_BYTES, "video/mp4")

      CohortInstructorAssignment.where(cohort: @csg_cohort, user: @csg_instructor).delete_all
      delete "/api/v1/uploads/abandon", params: { s3_key: lost_key }, headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :forbidden
      assert_equal "issued", S3ObjectGrant.find_by!(s3_key: lost_key).state
      assert store.objects.key?(lost_key), "object must not be deleted on 403"

      # 2. Storage delete failure returns 502, commits state="cancelled" together with PendingS3Deletion,
      #    and when storage recovers PendingS3Deletion.drain! deletes the object and clears the queue row.
      original_delete = S3Service.method(:delete_object)
      S3Service.define_singleton_method(:delete_object) { |_key| false }
      begin
        assert_difference "PendingS3Deletion.count", 1 do
          delete "/api/v1/uploads/abandon", params: { s3_key: lost_key }, headers: headers_for(@csg_admin, "csg"), as: :json
          assert_response :bad_gateway
        end
        assert_equal "cancelled", S3ObjectGrant.find_by!(s3_key: lost_key).state
        assert_equal @csg.id, PendingS3Deletion.find_by!(key: lost_key).school_id
        assert store.objects.key?(lost_key), "object is still in S3 until storage recovers"
      ensure
        S3Service.define_singleton_method(:delete_object, original_delete)
      end

      PendingS3Deletion.where(key: lost_key).update_all(next_attempt_at: 1.minute.ago)
      drain_metrics = {}
      assert_equal 1, PendingS3Deletion.drain!(metrics: drain_metrics, school_id: @csg.id)
      assert_includes store.deleted, lost_key
      refute store.objects.key?(lost_key), "worker must delete the object once storage recovers"
      refute PendingS3Deletion.exists?(key: lost_key)

      # 3. Same-school admin can abort multipart AND abandon after the cohort has been deleted.
      temp_cohort = Cohort.create!(school_id: @csg.id, name: "Temp Cohort", curriculum: @csg_curriculum, start_date: Date.current - 1)
      post "/api/v1/uploads/multipart/initiate",
        params: { cohort_id: temp_cohort.id, filename: "orphan_abort.mp4", content_type: "video/mp4", file_size: MP4_BYTES.bytesize },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      orphan_key = response.parsed_body["s3_key"]
      orphan_upload_id = response.parsed_body["upload_id"]
      store.put(orphan_key, MP4_BYTES, "video/mp4")

      temp_cohort.destroy!

      delete "/api/v1/uploads/multipart/abort",
        params: { s3_key: orphan_key, upload_id: orphan_upload_id },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :no_content
      assert_equal "aborted", S3ObjectGrant.find_by!(s3_key: orphan_key).state

      # Abandon also succeeds for same-school admin after parent deletion and removes the S3 object.
      delete "/api/v1/uploads/abandon", params: { s3_key: orphan_key }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :no_content
      assert_includes store.deleted, orphan_key
      refute store.objects.key?(orphan_key)

      # Clean up the earlier lost_key multipart upload too once delete_object is restored.
      delete "/api/v1/uploads/multipart/abort",
        params: { s3_key: lost_key, upload_id: lost_upload_id },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :no_content
    end
  end

  test "retrying original file complete after publishing version 2 resolves through the immutable v1 grant" do
    with_fake_storage do |store|
      post "/api/v1/cohorts/#{@csg_cohort.id}/files",
        params: { filename: "guide.pdf", content_type: "application/pdf", file_size: PDF_BYTES.bytesize, title: "Guide" },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :created
      file_id = response.parsed_body.dig("file", "id")
      v1_upload_key = response.parsed_body.dig("fields", "key")
      store.put(v1_upload_key, PDF_BYTES, "application/pdf")

      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/complete",
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok

      # Publish version 2, which overwrites cohort_files.upload_key with v2's upload_key.
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/versions",
        params: { filename: "guide-v2.pdf", content_type: "application/pdf", file_size: PDF_BYTES.bytesize, note: "v2" },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :created
      version_id = response.parsed_body.dig("version", "id")
      v2_upload_key = response.parsed_body.dig("fields", "key")
      store.put(v2_upload_key, PDF_BYTES, "application/pdf")

      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/versions/#{version_id}/complete",
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      assert_equal v2_upload_key, CohortFile.find(file_id).upload_key

      # Retrying original v1 complete still succeeds for the original uploader via the immutable v1 grant.
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/complete",
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      assert_equal 2, response.parsed_body.dig("file", "version_number")

      # A different user retrying original complete is still rejected.
      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file_id}/complete",
        headers: headers_for(@csg_instructor, "csg"), as: :json
      assert_response :forbidden
    end
  end

  test "scoped reads exclude unowned nested lesson_recordings and null-school doc revisions or versions for paused learners" do
    # 1. Recording with one owned lesson_recording and one unowned (school_id: nil) lesson_recording.
    rec = @csg_cohort.recordings.create!(
      school_id: @csg.id, title: "Nested Scope Check", source_kind: "youtube",
      source_url: "https://youtube.com/watch?v=nested1", duration_seconds: 120,
      uploaded_by: @csg_admin, status: :published
    )
    LessonRecording.create!(school_id: @csg.id, cohort_id: @csg_cohort.id, curriculum_id: @csg_curriculum.id, lesson: @csg_lesson, recording: rec, position: 0)
    unowned_lesson = @csg_lesson.curriculum_module.lessons.create!(school_id: @csg.id, curriculum_id: @csg_curriculum.id, title: "Unowned Link Lesson", release_day: 2, position: 1)
    unowned_link = LessonRecording.new(recording: rec, lesson: unowned_lesson, position: 1)
    unowned_link.save!(validate: false)
    LessonRecording.where(id: unowned_link.id).update_all(school_id: nil, cohort_id: nil, curriculum_id: nil)

    get "/api/v1/cohorts/#{@csg_cohort.id}/recordings", headers: headers_for(@csg_admin, "csg")
    assert_response :ok
    listed = response.parsed_body["recordings"].find { |r| r["id"] == rec.id }
    assert_equal [ @csg_lesson.id ], listed["lessons"].map { |l| l["id"] }

    get "/api/v1/cohorts/#{@csg_cohort.id}/recordings/#{rec.id}", headers: headers_for(@csg_admin, "csg")
    assert_response :ok
    assert_equal [ @csg_lesson.id ], response.parsed_body.dig("recording", "lessons").map { |l| l["id"] }

    # 2. Paused learner doc view + ZIP export must NOT surface a pre-pause revision with school_id: nil.
    pause_time = 1.day.ago
    @csg_enrollment.update!(status: :paused)
    Enrollment.where(id: @csg_enrollment.id).update_all(paused_at: pause_time, read_cutoff_at: pause_time)

    doc = @csg_cohort.cohort_files.create!(
      school_id: @csg.id, student: @dual_learner, uploaded_by: @dual_learner, kind: "doc",
      title: "Paused Doc", doc_content: "After pause edit", ready: true,
      doc_updated_at: Time.current, doc_updated_by: @dual_learner
    )
    CohortFile.where(id: doc.id).update_all(created_at: 3.days.ago, ready_at: 3.days.ago, shared_at: 3.days.ago, updated_at: 3.days.ago)
    unowned_rev = CohortDocRevision.new(cohort_file: doc, revision_number: 1, title: "Unowned Pre-Pause", content: "Legacy untagged", edited_by: @dual_learner, created_at: 2.days.ago)
    unowned_rev.save!(validate: false)
    CohortDocRevision.where(id: unowned_rev.id).update_all(school_id: nil)

    get "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc.id}/doc", headers: headers_for(@dual_learner, "csg")
    assert_response :forbidden

    get "/api/v1/cohorts/#{@csg_cohort.id}/files/export_zip?scope=my_files", headers: headers_for(@dual_learner, "csg")
    assert_response :unprocessable_entity

    # Once a school-owned pre-pause revision exists, paused learner sees ONLY the school-owned revision.
    CohortDocRevision.create!(
      school_id: @csg.id, cohort_file: doc, revision_number: 2,
      title: "Owned Pre-Pause", content: "Owned snapshot", edited_by: @dual_learner, created_at: 36.hours.ago
    )
    get "/api/v1/cohorts/#{@csg_cohort.id}/files/#{doc.id}/doc", headers: headers_for(@dual_learner, "csg")
    assert_response :ok
    assert_equal "Owned snapshot", response.parsed_body["doc_content"]

    get "/api/v1/cohorts/#{@csg_cohort.id}/files/export_zip?scope=my_files", headers: headers_for(@dual_learner, "csg")
    assert_response :ok
    assert_equal "application/zip", response.media_type
    Zip::File.open_buffer(response.body) do |zip|
      contents = zip.entries.reject(&:directory?).map { |entry| entry.get_input_stream.read }
      assert contents.any? { |content| content.include?("Owned snapshot") }
      refute contents.any? { |content| content.include?("Legacy untagged") }
    end
  end

  test "multipart_initiate requires Lesson (no School fallback) under activation and binds lesson_video_new_multipart for slice 3" do
    with_fake_storage do |_store|
      # Omitting cohort_id, content_block_id, and lesson_id returns 422 under activation.
      post "/api/v1/uploads/multipart/initiate",
        params: { filename: "untargeted.mp4", content_type: "video/mp4", file_size: MP4_BYTES.bytesize },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :unprocessable_entity

      # Foreign lesson_id returns 404.
      post "/api/v1/uploads/multipart/initiate",
        params: { lesson_id: @hafa_lesson.id, filename: "new.mp4", content_type: "video/mp4", file_size: MP4_BYTES.bytesize },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :not_found

      # Same-school lesson_id binds Lesson + purpose lesson_video_new_multipart.
      post "/api/v1/uploads/multipart/initiate",
        params: { lesson_id: @csg_lesson.id, filename: "new.mp4", content_type: "video/mp4", file_size: MP4_BYTES.bytesize },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :ok
      key = response.parsed_body["s3_key"]
      upload_id = response.parsed_body["upload_id"]
      grant = S3ObjectGrant.find_by!(s3_key: key)
      assert_equal "lesson_video_new_multipart", grant.purpose
      assert_equal "Lesson", grant.parent_type
      assert_equal @csg_lesson.id, grant.parent_id

      post "/api/v1/uploads/multipart/complete",
        params: { s3_key: key, upload_id: upload_id, parts: [ { part_number: 1, etag: "\"e1\"" } ] },
        headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :no_content
      assert_equal "uploaded", grant.reload.state

      # Slice 3 creates the ContentBlock and consumes/re-binds the grant cleanly.
      new_block = @csg_lesson.content_blocks.create!(school_id: @csg.id, curriculum_id: @csg_curriculum.id, block_type: :video, title: "Created Block", position: 9)
      context = SchoolContext.resolve(user: @csg_admin, selector: "csg")
      consumed = StorageGrant.consume_new_lesson_video!(context: context, actor: @csg_admin, s3_key: key, content_block: new_block)
      assert_equal "completed", consumed.state
      assert_equal "ContentBlock", consumed.parent_type
      assert_equal new_block.id, consumed.parent_id

      # Abandoning a completed grant returns 409 Conflict and leaves the grant intact.
      delete "/api/v1/uploads/abandon", params: { s3_key: key }, headers: headers_for(@csg_admin, "csg"), as: :json
      assert_response :conflict
      assert_equal "completed", grant.reload.state
    end
  end

  test "video abandon refuses a pending cohort file upload without changing its grant" do
    with_fake_storage do |store|
      headers = headers_for(@csg_admin, "csg")
      post "/api/v1/cohorts/#{@csg_cohort.id}/files",
        params: { kind: "file", filename: "pending.pdf", content_type: "application/pdf", file_size: PDF_BYTES.bytesize },
        headers: headers, as: :json
      assert_response :created
      file = CohortFile.find(response.parsed_body.dig("file", "id"))
      key = file.upload_key
      assert_match(%r{\Acohort_file_uploads/}, key)
      grant = S3ObjectGrant.find_by!(s3_key: key)
      original_grant = grant.attributes
      store.put(key, PDF_BYTES, "application/pdf")

      delete "/api/v1/uploads/abandon", params: { s3_key: key }, headers: headers, as: :json
      assert_response :forbidden
      assert_equal "storage_grant_purpose_mismatch", response.parsed_body["code"]
      assert_equal original_grant, grant.reload.attributes
      refute PendingS3Deletion.exists?(key: key)
      assert store.objects.key?(key)

      post "/api/v1/cohorts/#{@csg_cohort.id}/files/#{file.id}/complete", headers: headers, as: :json
      assert_response :ok
      assert grant.reload.completed?
    end
  end

  test "abandon queues deletion after multipart abort returns NoSuchUpload and storage is unavailable" do
    real_abort = S3Service.method(:abort_multipart_upload)
    with_fake_storage do |store|
      headers = headers_for(@csg_admin, "csg")
      post "/api/v1/uploads/multipart/initiate",
        params: { cohort_id: @csg_cohort.id, filename: "lost.mp4", file_size: MP4_BYTES.bytesize }, headers: headers, as: :json
      assert_response :ok
      key, upload_id = response.parsed_body.values_at("s3_key", "upload_id")
      store.put(key, MP4_BYTES, "video/mp4")

      client = Aws::S3::Client.new(stub_responses: { abort_multipart_upload: "NoSuchUpload" })
      S3Service.define_singleton_method(:s3_client) { client }
      S3Service.define_singleton_method(:bucket_name) { "test-bucket" }
      S3Service.define_singleton_method(:abort_multipart_upload, real_abort)
      delete "/api/v1/uploads/multipart/abort", params: { s3_key: key, upload_id: upload_id }, headers: headers, as: :json
      assert_response :no_content
      assert_equal "aborted", S3ObjectGrant.find_by!(s3_key: key).state
      assert store.objects.key?(key)
      refute PendingS3Deletion.exists?(key: key)

      S3Service.define_singleton_method(:configured?) { false }
      delete "/api/v1/uploads/abandon", params: { s3_key: key }, headers: headers, as: :json
      assert_response :no_content
      pending = PendingS3Deletion.find_by!(key: key, school_id: @csg.id)
      assert_equal 0, PendingS3Deletion.drain!(now: pending.next_attempt_at)
      assert store.objects.key?(key)
      assert PendingS3Deletion.exists?(pending.id)

      S3Service.define_singleton_method(:configured?) { true }
      assert_equal 1, PendingS3Deletion.drain!(now: pending.next_attempt_at)
      refute store.objects.key?(key)
      refute PendingS3Deletion.exists?(pending.id)
    end
  end

  test "an expired multipart upload reconciles via its S3 nonce and can then create a recording" do
    with_fake_storage do |store|
      headers = headers_for(@csg_admin, "csg")
      post "/api/v1/uploads/multipart/initiate",
        params: { cohort_id: @csg_cohort.id, filename: "late.mp4", content_type: "video/mp4", file_size: MP4_BYTES.bytesize },
        headers: headers, as: :json
      assert_response :ok
      key, upload_id = response.parsed_body.values_at("s3_key", "upload_id")
      grant = S3ObjectGrant.find_by!(s3_key: key)
      grant.update!(expires_at: 2.hours.ago)
      initiated_metadata = store.multipart_metadata.fetch(key)
      assert_match(/\A[0-9a-f]{64}\z/, grant.multipart_nonce)
      assert_equal({ "upload-nonce" => grant.multipart_nonce }, initiated_metadata)

      part_md5 = Digest::MD5.hexdigest(MP4_BYTES)
      mp_etag = "\"#{Digest::MD5.hexdigest([ part_md5 ].pack('H*'))}-1\""
      store.objects[key] = { bytes: MP4_BYTES, content_type: "video/mp4", etag: mp_etag }
      S3Service.define_singleton_method(:complete_multipart_upload) { |*| raise "Expired grant must only call HEAD" }

      complete_params = { s3_key: key, upload_id: upload_id, parts: [ { part_number: 1, etag: "\"#{part_md5}\"" } ] }
      post "/api/v1/uploads/multipart/complete", params: complete_params, headers: headers, as: :json
      assert_response :forbidden
      assert_equal "storage_grant_expired", response.parsed_body["code"]

      store.objects[key][:metadata] = initiated_metadata
      post "/api/v1/uploads/multipart/complete", params: complete_params, headers: headers, as: :json
      assert_response :no_content
      assert_equal "uploaded", grant.reload.state
      assert grant.attach_until.future?
      deadline = grant.attach_until

      post "/api/v1/uploads/multipart/complete", params: complete_params, headers: headers, as: :json
      assert_response :no_content
      assert_equal deadline, grant.reload.attach_until

      recording_params = { title: "Late recording", s3_key: key, content_type: "video/mp4", file_size: MP4_BYTES.bytesize }
      post "/api/v1/cohorts/#{@csg_cohort.id}/recordings", params: recording_params, headers: headers, as: :json
      assert_response :created
      assert_equal key, @csg_cohort.recordings.find(response.parsed_body.dig("recording", "id")).s3_key
      assert_equal "completed", grant.reload.state
    end
  end

  test "sharing is opt-in, school scoped, anonymous, replaceable and revocable" do
    rec = @csg_cohort.recordings.create!(title: "Private title", source_kind: "youtube",
      source_url: "https://youtu.be/abcdefghijk", status: :published)
    path = "/api/v1/cohorts/#{@csg_cohort.id}/recordings/#{rec.id}/sharing"
    staff = headers_for(@csg_instructor, "csg")
    learner = headers_for(@dual_learner, "csg")
    get path, headers: staff
    assert_response :not_found
    settings = SchoolSetting.find_or_create_for_context!(SchoolContext.for_school(@csg_admin, @csg.id))
    settings.update!(school_id: @csg.id, features: { public_recording_links: true })
    get path, headers: learner
    assert_response :forbidden
    get path, headers: headers_for(@hafa_admin, "hafa")
    assert_response :not_found
    get path, headers: staff
    assert_response :success
    args = { revision: response.parsed_body["revision"], operation: "enable", confirmed: true }
    patch path, headers: staff, params: args.merge(confirmed: false), as: :json
    assert_response :unprocessable_entity
    assert_empty RecordingShare.all
    patch path, headers: staff, params: args, as: :json
    assert_response :success
    link = response.parsed_body
    token = link.fetch("token")
    assert_equal 43, token.length
    assert_not_includes RecordingShare.last.attributes.to_s, token
    patch path, headers: staff, params: args, as: :json
    assert_response :conflict

    resolve = "/api/v1/public_recording/resolve"
    post resolve, params: { token: token }, as: :json
    assert_response :success
    assert_equal({ "youtube" => "abcdefghijk" }, response.parsed_body)
    report = { token: token, play_id: SecureRandom.uuid }
    post "/api/v1/public_recording/play", params: report, headers: { "User-Agent" => "DemoBot" }, as: :json
    assert_response :no_content
    assert_empty RecordingPlay.all
    2.times do
      post "/api/v1/public_recording/play", params: report, headers: learner, as: :json
      assert_response :no_content
    end
    assert_nil RecordingPlay.sole.user_id
    assert_empty rec.watch_progresses
    2.times do
      post "#{path}/play", params: { play_id: SecureRandom.uuid }, headers: learner, as: :json
      assert_response :no_content
    end
    get path, headers: staff
    stats = response.parsed_body.fetch("stats")
    assert_equal 3, stats["total"]
    assert_equal 1, stats["anonymous"]
    assert_equal [ { "id" => @dual_learner.id, "name" => @dual_learner.full_name, "plays" => 2 } ], stats["students"]
    patch path, headers: staff, params: args.merge(operation: "replace", revision: link["revision"]), as: :json
    assert_response :success
    replacement = response.parsed_body["token"]
    post resolve, params: { token: token }, as: :json
    assert_response :not_found
    settings.update!(features: {})
    settings.update!(features: { public_recording_links: true })
    post resolve, params: { token: replacement }, as: :json
    assert_response :not_found
    assert_equal 3, RecordingPlay.count
    get path, headers: staff
    patch path, headers: staff, params: args.merge(revision: response.parsed_body["revision"]), as: :json
    active = response.parsed_body
    patch path, headers: staff, params: { revision: active["revision"], operation: "revoke" }, as: :json
    assert_response :success
    post resolve, params: { token: active.fetch("token") }, as: :json
    assert_response :not_found
    rec.destroy!
    assert_empty RecordingPlay.all
  end

  test "sharing rejects drafts, external redirects and excessive traffic" do
    SchoolSetting.find_or_create_for_context!(SchoolContext.for_school(@csg_admin, @csg.id))
      .update!(school_id: @csg.id, features: { public_recording_links: true })
    rec = @csg_cohort.recordings.create!(title: "Internal", source_kind: "youtube",
      source_url: "https://youtu.be/abcdefghijk", status: :draft)
    path = "/api/v1/cohorts/#{@csg_cohort.id}/recordings/#{rec.id}/sharing"
    staff = headers_for(@csg_admin, "csg")
    2.times do
      get path, headers: staff
      assert_equal false, response.parsed_body["eligible"]
      patch path, headers: staff, params: { operation: "enable", revision: response.parsed_body["revision"], confirmed: true }, as: :json
      assert_response :unprocessable_entity
      rec.update!(source_kind: "external", source_url: "https://example.test/video", status: :published)
    end
    60.times do
      post "/api/v1/public_recording/resolve", params: { token: "invalid" }, as: :json
      assert_response :not_found
    end
    post "/api/v1/public_recording/resolve", params: { token: "invalid" }, as: :json
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
  end

  test "removing a membership clears play attribution only in that school" do
    membership = @csg.school_memberships.create!(user: @hafa_only_student, role: :student, state: :active)
    [ @csg_cohort, @hafa_cohort ].each do |cohort|
      recording = cohort.recordings.create!(title: "Test", source_kind: "youtube",
        source_url: "https://youtu.be/abcdefghijk", status: :published)
      RecordingPlay.report(recording, SecureRandom.uuid, student: @hafa_only_student)
    end

    membership.destroy!
    assert_nil RecordingPlay.find_by!(school_id: @csg.id).user_id
    assert_equal @hafa_only_student.id, RecordingPlay.find_by!(school_id: @hafa.id).user_id
  end

  test "completed deletion removes student attribution across schools and preserves play totals" do
    [ @csg_cohort, @hafa_cohort ].each do |cohort|
      recording = cohort.recordings.create!(title: "Test", source_kind: "youtube",
        source_url: "https://youtu.be/abcdefghijk", status: :published)
      RecordingPlay.report(recording, SecureRandom.uuid, student: @dual_learner)
      RecordingPlay.report(recording, SecureRandom.uuid)
    end
    request = DataDeletionRequest.create!(user: @dual_learner, status: :processing)
    assert_equal 2, RecordingPlay.where(user_id: @dual_learner.id).count
    request.update!(status: :completed, retention_note: "Removed attribution")
    assert_empty RecordingPlay.where(user_id: @dual_learner.id)
    assert_equal({ false => 2, true => 2 }, RecordingPlay.where(user_id: nil).group(:public_link).count)
    assert_equal 2, @dual_learner.school_memberships.count
  end

  test "sharing signs only the current upload for five minutes and stops issuing URLs on revocation" do
    SchoolSetting.find_or_create_for_context!(SchoolContext.for_school(@csg_admin, @csg.id))
      .update!(school_id: @csg.id, features: { public_recording_links: true })
    rec = @csg_cohort.recordings.create!(title: "Private title", source_kind: "uploaded", content_type: "video/mp4",
      file_size: 100, s3_key: "recordings/cohort_#{@csg_cohort.id}/20270101000000_abcdef12_private.mp4", status: :published)
    share = RecordingShare.new(recording: rec, school_id: @csg.id)
    share.change_link!("enable")
    token = share.token
    with_fake_storage do
      post "/api/v1/public_recording/resolve", params: { token: token }, as: :json
      assert_response :success
      assert_equal "noindex", response.headers["X-Robots-Tag"]
      assert_equal({ "media" => "https://s3.test/get/#{rec.s3_key}?ttl=300" }, response.parsed_body)
      rec.update!(status: :draft)
      rec.update!(status: :published)
      post "/api/v1/public_recording/resolve", params: { token: token }, as: :json
      assert_response :not_found
      assert_nil share.reload.token
    end
  end

  private

  def headers_for(user, selector)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => selector }
  end

  class FakeStore
    attr_reader :objects, :deleted, :multipart_metadata

    def initialize
      @objects = {}
      @deleted = []
      @multipart_metadata = {}
    end

    def put(key, bytes, content_type)
      @objects[key] = { bytes: bytes.b, content_type: content_type, etag: "\"etag-#{key.hash.abs}\"" }
    end
  end

  def with_fake_storage
    store = FakeStore.new
    post_struct = Struct.new(:url, :fields)
    originals = %i[
      configured? s3_client bucket_name generate_presigned_post generate_presigned_url create_multipart_upload
      generate_presigned_upload_part_url complete_multipart_upload abort_multipart_upload
      delete_object object_exists? object_metadata read_prefix stream_object copy_object
    ].index_with { |name| S3Service.method(name) }

    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:generate_presigned_post) { |key, content_type, **_opts| post_struct.new("https://s3.test/post", { "key" => key, "Content-Type" => content_type }) }
    S3Service.define_singleton_method(:generate_presigned_url) { |key, expires_in: 300, **_opts| "https://s3.test/get/#{key}?ttl=#{expires_in}" }
    S3Service.define_singleton_method(:create_multipart_upload) do |key, _ct, metadata: nil|
      store.multipart_metadata[key] = metadata
      "upload-#{SecureRandom.hex(4)}"
    end
    S3Service.define_singleton_method(:generate_presigned_upload_part_url) { |key, upload_id, part_number, **_opts| "https://s3.test/part/#{key}?upload=#{upload_id}&part=#{part_number}" }
    S3Service.define_singleton_method(:complete_multipart_upload) { |_key, _upload_id, _parts| true }
    S3Service.define_singleton_method(:abort_multipart_upload) { |_key, _upload_id| true }
    S3Service.define_singleton_method(:delete_object) { |key| store.deleted << key; store.objects.delete(key); true }
    S3Service.define_singleton_method(:object_exists?) { |key| store.objects.key?(key) }
    S3Service.define_singleton_method(:object_metadata) do |key|
      obj = store.objects[key]
      obj && { content_type: obj[:content_type], content_length: obj[:bytes].bytesize, etag: obj[:etag], metadata: obj[:metadata], last_modified: Time.current }
    end
    S3Service.define_singleton_method(:read_prefix) do |key, bytes: 512, if_match: nil|
      obj = store.objects[key]
      next nil unless obj
      raise Aws::S3::Errors::PreconditionFailed.new(nil, "mismatch") if if_match && if_match != obj[:etag]

      obj[:bytes].byteslice(0, bytes)
    end
    S3Service.define_singleton_method(:stream_object) do |key, &block|
      obj = store.objects[key]
      next false unless obj

      block.call(obj[:bytes])
      true
    end
    S3Service.define_singleton_method(:copy_object) do |src, dst, etag: nil|
      obj = store.objects.fetch(src)
      raise Aws::S3::Errors::PreconditionFailed.new(nil, "mismatch") if etag && etag != obj[:etag]

      store.objects[dst] = obj.dup
      true
    end

    yield store
  ensure
    originals.each { |name, method| S3Service.define_singleton_method(name, method) }
    S3Service.singleton_class.send(:private, :s3_client, :bucket_name)
  end
end
