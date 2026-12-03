require "test_helper"
require "minitest/mock"

class LearnerWorkExportsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  PATH = "/api/v1/learner_work_export".freeze
  SIGNED_URL = "https://storage.example.test/my-work.zip?signature=fixture".freeze

  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Etc/UTC")
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"

    @learner = create_user("export-learner")
    @peer = create_user("export-peer")
    [ @csg, @actualize ].each { |school| school.school_memberships.create!(user: @learner, role: :student, state: :active) }
    @csg.school_memberships.create!(user: @peer, role: :student, state: :active)
    @enrollment, @module, @lesson, @block = course(@csg)
    @foreign, _, _, @foreign_block = course(@actualize)
    @peer_enrollment = enroll(@enrollment.cohort, @module, @peer)
    @archives = {}
    @uploads = {}
    @signed = []
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "queues once and authorizes signatures by verified learner and selected school" do
    with_storage do
      assert_enqueued_jobs 1, only: LearnerWorkExportJob do
        post PATH, params: { user_id: @peer.id, school_id: @actualize.id }, headers: auth
        assert_response :accepted
        post PATH, headers: auth
        assert_response :accepted
      end
      get PATH, headers: auth
      assert_equal({ "download_url" => nil, "pending" => true }, response.parsed_body)
      get "/api/v1/notifications", headers: auth
      refute_includes response.body, "Preparing your work archive"

      perform_enqueued_jobs(only: LearnerWorkExportJob)
      get PATH, headers: auth
      assert_response :ok
      assert_equal SIGNED_URL, response.parsed_body.fetch("download_url")
      assert_equal "no-store", response.headers["Cache-Control"]
      assert_equal 300, @signed.sole.last

      get PATH, headers: auth(@peer), params: { user_id: @learner.id }
      assert_response :ok
      assert_nil response.parsed_body.fetch("download_url")
      get PATH, headers: auth(@learner, "actualize"), params: { school_id: @csg.id }
      assert_response :ok
      assert_nil response.parsed_body.fetch("download_url")
      get PATH, headers: auth(@peer, "actualize")
      assert_response :forbidden
      assert_equal 1, @signed.size

      travel 25.hours do
        get PATH, headers: auth
        assert_response :ok
        assert_nil response.parsed_body.fetch("download_url")
        assert_equal 1, @signed.size
      end
    end
  end

  test "job exports only learner work, visible grades, rubric ratings and progression with a safe upload path" do
    rubric = @enrollment.cohort.curriculum.rubrics.create!(title: "Review",
      rubric_criteria_attributes: [ { title: "Clarity", description: "Staff solution recipe", position: 0 } ])
    @block.update!(rubric: rubric, solution: "Instructor answer key")
    attempt = submit(@enrollment, @block, "puts :own_code", grade: :A, rubric_id: rubric.id, feedback: "Good approach", notes: "My submission summary",
      repo_url: "https://github.com/example/own?token=SecretQuery", live_url: "https://user:SecretUserinfo@example.test")
    attempt.submission_criterion_results.create!(rubric_criterion: rubric.rubric_criteria.sole, rubric_id: rubric.id, rating: :meets, feedback: "Clear names")
    submit(@peer_enrollment, @block, "Sibling learner text")
    submit(@foreign, @foreign_block, "Cross-school text")
    draft = @module.all_lessons.create!(title: "Hidden draft", lesson_type: :exercise, position: 1, release_day: 0, published: false)
    submit(@enrollment, draft.content_blocks.create!(block_type: :exercise, position: 0), "Hidden draft work")
    upload = add_upload(@enrollment, "example.pdf", "My PDF")
    add_upload(@peer_enrollment, "other.pdf", "Peer PDF")

    with_storage do
      perform_enqueued_jobs(only: LearnerWorkExportJob) { post PATH, headers: auth }
      assert_response :accepted
      manifest, entries = archive_entries
      course = manifest.fetch("courses").sole
      snapshot = course.fetch("submissions").sole
      assert_equal "puts :own_code", snapshot.fetch("text")
      assert_equal "A", snapshot.fetch("grade")
      assert_equal "Good approach", snapshot.fetch("feedback")
      assert_equal "My submission summary", snapshot.fetch("notes")
      assert_equal({ "repository" => "https://github.com/example/own" }, snapshot.fetch("links"))
      assert_equal [ { "criterion" => "Clarity", "rating" => "meets", "feedback" => "Clear names" } ], snapshot.fetch("rubric_results")
      assert course.fetch("modules").sole.fetch("lessons").sole.fetch("completed")
      assert_equal "My PDF", entries.fetch("uploads/#{upload.id}/example.pdf")
      assert_includes entries.fetch("completion.csv"), @lesson.title
      assert_equal 3, entries.size
      %w[Instructor Internal Sibling Cross-school Hidden recipe Actualize SecretQuery SecretUserinfo].each do |secret|
        refute_includes entries.values.join, secret
      end

      get "/api/v1/notifications", headers: auth
      assert_response :ok
      assert_includes response.body, "[#{SchoolBranding.for_school(@csg).short_name}] Your work archive is ready"
      assert_includes response.body, "/profile#download-my-work"
      refute_includes response.body, "work_export="
      refute_includes response.body, "signature"
    end
  end

  test "background ZIP creation and S3 I/O do not check out a database connection" do
    add_upload(@enrollment, "example.pdf", "My PDF")
    pool = ApplicationRecord.connection_pool
    checked = []
    original_open = Zip::OutputStream.method(:open)
    verify_checkout = ->(stage) { checked << [ stage, !!pool.active_connection? ] }
    open_zip = ->(path, &block) { verify_checkout.call(:zip); original_open.call(path, &block) }
    Zip::OutputStream.define_singleton_method(:open, open_zip)

    with_storage(on_io: verify_checkout) do
      post PATH, headers: auth
      args = enqueued_jobs.find { |job| job[:job] == LearnerWorkExportJob }.fetch(:args)
      Thread.new do
        Rails.application.executor.wrap { LearnerWorkExportJob.perform_now(*args) }
      end.value
    end

    assert_equal [ [ :zip, false ], [ :read, false ], [ :write, false ] ], checked
  ensure
    Zip::OutputStream.define_singleton_method(:open, original_open)
  end

  test "exports learner-uploaded file versions and excludes versions written by staff" do
    upload = add_upload(@enrollment, "example.pdf", "My PDF")
    attributes = upload.attributes.symbolize_keys.slice(:filename, :content_type, :file_size, :s3_key, :upload_key, :upload_expires_at)
    upload.versions.create!(**attributes, version_number: 1, uploaded_by: @learner, ready: true)
    instructor = create_user("export-instructor")
    @csg.school_memberships.create!(user: instructor, role: :instructor, state: :active)
    staff_key = "cohort_files/cohort_#{@enrollment.cohort_id}/student_#{@learner.id}/#{SecureRandom.uuid}/staff.pdf"
    upload.versions.create!(**attributes.merge(s3_key: staff_key), version_number: 2, uploaded_by: instructor, ready: true)
    upload.update!(version_number: 2, s3_key: staff_key)

    with_storage do
      perform_enqueued_jobs(only: LearnerWorkExportJob) { post PATH, headers: auth }
      assert_response :accepted
      _, entries = archive_entries
      assert_equal [ "uploads/#{upload.id}/version-1/example.pdf" ], entries.keys.grep(%r{\Auploads/})
      assert_equal "My PDF", entries.fetch("uploads/#{upload.id}/version-1/example.pdf")
    end
  end

  test "expired access is read only for export within the window, and cut off at the boundary" do
    @enrollment.update!(status: :completed, access_expires_at: 13.days.ago)
    submit(@enrollment, @block, "Course history")
    with_storage do
      perform_enqueued_jobs(only: LearnerWorkExportJob) { post PATH, headers: auth }
      assert_response :accepted
      @enrollment.update!(access_expires_at: 14.days.ago + 45.seconds)
      get PATH, headers: auth
      assert_response :ok
      assert_operator @signed.sole.last, :<=, 45
      @enrollment.update!(access_expires_at: 14.days.ago)
      get PATH, headers: auth
      assert_response :forbidden
      post PATH, headers: auth
      assert_response :forbidden
    end
  end

  test "selected school picks its own export window" do
    SchoolSetting.find_or_create_by!(id: 1).update!(school_id: @csg.id, features: { "learner_work_export_window_days" => 14 })
    SchoolSetting.create!(id: 502, school_id: @actualize.id, features: { "learner_work_export_window_days" => 0 })
    [ @enrollment, @foreign ].each { |enrollment| enrollment.update!(access_expires_at: 1.day.ago) }

    with_storage do
      post PATH, headers: auth
      assert_response :accepted
      post PATH, headers: auth(@learner, "actualize")
      assert_response :forbidden
    end
  end

  test "an observer cannot request or download and receives no ready notice after a role change" do
    membership = @csg.school_memberships.find_by!(user: @learner)
    on_io = ->(stage) { membership.update!(role: :observer) if stage == :write }

    with_storage(on_io: on_io) do
      perform_enqueued_jobs(only: LearnerWorkExportJob) { post PATH, headers: auth }
      assert_response :accepted
      assert_equal LearnerWorkExport::CANCELLED_PATH, @learner.notifications.system.sole.path
      ObserverAcknowledgement.create!(school: @csg, user: @learner, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
      get PATH, headers: auth
      assert_response :forbidden
      assert_equal "observer_read_only", response.parsed_body.fetch("code")
      post PATH, headers: auth
      assert_response :forbidden
      assert_equal "observer_read_only", response.parsed_body.fetch("code")
      assert_empty @signed
    end
  end

  test "export limit is per authenticated user across schools" do
    with_storage do
      post PATH, headers: auth
      assert_response :accepted
      post PATH, headers: auth(@learner, "actualize")
      assert_response :accepted
      post PATH, headers: auth
      assert_response :too_many_requests
      assert_equal "3600", response.headers["Retry-After"]
      post PATH, headers: auth(@peer)
      assert_response :accepted
    end
  end

  test "flag-off compatibility still excludes the other school's records and notices" do
    with_storage do
      perform_enqueued_jobs(only: LearnerWorkExportJob) { post PATH, headers: auth(@learner, "actualize") }
      @archives.clear
      ENV["ACTIVE_SCHOOL_SLUGS"] = ""
      get "/api/v1/notifications", headers: auth(@learner, nil)
      assert_response :ok
      refute_includes response.body, "Your work archive is ready"
      perform_enqueued_jobs(only: LearnerWorkExportJob) { post PATH, headers: auth(@learner, nil) }
      assert_response :accepted
      manifest, = archive_entries
      assert_equal [ @enrollment.cohort.name ], manifest.fetch("courses").pluck("name")
    end
  end

  test "tick recovers an interrupted queue and a dropped enrollment does not produce an archive" do
    with_storage do
      post PATH, headers: auth
      @enrollment.update!(status: :dropped)
      travel 16.minutes do
        LearnerWorkExport.recover!(now: Time.current)
        assert_empty @archives
        assert_match(/could not be prepared/, @learner.notifications.system.sole.title)
      end
    end
  end

  test "revoked school access clears an unclaimed request without a notification" do
    with_storage do
      post PATH, headers: auth
      @csg.school_memberships.find_by!(user: @learner).update!(state: :revoked)
      perform_enqueued_jobs(only: LearnerWorkExportJob)
      assert_empty @archives
      assert_equal LearnerWorkExport::CANCELLED_PATH, @learner.notifications.system.sole.path
      get "/api/v1/notifications", headers: auth(@learner, "actualize")
      refute_includes response.body, LearnerWorkExport::FAILED_TITLE
    end
  end

  test "an unexpected archive error allows a new request" do
    with_storage(upload_error: IOError.new("Local IO detail")) do
      perform_enqueued_jobs(only: LearnerWorkExportJob) { post PATH, headers: auth }
      assert_empty @archives
      notice = @learner.notifications.system.sole
      assert_match(/could not be prepared/, notice.title)
      refute_includes notice.body, "Local IO detail"
      assert_enqueued_jobs 1, only: LearnerWorkExportJob do
        post PATH, headers: auth
        assert_response :accepted
      end
    end
  end

  test "recovery processes at most one old request per tick" do
    with_storage do
      post PATH, headers: auth
      post PATH, headers: auth(@peer)
      travel 16.minutes do
        LearnerWorkExport.recover!(now: Time.current)
        assert_equal 1, @archives.size
        assert_equal 1, Notification.system.where("path LIKE ?", "#{LearnerWorkExport::PENDING_PREFIX}%").count
      end
    end
  end

  test "a real export interrupted by the recovery deadline fails without failing the tick" do
    reached_upload = false
    on_io = ->(stage) do
      if stage == :write
        reached_upload = true
        Queue.new.pop
      end
    end
    with_storage(on_io: on_io) do
      post PATH, headers: auth
      travel 16.minutes
      pruned = false
      LearnerWorkExport.stub(:prune!, ->(now:) { pruned = true }) do
        assert_nil LearnerWorkExport.maintain!(now: Time.current, max_duration: 1)
      end
      assert reached_upload
      assert pruned
      notice = @learner.notifications.system.sole
      assert_equal LearnerWorkExport::PROFILE_PATH, notice.path
      assert_includes notice.title, LearnerWorkExport::FAILED_TITLE
      assert_equal LearnerWorkExport::FAILED_BODY, notice.body
      assert_nil notice.read_at
      assert_empty @archives
      get PATH, headers: auth
      assert_equal false, response.parsed_body.fetch("pending")

      assert_enqueued_jobs 1, only: LearnerWorkExportJob do
        post PATH, headers: auth
        assert_response :accepted
      end
    end
  end

  test "pruning still runs when recovery raises" do
    now = Time.current
    prune_called = false
    LearnerWorkExport.stub(:recover!, ->(**) { raise IOError }) do
      LearnerWorkExport.stub(:prune!, ->(now:) { prune_called = now }) do
        assert_raises(IOError) { LearnerWorkExport.maintain!(now: now) }
      end
    end
    assert_equal now, prune_called
  end

  test "access-ending reminders link to export for Actualize only" do
    now = Time.utc(2026, 12, 7, 12)
    @actualize.update!(name: "Actualize Academy", short_name: "AC")
    [ @enrollment, @foreign ].each { |enrollment| enrollment.update!(access_expires_at: now + 24.hours) }
    actualize = LearnerNudges.new.send(:access_ending, @foreign, now).sole
    assert_equal "Your Actualize Academy access on Hafa Class ends tomorrow", actualize.title
    assert_equal LearnerWorkExport::PROFILE_PATH, actualize.path
    assert_equal "Download your work from Profile before access ends.", actualize.body

    brand = SchoolBranding.for_school(@actualize)
    html = NotificationEmailService.send(:learner_nudge_html, user: @learner, cohort: @foreign.cohort,
      title: actualize.title, body: actualize.body, path: actualize.path, essential: true, school_brand: brand)
    assert_includes html, "/profile?school_slug=actualize#download-my-work"
    assert_includes html, ">Download my work</a>"
  end

  test "CSG access-ending copy and destinations match legacy with school activation on and off" do
    now = Time.utc(2026, 12, 7, 12)
    @enrollment.update!(access_expires_at: now + 24.hours)
    [ "csg,actualize", "" ].each do |slugs|
      ENV["ACTIVE_SCHOOL_SLUGS"] = slugs
      csg = LearnerNudges.new.send(:access_ending, @enrollment, now).sole
      assert_equal "Your access to #{@enrollment.cohort.name} ends tomorrow", csg.title
      assert_equal "After that you can't open its lessons or hand in work. Finish what you're working on and save anything you want to keep.", csg.body
      assert_equal "/cohorts/#{@enrollment.cohort_id}", csg.path

      brand = SchoolBranding.for_notification(@learner, @csg.id)
      html = NotificationEmailService.send(:learner_nudge_html, user: @learner, cohort: @enrollment.cohort,
        title: csg.title, body: csg.body, path: csg.path, essential: true, school_brand: brand)
      assert_includes html, ">Open Learn</a>"
      assert_includes html, "#{csg.path}#{"?school_slug=csg" if slugs.present?}\""
      refute_includes html, "#download-my-work"
    end
  end

  private

  def create_user(name)
    User.create!(email: "#{name}@example.test", clerk_id: name, role: :student)
  end

  def auth(user = @learner, slug = "csg")
    headers = { "Authorization" => "Bearer #{user.clerk_id}" }
    headers["X-School-Slug"] = slug if slug
    headers
  end

  def course(school)
    curriculum = Curriculum.create!(school_id: school.id, name: "#{school.name} Curriculum", status: :active)
    cohort = Cohort.create!(curriculum: curriculum, name: "#{school.name} Course", school_id: school.id, start_date: 30.days.ago.to_date, status: :active)
    mod = curriculum.modules.create!(name: "First module", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = mod.all_lessons.create!(title: "First exercise", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Print a greeting", submission_type: :text_submission)
    [ enroll(cohort, mod, @learner), mod, lesson, block ]
  end

  def enroll(cohort, mod, user)
    enrollment = cohort.enrollments.create!(user: user, status: :active)
    enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
    enrollment
  end

  def submit(enrollment, block, text, **attributes)
    enrollment.submissions.create!(user: enrollment.user, content_block: block, text: text, **attributes)
  end

  def add_upload(enrollment, filename, bytes)
    user = enrollment.user
    key = "cohort_files/cohort_#{enrollment.cohort_id}/student_#{user.id}/#{SecureRandom.uuid}/#{filename}"
    @uploads[key] = bytes
    enrollment.cohort.cohort_files.create!(student: user, uploaded_by: user, title: filename,
      filename: filename, content_type: "application/pdf", file_size: bytes.bytesize, s3_key: key, upload_key: "cohort_file_uploads/#{SecureRandom.uuid}",
      upload_expires_at: 1.hour.from_now, ready: true)
  end

  def archive_entries
    entries = nil
    Zip::File.open_buffer(@archives.values.sole.fetch(:bytes)) do |zip|
      entries = zip.to_h { |entry| [ entry.name, entry.get_input_stream.read ] }
    end
    [ JSON.parse(entries.fetch("manifest.json")), entries ]
  end

  def with_storage(upload_error: nil, on_io: ->(_stage) { }, &block)
    upload = ->(key, io, fingerprint:) do
      on_io.call(:write)
      raise upload_error if upload_error

      @archives[key] = { bytes: io.read, metadata: { "enrollments" => fingerprint } }
    end
    presign = ->(key, expires_in:, **) { @signed << [ key, expires_in ]; SIGNED_URL }
    uploads = @uploads
    original_stream = S3Service.method(:stream_object)
    S3Service.define_singleton_method(:stream_object) { |key, &emit| on_io.call(:read); emit.call(uploads.fetch(key)); true }
    without_real_storage = {
      configured?: true,
      put_learner_work_archive: upload,
      object_metadata: ->(key) { @archives[key] },
      generate_presigned_url: presign
    }
    wrapped = without_real_storage.reduce(block) { |inner, (method, replacement)| ->(*) { S3Service.stub(method, replacement, &inner) } }
    wrapped.call
  ensure
    S3Service.define_singleton_method(:stream_object, original_stream)
  end
end
