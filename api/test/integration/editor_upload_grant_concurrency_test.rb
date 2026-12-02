require "test_helper"

class EditorUploadGrantConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  test "concurrent completion requests verify the same editor upload only once" do
    activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    verify = ClerkAuth.method(:verify)
    metadata = S3Service.method(:object_metadata)
    key_lock = S3ObjectCleanup.method(:with_key_lock)
    before_lock = Queue.new
    entered = Queue.new
    release = Queue.new
    checks = Queue.new
    token = "editor-upload-race-#{SecureRandom.hex(8)}"
    school = School.csg
    unless school
      created_school = School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "Pacific/Guam")
      school = created_school
    end
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    actor = User.create!(clerk_id: token, email: "#{token}@example.test", role: :admin)
    membership = school.school_memberships.create!(user: actor, role: :admin, state: :active)
    curriculum = Curriculum.create!(name: token, school_id: school.id)
    mod = curriculum.modules.create!(name: "Upload race", position: 0, schedule_days: "daily")
    lesson = mod.all_lessons.create!(title: "Upload race", position: 0, release_day: 0)
    context = SchoolContext.from_membership(membership)
    key = "content_videos/#{SecureRandom.uuid}/clip.mp4"
    grant = StorageGrant.issue!(context: context, actor: actor, s3_key: key, purpose: "lesson_video_new",
      parent: lesson, expires_at: 1.hour.from_now, content_type: "video/mp4", max_size: 2048)

    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => token, "email" => actor.email, "iss" => "https://test.clerk.invalid" } }
    S3Service.define_singleton_method(:object_metadata) do |_key|
      checks << true
      entered << true
      release.pop(timeout: 5)
      { content_type: "video/mp4", content_length: 1024 }
    end

    S3ObjectCleanup.define_singleton_method(:with_key_lock) do |object_key, &action|
      before_lock << true if object_key == key
      key_lock.call(object_key, &action)
    end

    complete = lambda do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        session = open_session
        session.post "/api/v1/video_upload_complete", params: { s3_key: key }, as: :json,
          headers: { "Authorization" => "Bearer #{token}", "X-School-Slug" => "csg" }
        session.response.status
      end
    end

    first = Thread.new(&complete)
    assert entered.pop(timeout: 5), "first completion did not start verifying the object"
    assert before_lock.pop(timeout: 5)
    second = Thread.new(&complete)
    assert before_lock.pop(timeout: 5), "second completion did not contend for the same key"
    release << true
    assert_equal [ 204, 204 ], [ first.value, second.value ]
    assert_equal 1, checks.size
    assert grant.reload.uploaded?
    assert_operator grant.attach_until, :>, grant.expires_at
  ensure
    release&.push(true)
    finish_test_threads(first, second)
    ENV["ACTIVE_SCHOOL_SLUGS"] = activation
    ClerkAuth.define_singleton_method(:verify, verify) if verify
    S3Service.define_singleton_method(:object_metadata, metadata) if metadata
    S3ObjectCleanup.define_singleton_method(:with_key_lock, key_lock) if key_lock
    grant&.destroy!
    curriculum&.destroy!
    SchoolAuditEvent.where(subject_type: "SchoolMembership", subject_id: membership.id).delete_all if membership
    SchoolMembership.where(id: membership&.id).delete_all
    delete_test_users(actor)
    if created_school
      # Audit rows reference the school, so a leftover row would keep this CSG row alive for later tests.
      SchoolAuditEvent.where(school_id: created_school.id).delete_all
      School.where(id: created_school.id).delete_all
    end
  end
end
