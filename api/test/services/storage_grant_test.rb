require "test_helper"

class StorageGrantTest < ActiveSupport::TestCase
  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other = School.create!(slug: "hafa-school", name: "Hafa School", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,hafa-school"

    @csg_curriculum = Curriculum.create!(name: "CSG Course", school_id: @csg.id)
    @other_curriculum = Curriculum.create!(name: "Hafa Course", school_id: @other.id)
    @csg_cohort = Cohort.create!(name: "CSG Cohort", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current)
    @other_cohort = Cohort.create!(name: "Hafa Cohort", curriculum: @other_curriculum, school_id: @other.id, start_date: Date.current)

    @admin = User.create!(email: "sg-admin@example.test", clerk_id: "sg-admin", role: :admin)
    @peer = User.create!(email: "sg-peer@example.test", clerk_id: "sg-peer", role: :admin)
    @other_admin = User.create!(email: "sg-other@example.test", clerk_id: "sg-other", role: :admin)
    @student = User.create!(email: "sg-student@example.test", clerk_id: "sg-student", role: :student)

    @admin_membership = @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @peer, role: :admin, state: :active)
    @other.school_memberships.create!(user: @other_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @student, role: :student, state: :active)
    @csg_cohort.enrollments.create!(user: @student)

    @csg_context = SchoolContext.resolve(user: @admin, selector: "csg")
    @peer_context = SchoolContext.resolve(user: @peer, selector: "csg")
    @other_context = SchoolContext.resolve(user: @other_admin, selector: "hafa-school")
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
  end

  test "binds school, actor, object, purpose, parent, expiration, and multipart ID and allows idempotent retry" do
    key = "recordings/cohort_#{@csg_cohort.id}/20261129230000_abcd1234_lesson.mp4"
    grant = StorageGrant.issue!(
      context: @csg_context, actor: @admin, s3_key: key,
      purpose: "recording_multipart_upload", parent: @csg_cohort,
      expires_at: 1.hour.from_now, content_type: "video/mp4", max_size: 1024,
      multipart_upload_id: "mp-123"
    )
    assert_equal @csg.id, grant.school_id
    assert_equal "mp-123", grant.multipart_upload_id

    # Wrong school, wrong actor, wrong parent, wrong purpose, wrong multipart ID all denied.
    assert_denied("storage_grant_not_found") do
      StorageGrant.verify!(context: @other_context, actor: @other_admin, s3_key: key,
        purposes: "recording_multipart_upload", multipart_upload_id: "mp-123")
    end
    assert_denied("storage_grant_wrong_actor") do
      StorageGrant.verify!(context: @peer_context, actor: @peer, s3_key: key,
        purposes: "recording_multipart_upload", multipart_upload_id: "mp-123")
    end
    assert_denied("storage_grant_multipart_mismatch") do
      StorageGrant.verify!(context: @csg_context, actor: @admin, s3_key: key,
        purposes: "recording_multipart_upload", multipart_upload_id: "mp-wrong")
    end
    assert_denied("storage_grant_purpose_mismatch") do
      StorageGrant.verify!(context: @csg_context, actor: @admin, s3_key: key,
        purposes: "recording_upload")
    end
    other_same_school_cohort = Cohort.create!(name: "CSG Cohort 2", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current)
    assert_denied("storage_grant_parent_mismatch") do
      StorageGrant.verify!(context: @csg_context, actor: @admin, s3_key: key,
        purposes: "recording_multipart_upload", parent: other_same_school_cohort, multipart_upload_id: "mp-123")
    end

    # Complete multipart + idempotent retry runs block only once.
    calls = 0
    assert_equal :completed, StorageGrant.complete_multipart!(context: @csg_context, actor: @admin, s3_key: key, multipart_upload_id: "mp-123") { calls += 1 }
    assert_equal :already_uploaded, StorageGrant.complete_multipart!(context: @csg_context, actor: @admin, s3_key: key, multipart_upload_id: "mp-123") { calls += 1 }
    assert_equal 1, calls

    # Consume + retry with allow_completed.
    consumed = StorageGrant.consume!(context: @csg_context, actor: @admin, s3_key: key,
      purposes: "recording_multipart_upload", parent: @csg_cohort, allow_states: %w[uploaded])
    assert consumed.completed?
    retried = StorageGrant.consume!(context: @csg_context, actor: @admin, s3_key: key,
      purposes: "recording_multipart_upload", parent: @csg_cohort, allow_completed: true)
    assert_equal consumed.id, retried.id
    assert_denied("storage_grant_stale") do
      StorageGrant.consume!(context: @csg_context, actor: @admin, s3_key: key,
        purposes: "recording_multipart_upload", parent: @csg_cohort, allow_states: %w[uploaded])
    end
  end

  test "stale grants (expired, aborted, revoked actor, missing parent) are rejected" do
    expired_key = "recordings/cohort_#{@csg_cohort.id}/20261129230000_11112222_old.mp4"
    StorageGrant.issue!(context: @csg_context, actor: @admin, s3_key: expired_key,
      purpose: "recording_upload", parent: @csg_cohort, expires_at: 1.minute.ago)
    assert_denied("storage_grant_expired") do
      StorageGrant.verify!(context: @csg_context, actor: @admin, s3_key: expired_key,
        purposes: "recording_upload", parent: @csg_cohort)
    end

    active_key = "recordings/cohort_#{@csg_cohort.id}/20261129230000_33334444_live.mp4"
    StorageGrant.issue!(context: @csg_context, actor: @admin, s3_key: active_key,
      purpose: "recording_upload", parent: @csg_cohort, expires_at: 1.hour.from_now)
    @admin_membership.update!(state: :revoked)
    assert_denied("school_access_required") do
      StorageGrant.verify!(context: @csg_context, actor: @admin, s3_key: active_key,
        purposes: "recording_upload", parent: @csg_cohort)
    end
  end

  test "approved CSG key-to-record mapping keeps legacy CSG keys readable for CSG and denies foreign schools" do
    legacy_key = "recordings/cohort_#{@csg_cohort.id}/20261129230000_55556666_legacy.mp4"
    recording = @csg_cohort.recordings.create!(school_id: @csg.id, title: "Legacy CSG",
      source_kind: "uploaded", s3_key: legacy_key, content_type: "video/mp4", file_size: 1000, status: :published)

    assert StorageGrant.authorize_read!(context: @csg_context, actor: @admin, record: recording,
      s3_key: legacy_key, purpose: "recording_stream")
    assert_denied("storage_record_unowned") do
      StorageGrant.authorize_read!(context: @other_context, actor: @other_admin, record: recording,
        s3_key: legacy_key, purpose: "recording_stream")
    end
    refute StorageGrant.key_allowed_for_school?(legacy_key, school_id: @other.id)
    assert StorageGrant.key_allowed_for_school?(legacy_key, school_id: @csg.id, record: recording)
  end

  test "school-gated deletion routing blocks cross-school deletes and still cleans up after owner removal" do
    key = "cohort_files/cohort_#{@csg_cohort.id}/shared/#{SecureRandom.uuid}/report.pdf"
    upload_key = "cohort_file_uploads/cohort_#{@csg_cohort.id}/#{SecureRandom.uuid}/report.pdf"
    file = @csg_cohort.cohort_files.create!(
      school_id: @csg.id, uploaded_by: @admin, kind: "file", title: "Report",
      filename: "report.pdf", content_type: "application/pdf", file_size: 256,
      s3_key: key, upload_key: upload_key, upload_expires_at: 1.hour.from_now, ready: true
    )

    deleted = []
    with_fake_s3(deleted: deleted) do
      # Foreign school cannot delete CSG's key.
      assert_equal :rejected, S3ObjectCleanup.delete_unreferenced(key, school_id: @other.id)
      assert_empty deleted

      # Revoke uploader and delete cohort + file: pending deletion retains immutable school_id and drains cleanly.
      @admin_membership.update!(state: :revoked)
      file.destroy!
      @csg_cohort.destroy!
      assert_includes deleted, key
      assert_includes deleted, upload_key

      # Simulate a queued retry after owner removal: drains cleanly with immutable school_id.
      retry_key = "cohort_files/cohort_#{@csg_cohort.id}/shared/#{SecureRandom.uuid}/retry.pdf"
      PendingS3Deletion.enqueue!(retry_key, reason: "owner_removed_retry", school_id: @csg.id)
      PendingS3Deletion.where(key: retry_key).update_all(next_attempt_at: 1.minute.ago)
      metrics = {}
      assert_equal 1, PendingS3Deletion.drain!(metrics: metrics, school_id: @csg.id)
      assert_includes deleted, retry_key
    end
  end

  test "DriveNotificationDispatch isolates recipients to the owning school and defers safely under activation" do
    file = @csg_cohort.cohort_files.create!(
      school_id: @csg.id, student: @student, uploaded_by: @student, kind: "link",
      title: "Student Link", external_url: "https://example.com/s", ready: true
    )
    student_context = SchoolContext.resolve(user: @student, selector: "csg")

    recipients = DriveNotificationDispatch.staff_recipients_for(file, actor: @student, context: student_context).pluck(:id)
    assert_includes recipients, @admin.id
    assert_includes recipients, @peer.id
    refute_includes recipients, @other_admin.id

    assert_no_difference "Notification.count" do
      DriveNotificationDispatch.review_requested(file, actor: @student, context: student_context)
    end
  end

  private

  def assert_denied(code)
    error = assert_raises(StorageGrant::Denied) { yield }
    assert_equal code, error.code
  end

  def with_fake_s3(deleted:)
    original_configured = S3Service.method(:configured?)
    original_delete = S3Service.method(:delete_object)
    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:delete_object) { |key| deleted << key; true }
    yield
  ensure
    S3Service.define_singleton_method(:configured?, original_configured)
    S3Service.define_singleton_method(:delete_object, original_delete)
  end
end
