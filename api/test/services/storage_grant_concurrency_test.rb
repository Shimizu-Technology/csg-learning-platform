require "test_helper"

# Exercises real multi-connection PostgreSQL row-lock races between multipart
# completion and abandon/abort cancellation (must run non-transactionally so
# worker threads see committed rows across distinct connections).
class StorageGrantConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @created_csg = School.csg.nil?
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"

    @suffix = SecureRandom.hex(4)
    @curriculum = Curriculum.create!(name: "Conc Course #{@suffix}", school_id: @csg.id)
    @cohort = Cohort.create!(name: "Conc Cohort #{@suffix}", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current)
    @admin = User.create!(email: "sg-conc-#{@suffix}@example.test", clerk_id: "sg-conc-#{@suffix}", role: :admin)
    @membership = @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @context = SchoolContext.resolve(user: @admin, selector: "csg")
    @created_keys = []
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
    Recording.where(s3_key: @created_keys).delete_all if @created_keys.any?
    PendingS3Deletion.where(key: @created_keys).delete_all if @created_keys.any?
    S3ObjectGrant.where(s3_key: @created_keys).delete_all if @created_keys.any?
    Cohort.where(id: @cohort&.id).delete_all
    Curriculum.where(id: @curriculum&.id).delete_all
    SchoolMembership.where(id: @membership&.id).delete_all
    User.where(id: @admin&.id).delete_all
    School.where(id: @csg&.id).delete_all if @created_csg
  end

  test "a stale completion claim can be taken over and its recording attached once" do
    key = "recordings/cohort_#{@cohort.id}/20261129100000_#{@suffix}_takeover.mp4"
    @created_keys << key
    claimed_at = 16.minutes.ago
    retry_at = Time.current
    attempt = { context: @context, actor: @admin, s3_key: key, multipart_upload_id: "mp-takeover" }
    grant = StorageGrant.issue!(**attempt, purpose: "recording_multipart_upload", parent: @cohort,
      expires_at: 2.hours.from_now, content_type: "video/mp4", max_size: 4096, multipart_nonce: "original-nonce")
    entered_s3 = Queue.new
    release_s3 = Queue.new

    completer = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        StorageGrant.complete_multipart!(**attempt, now: claimed_at) do
          entered_s3 << true
          release_s3.pop
        end
      end
    rescue StorageGrant::Denied => error
      error
    end

    assert entered_s3.pop(timeout: 5), "original completion never entered S3"
    stale_token = grant.reload.completion_attempt_token
    assert S3ObjectGrant.active(claimed_at + 14.minutes).exists?(grant.id)
    refute S3ObjectGrant.active(retry_at).exists?(grant.id)

    metadata = { content_type: "video/mp4", content_length: 4096, etag: "#{'a' * 32}-1",
      metadata: { "upload-nonce" => grant.multipart_nonce } }
    original_metadata = S3Service.method(:object_metadata)
    S3Service.define_singleton_method(:object_metadata) do |requested_key|
      metadata if requested_key == key
    end
    result = StorageGrant.complete_multipart!(**attempt, now: retry_at) do
      replacement_token = grant.reload.completion_attempt_token
      assert_not_equal stale_token, replacement_token
      assert S3ObjectGrant.active(retry_at).exists?(grant.id)

      release_s3 << true
      assert completer.join(5), "original completion did not settle"
      assert_kind_of StorageGrant::Denied, completer.value
      assert_equal :conflict, completer.value.status
      assert_equal "Upload completion claim was lost", completer.value.message
      assert_equal replacement_token, grant.reload.completion_attempt_token

      raise Aws::S3::Errors::NoSuchUpload.new(nil, "Already assembled by the original attempt")
    end
    assert_equal :reconciled, result
    assert grant.reload.uploaded?
    assert_nil grant.completion_claimed_at

    attach = -> {
      Recording.transaction do
        StorageGrant.consume!(context: @context, actor: @admin, s3_key: key,
          purposes: "recording_multipart_upload", parent: @cohort)
        @cohort.recordings.create!(title: "Recovered recording", s3_key: key,
          source_kind: "uploaded", content_type: "video/mp4", file_size: 4096, position: 0)
      end
    }
    assert_difference -> { Recording.where(s3_key: key).count }, 1, &attach
    assert_no_difference -> { Recording.where(s3_key: key).count } do
      error = assert_raises(StorageGrant::Denied, &attach)
      assert_equal "storage_grant_stale", error.code
    end
    assert grant.reload.completed?
  ensure
    release_s3 << true if completer&.alive?
    completer&.join
    S3Service.define_singleton_method(:object_metadata, original_metadata) if original_metadata
  end

  test "a second complete and an abandon cannot release an in-flight completion claim" do
    key = "recordings/cohort_#{@cohort.id}/20261129100000_#{@suffix}_race1.mp4"
    @created_keys << key
    grant = StorageGrant.issue!(
      context: @context, actor: @admin, s3_key: key,
      purpose: "recording_multipart_upload", parent: @cohort,
      expires_at: 2.hours.from_now, content_type: "video/mp4", max_size: 4096,
      multipart_upload_id: "mp-race-1"
    )

    entered_s3 = Queue.new
    release_s3 = Queue.new

    completer = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        StorageGrant.complete_multipart!(
          context: @context, actor: @admin, s3_key: key, multipart_upload_id: "mp-race-1"
        ) do
          assert_equal 0, S3ObjectGrant.connection.open_transactions, "S3 completion must run outside DB transactions"
          entered_s3 << true
          release_s3.pop
          true
        end
      end
    end

    assert entered_s3.pop(timeout: 5), "first completion never entered S3"
    assert_equal "completing", grant.reload.state
    attempt_token = grant.completion_attempt_token
    assert attempt_token.present?

    retry_error = assert_raises(StorageGrant::Denied) do
      StorageGrant.complete_multipart!(
        context: @context, actor: @admin, s3_key: key, multipart_upload_id: "mp-race-1"
      ) { flunk "a concurrent request must not call S3" }
    end
    assert_equal :conflict, retry_error.status
    assert_equal "storage_grant_in_progress", retry_error.code
    assert_equal attempt_token, grant.reload.completion_attempt_token

    # Concurrent abandon locks the grant row (no S3 wait!), sees state="completing", and returns 409.
    abandon_error = nil
    abandoner = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        begin
          StorageGrant.cancel!(
            context: @context, actor: @admin, s3_key: key,
            purposes: S3ObjectGrant::PURPOSES, allow_admin: true, enqueue_deletion: true
          )
        rescue StorageGrant::Denied => e
          abandon_error = e
        end
      end
    end

    abandoner.join(5)
    assert abandon_error, "expected abandon to be rejected with 409 while completion is in flight"
    assert_equal :conflict, abandon_error.status
    assert_equal "storage_grant_in_progress", abandon_error.code
    refute PendingS3Deletion.exists?(key: key)

    release_s3 << true
    assert_equal :completed, completer.value
    assert_equal "uploaded", grant.reload.state
    assert_nil grant.completion_attempt_token
    assert_equal :already_uploaded, StorageGrant.complete_multipart!(
      context: @context, actor: @admin, s3_key: key, multipart_upload_id: "mp-race-1"
    ) { flunk "a settled completion must not call S3" }
  ensure
    release_s3 << true if completer&.alive?
    completer&.join
    abandoner&.join
  end

  test "concurrent complete_multipart! and abandon serialize on the grant lock with exactly one winner and zero deadlocks" do
    5.times do |i|
      key = "recordings/cohort_#{@cohort.id}/20261129100000_#{@suffix}_race2_#{i}.mp4"
      @created_keys << key
      grant = StorageGrant.issue!(
        context: @context, actor: @admin, s3_key: key,
        purpose: "recording_multipart_upload", parent: @cohort,
        expires_at: 2.hours.from_now, content_type: "video/mp4", max_size: 4096,
        multipart_upload_id: "mp-race-2-#{i}"
      )

      ready = Queue.new
      go = Queue.new
      s3_complete_called = false
      outcomes = {}

      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << :t1
          go.pop
          begin
            outcomes[:complete] = StorageGrant.complete_multipart!(
              context: @context, actor: @admin, s3_key: key, multipart_upload_id: "mp-race-2-#{i}"
            ) do
              s3_complete_called = true
              sleep 0.03
              true
            end
          rescue StorageGrant::Denied => e
            outcomes[:complete] = [ e.status, e.code ]
          end
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << :t2
          go.pop
          begin
            StorageGrant.cancel!(
              context: @context, actor: @admin, s3_key: key,
              purposes: S3ObjectGrant::PURPOSES, allow_admin: true, enqueue_deletion: true
            )
            outcomes[:abandon] = :cancelled
          rescue StorageGrant::Denied => e
            outcomes[:abandon] = [ e.status, e.code ]
          end
        end
      end

      2.times { ready.pop }
      2.times { go << true }
      t1.join(5)
      t2.join(5)

      final_state = grant.reload.state
      if outcomes[:complete] == :completed
        assert_equal "uploaded", final_state
        assert s3_complete_called
        assert_equal [ :conflict, "storage_grant_in_progress" ], outcomes[:abandon]
        refute PendingS3Deletion.exists?(key: key)
      else
        assert_equal :cancelled, outcomes[:abandon]
        assert_equal "cancelled", final_state
        refute s3_complete_called, "S3 CompleteMultipartUpload must not run after cancel wins"
        assert_equal [ :conflict, "storage_grant_cancelled" ], outcomes[:complete]
        assert PendingS3Deletion.exists?(key: key, school_id: @csg.id)
      end
    end
  end

  test "concurrent publish (consume!) and abandon serialize on the grant lock with exactly one winner" do
    5.times do |i|
      key = "recordings/cohort_#{@cohort.id}/20261129100000_#{@suffix}_race3_#{i}.mp4"
      @created_keys << key
      grant = StorageGrant.issue!(
        context: @context, actor: @admin, s3_key: key,
        purpose: "recording_multipart_upload", parent: @cohort,
        expires_at: 2.hours.from_now, content_type: "video/mp4", max_size: 4096,
        multipart_upload_id: "mp-race-3-#{i}"
      )
      grant.update!(state: "uploaded")

      ready = Queue.new
      go = Queue.new
      outcomes = {}

      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << :t1
          go.pop
          begin
            S3ObjectGrant.transaction do
              StorageGrant.consume!(
                context: @context, actor: @admin, s3_key: key,
                purposes: "recording_multipart_upload", parent: @cohort
              )
            end
            outcomes[:publish] = :published
          rescue StorageGrant::Denied => e
            outcomes[:publish] = [ e.status, e.code ]
          end
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << :t2
          go.pop
          begin
            StorageGrant.cancel!(
              context: @context, actor: @admin, s3_key: key,
              purposes: S3ObjectGrant::PURPOSES, allow_admin: true, enqueue_deletion: true
            )
            outcomes[:abandon] = :cancelled
          rescue StorageGrant::Denied => e
            outcomes[:abandon] = [ e.status, e.code ]
          end
        end
      end

      2.times { ready.pop }
      2.times { go << true }
      t1.join(5)
      t2.join(5)

      final_state = grant.reload.state
      if outcomes[:publish] == :published
        assert_equal "completed", final_state
        assert_equal [ :conflict, "storage_grant_completed" ], outcomes[:abandon]
        refute PendingS3Deletion.exists?(key: key)
      else
        assert_equal :cancelled, outcomes[:abandon]
        assert_equal "cancelled", final_state
        assert_equal [ :forbidden, "storage_grant_stale" ], outcomes[:publish]
        assert PendingS3Deletion.exists?(key: key, school_id: @csg.id)
      end
    end
  end
end
