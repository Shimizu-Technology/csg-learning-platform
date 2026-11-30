require "test_helper"

class FileAndRecordingConstraintsTest < ActiveSupport::TestCase
  setup do
    @school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other_school = School.create!(slug: "hafa-other", name: "Hafa Other", time_zone: "UTC")

    @curriculum = Curriculum.create!(name: "Course A", school_id: @school.id)
    @same_school_curriculum = Curriculum.create!(name: "Course B", school_id: @school.id)
    @other_curriculum = Curriculum.create!(name: "Foreign Course", school_id: @other_school.id)

    @mod = @curriculum.modules.create!(name: "Module A", school_id: @school.id)
    @lesson = @mod.lessons.create!(title: "Lesson A", school_id: @school.id, curriculum_id: @curriculum.id)
    @other_course_mod = @same_school_curriculum.modules.create!(name: "Module B", school_id: @school.id)
    @other_course_lesson = @other_course_mod.lessons.create!(title: "Lesson B", school_id: @school.id, curriculum_id: @same_school_curriculum.id)
    @foreign_mod = @other_curriculum.modules.create!(name: "Foreign Mod", school_id: @other_school.id)
    @foreign_lesson = @foreign_mod.lessons.create!(title: "Foreign Lesson", school_id: @other_school.id, curriculum_id: @other_curriculum.id)

    @cohort = Cohort.create!(name: "Cohort A", curriculum: @curriculum, school_id: @school.id, start_date: Date.current)
    @cohort_b = Cohort.create!(name: "Cohort B", curriculum: @same_school_curriculum, school_id: @school.id, start_date: Date.current)
    @foreign_cohort = Cohort.create!(name: "Foreign Cohort", curriculum: @other_curriculum, school_id: @other_school.id, start_date: Date.current)

    @admin = User.create!(email: "files-admin@example.test", clerk_id: "files-admin", role: :admin)
    @student = User.create!(email: "files-student@example.test", clerk_id: "files-student", role: :student)
    @outsider = User.create!(email: "files-outsider@example.test", clerk_id: "files-outsider", role: :student)

    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @student_membership = @school.school_memberships.create!(user: @student, role: :student, state: :active)
    @other_school.school_memberships.create!(user: @outsider, role: :student, state: :active)

    @enrollment = @cohort.enrollments.create!(user: @student, school_id: @school.id, curriculum_id: @curriculum.id)
  end

  test "grant and pending deletion tables enforce school, actor membership, and multipart shape" do
    assert_fk "fk_s3_object_grants_actor_membership" do
      S3ObjectGrant.insert_all!([ grant_attrs(actor_id: @outsider.id) ])
    end
    assert_check "chk_s3_object_grants_multipart_binding" do
      S3ObjectGrant.insert_all!([ grant_attrs(purpose: "recording_multipart_upload", multipart_upload_id: nil) ])
    end
    assert ActiveRecord::Base.connection.foreign_key_exists?(:s3_object_grants, :schools, name: "fk_s3_object_grants_school")

    assert_difference "S3ObjectGrant.count" do
      S3ObjectGrant.insert_all!([ grant_attrs ])
    end

    assert_fk "fk_pending_s3_deletions_school" do
      PendingS3Deletion.insert_all!([ {
        key: "cohort_files/cohort_#{@cohort.id}/shared/#{SecureRandom.uuid}/a.pdf",
        reason: "test",
        school_id: 999_999,
        next_attempt_at: 5.minutes.from_now
      } ])
    end

    # Revoked membership rows remain valid for historical FKs.
    @student_membership.update!(state: :revoked)
    assert_difference "S3ObjectGrant.count" do
      S3ObjectGrant.insert_all!([ grant_attrs(actor_id: @student.id, s3_key: "cohort_file_uploads/cohort_#{@cohort.id}/#{SecureRandom.uuid}/b.pdf") ])
    end
  end

  test "curriculum files and resources enforce school-paired curriculum and actor memberships" do
    assert_fk "fk_curriculum_files_curriculum_school" do
      CurriculumFile.insert_all!([ {
        curriculum_id: @other_curriculum.id, school_id: @school.id, kind: "link",
        title: "Foreign link", folder: "General", visibility: "students",
        external_url: "https://example.com", ready: true
      } ])
    end
    assert_fk "fk_curriculum_files_uploaded_by_membership" do
      CurriculumFile.insert_all!([ {
        curriculum_id: @curriculum.id, school_id: @school.id, kind: "link",
        title: "Bad uploader", folder: "General", visibility: "students",
        external_url: "https://example.com", uploaded_by_id: @outsider.id, ready: true
      } ])
    end
    assert_fk "fk_curriculum_resources_curriculum_school" do
      CurriculumResource.insert_all!([ {
        curriculum_id: @other_curriculum.id, school_id: @school.id, title: "Foreign zip",
        filename: "starter.zip", file_size: 128,
        s3_key: "course_resources/curriculum_#{@other_curriculum.id}/#{SecureRandom.uuid}/starter.zip",
        upload_key: "course_resource_uploads/curriculum_#{@other_curriculum.id}/#{SecureRandom.uuid}/starter.zip",
        upload_expires_at: 1.hour.from_now
      } ])
    end
  end

  test "activated file attribution checks membership even without database foreign keys" do
    previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    doc = @cohort.cohort_files.create!(school_id: @school.id, kind: "doc", title: "Owned doc",
      doc_content: "hello", doc_updated_by: @admin, uploaded_by: @admin, ready: true)
    doc.assign_attributes(doc_updated_by: @outsider, reviewed_by: @outsider)
    refute doc.valid?
    assert_equal [ "must belong to this school" ], doc.errors[:doc_updated_by]
    assert_equal [ "must belong to this school" ], doc.errors[:reviewed_by]

    revision = doc.doc_revisions.build(revision_number: 1, title: doc.title, content: doc.doc_content, edited_by: @outsider)
    refute revision.valid?
    assert_equal [ "must belong to this school" ], revision.errors[:edited_by]

    doc.reload.update_columns(doc_updated_by_id: @outsider.id)
    doc.with_lock { doc.save_doc!(content: "Updated by an authorized editor", editor: @admin) }
    assert_nil doc.doc_revisions.order(:revision_number).first.edited_by_id
    assert_equal @admin.id, doc.reload.doc_updated_by_id

    template = @curriculum.curriculum_files.build(kind: "doc", title: "Template", doc_content: "hello", doc_updated_by: @outsider, ready: true)
    refute template.valid?
    assert_equal [ "must belong to this school" ], template.errors[:doc_updated_by]
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous_slugs
  end

  test "cohort files pair cohort, course templates, same-cohort source copies, versions, revisions, comments, and student membership" do
    template = @curriculum.curriculum_files.create!(school_id: @school.id, kind: "link", title: "Template",
      external_url: "https://example.com/t", uploaded_by: @admin, ready: true)
    other_course_template = @same_school_curriculum.curriculum_files.create!(school_id: @school.id, kind: "link",
      title: "Other Course Template", external_url: "https://example.com/t2", uploaded_by: @admin, ready: true)
    class_file = @cohort.cohort_files.create!(school_id: @school.id, kind: "doc", title: "Class Doc",
      doc_content: "hello", doc_updated_at: Time.current, doc_updated_by: @admin, uploaded_by: @admin, ready: true)
    cohort_b_file = @cohort_b.cohort_files.create!(school_id: @school.id, kind: "link", title: "B Link",
      external_url: "https://example.com/b", uploaded_by: @admin, ready: true)
    foreign_file = @foreign_cohort.cohort_files.create!(school_id: @other_school.id, kind: "link", title: "Foreign",
      external_url: "https://example.com/f", uploaded_by: @outsider, ready: true)

    assert_fk "fk_cohort_files_cohort_school" do
      CohortFile.insert_all!([ {
        cohort_id: @foreign_cohort.id, school_id: @school.id, kind: "link", title: "Cross school",
        folder: "General", visibility: "students", external_url: "https://example.com", ready: true
      } ])
    end
    assert_fk "fk_cohort_files_source_curriculum_file_school" do
      CohortFile.insert_all!([ {
        cohort_id: @cohort.id, school_id: @school.id, curriculum_id: @curriculum.id,
        source_curriculum_file_id: other_course_template.id, kind: "link", title: "Wrong course template",
        folder: "General", visibility: "students", external_url: "https://example.com", ready: true
      } ])
    end
    assert_check "chk_cohort_files_source_curriculum_key" do
      CohortFile.insert_all!([ {
        cohort_id: @cohort.id, school_id: @school.id, curriculum_id: nil,
        source_curriculum_file_id: template.id, kind: "link", title: "Missing curriculum key",
        folder: "General", visibility: "students", external_url: "https://example.com", ready: true
      } ])
    end
    assert_fk "fk_cohort_files_source_file_school" do
      CohortFile.insert_all!([ {
        cohort_id: @cohort.id, school_id: @school.id, student_id: @student.id,
        source_file_id: cohort_b_file.id, kind: "link", title: "Cross cohort student copy",
        folder: "General", visibility: "students", external_url: "https://example.com", ready: true
      } ])
    end
    assert_fk "fk_cohort_files_source_cohort_file_school" do
      CohortFile.insert_all!([ {
        cohort_id: @cohort.id, school_id: @school.id, source_cohort_file_id: foreign_file.id,
        kind: "link", title: "Cross school import", folder: "General", visibility: "students",
        external_url: "https://example.com", ready: true
      } ])
    end
    assert_fk "fk_cohort_files_student_membership" do
      CohortFile.insert_all!([ {
        cohort_id: @cohort.id, school_id: @school.id, student_id: @outsider.id,
        kind: "link", title: "Foreign student", folder: "General", visibility: "students",
        external_url: "https://example.com", ready: true
      } ])
    end
    assert_fk "fk_cohort_file_versions_cohort_file_school" do
      CohortFileVersion.insert_all!([ {
        cohort_file_id: foreign_file.id, school_id: @school.id, version_number: 2,
        filename: "v2.pdf", content_type: "application/pdf", file_size: 100,
        s3_key: "cohort_files/cohort_#{@cohort.id}/shared/#{SecureRandom.uuid}/v2.pdf",
        upload_key: "cohort_file_uploads/cohort_#{@cohort.id}/#{SecureRandom.uuid}/v2.pdf",
        upload_expires_at: 1.hour.from_now
      } ])
    end
    assert_fk "fk_cohort_doc_revisions_cohort_file_school" do
      CohortDocRevision.insert_all!([ {
        cohort_file_id: foreign_file.id, school_id: @school.id, revision_number: 1,
        title: "Foreign rev", content: "hi", created_at: Time.current
      } ])
    end
    assert_fk "fk_cohort_file_comments_user_membership" do
      CohortFileComment.insert_all!([ {
        cohort_file_id: class_file.id, school_id: @school.id, user_id: @outsider.id, body: "Foreign comment"
      } ])
    end

    # Deleting a template or source cohort file clears only the source edge, preserving school_id.
    imported = @cohort.cohort_files.create!(school_id: @school.id, curriculum_id: @curriculum.id, source_curriculum_file: template,
      kind: "link", title: "Imported", external_url: "https://example.com/t", uploaded_by: @admin, ready: true)
    assert_equal @curriculum.id, imported.curriculum_id
    template.destroy!
    imported.reload
    assert_nil imported.source_curriculum_file_id
    assert_nil imported.curriculum_id
    assert_equal @school.id, imported.school_id

    student_copy = @cohort.cohort_files.create!(school_id: @school.id, student: @student, source_file: class_file,
      kind: "doc", title: "Copy", doc_content: "hello", doc_updated_at: Time.current, doc_updated_by: @admin,
      uploaded_by: @admin, ready: true)
    class_file.destroy!
    student_copy.reload
    assert_nil student_copy.source_file_id
    assert_equal @school.id, student_copy.school_id
  end

  test "recordings, lesson_recordings, and watch_progresses enforce school, curriculum, and membership keys" do
    recording = @cohort.recordings.create!(school_id: @school.id, title: "Day 1", source_kind: "youtube",
      source_url: "https://youtube.com/watch?v=abc", uploaded_by: @admin, status: :published)
    foreign_recording = @foreign_cohort.recordings.create!(school_id: @other_school.id, title: "Foreign",
      source_kind: "youtube", source_url: "https://youtube.com/watch?v=def", uploaded_by: @outsider, status: :published)

    assert_fk "fk_recordings_cohort_school" do
      Recording.insert_all!([ {
        cohort_id: @foreign_cohort.id, school_id: @school.id, title: "Cross school",
        source_kind: "youtube", source_url: "https://youtube.com/watch?v=1", position: 0, status: 1
      } ])
    end
    assert_fk "fk_lesson_recordings_lesson_school" do
      LessonRecording.insert_all!([ {
        recording_id: recording.id, lesson_id: @other_course_lesson.id,
        school_id: @school.id, cohort_id: @cohort.id, curriculum_id: @curriculum.id, position: 0
      } ])
    end
    assert_fk "fk_lesson_recordings_lesson_school" do
      LessonRecording.insert_all!([ {
        recording_id: recording.id, lesson_id: @foreign_lesson.id,
        school_id: @school.id, cohort_id: @cohort.id, curriculum_id: @curriculum.id, position: 0
      } ])
    end
    assert_fk "fk_lesson_recordings_cohort_school" do
      LessonRecording.insert_all!([ {
        recording_id: recording.id, lesson_id: @other_course_lesson.id,
        school_id: @school.id, cohort_id: @cohort.id, curriculum_id: @same_school_curriculum.id, position: 0
      } ])
    end
    assert_check "chk_lesson_recordings_ownership_keys" do
      LessonRecording.insert_all!([ {
        recording_id: recording.id, lesson_id: @lesson.id,
        school_id: @school.id, cohort_id: nil, curriculum_id: @curriculum.id, position: 0
      } ])
    end
    assert_difference "LessonRecording.count" do
      LessonRecording.insert_all!([ {
        recording_id: recording.id, lesson_id: @lesson.id,
        school_id: @school.id, cohort_id: @cohort.id, curriculum_id: @curriculum.id, position: 0
      } ])
    end

    assert_fk "fk_watch_progresses_recording_school" do
      WatchProgress.insert_all!([ {
        recording_id: foreign_recording.id, user_id: @student.id, school_id: @school.id
      } ])
    end
    assert_fk "fk_watch_progresses_user_membership" do
      WatchProgress.insert_all!([ {
        recording_id: recording.id, user_id: @outsider.id, school_id: @school.id
      } ])
    end
  end

  private

  def grant_attrs(overrides = {})
    {
      school_id: @school.id,
      actor_id: @admin.id,
      s3_key: "cohort_file_uploads/cohort_#{@cohort.id}/#{SecureRandom.uuid}/a.pdf",
      purpose: "cohort_file_upload",
      parent_type: "Cohort",
      parent_id: @cohort.id,
      state: "issued",
      expires_at: 1.hour.from_now
    }.merge(overrides)
  end

  def assert_fk(name)
    error = assert_raises(ActiveRecord::InvalidForeignKey) do
      ActiveRecord::Base.transaction(requires_new: true) { yield }
    end
    assert_equal name, error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end

  def assert_check(name)
    error = assert_raises(ActiveRecord::StatementInvalid) do
      ActiveRecord::Base.transaction(requires_new: true) { yield }
    end
    assert_instance_of PG::CheckViolation, error.cause
    assert_equal name, error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end
end
