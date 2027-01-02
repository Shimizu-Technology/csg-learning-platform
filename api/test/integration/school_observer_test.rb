require "test_helper"

class SchoolObserverTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  MANIFEST = YAML.safe_load_file(Rails.root.join("config/school_boundary_manifest.yml"), aliases: true).freeze
  # Routes that authenticate another principal or bootstrap this account. These
  # are not school data routes and have their own boundary coverage.
  ACCOUNT_BOOTSTRAP = %w[api/v1/sessions#create api/v1/sessions#show api/v1/my_schools#index].freeze

  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @owner_id = ENV["PLATFORM_OWNER_USER_ID"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    @school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: "CSG", time_zone: "Pacific/Guam")
    @foreign_school = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    SchoolCommunityPolicy.create!(school: @foreign_school, version: "2026-12-01",
      privacy_url: "https://example.test/privacy", terms_url: "https://example.test/terms",
      deletion_url: "https://example.test/deletion")
    @observer = person("observer", @school, :observer)
    ObserverAcknowledgement.create!(school: @school, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @learner = person("learner", @school, :student)
    @admin = person("admin", @school, :admin)
    @headers = headers_for(@observer)
    @cohort, @mod, @lesson = curriculum_for(@school)
    @foreign_cohort, @foreign_module, @foreign_lesson = curriculum_for(@foreign_school)
    @draft = @mod.all_lessons.create!(title: "Hidden draft", lesson_type: :exercise, position: 1, release_day: 0, published: false)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Practice", body: "Do the work",
      solution: "SECRET ANSWER", submission_type: :text_submission)
    @enrollment = @cohort.enrollments.create!(user: @learner, status: :active)
    @enrollment.module_assignments.create!(curriculum_module: @mod, unlocked: true)
    @submission = Submission.create!(user: @learner, content_block: @block, enrollment: @enrollment,
      text: "My answer", grade: "A", feedback: "Well done")
    @doc = @cohort.cohort_files.create!(kind: "doc", title: "Class handout", visibility: "students", uploaded_by: @admin, ready: true)
    @cohort.cohort_files.create!(kind: "doc", title: "Internal notes", visibility: "staff_only", uploaded_by: @admin, ready: true)
    @recording = @cohort.recordings.create!(title: "Class capture", source_kind: "external", source_url: "https://example.test/capture", status: :published)
    @cohort.recordings.create!(title: "Hidden capture", source_kind: "external", source_url: "https://example.test/hidden")
    @cohort.office_hours.create!(title: "Live class", starts_at: 1.day.from_now, ends_at: 1.day.from_now + 1.hour,
      timezone: "Pacific/Guam", meeting_url: "https://example.test/secret-meeting", created_by: @admin)
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      { "sub" => token, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ClerkAuth.define_singleton_method(:verify, @verify) if @verify
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ENV["PLATFORM_OWNER_USER_ID"] = @owner_id
  end

  test "an observer needs the current acknowledgement before access and a repeat acceptance keeps one receipt and audit event" do
    observer = person("first-visit", @school, :observer)
    headers = headers_for(observer).merge("X-Request-Id" => "observer-acknowledgement-test")
    path = "/api/v1/observer_acknowledgement"
    version = ObserverAcknowledgement::VERSION
    ObserverAcknowledgement.create!(school: @school, user: observer, version: "older-version", accepted_at: 1.day.ago)

    get "/api/v1/session", headers: headers
    assert_response :ok
    assert_nil body.dig("user", "community_policy")
    status = body.fetch("user").fetch("observer_acknowledgement")
    assert_equal({ "version" => version, "accepted" => false, "accepted_at" => nil,
      "statements" => ObserverAcknowledgement::STATEMENTS }, status)

    get path, headers: headers
    assert_response :ok
    assert_equal status, body.fetch("observer_acknowledgement")
    assert_match(/no-store/, response.headers["Cache-Control"])

    get "/api/v1/cohorts/#{@cohort.id}/enrollments", headers: headers
    assert_response :forbidden
    assert_equal "observer_acknowledgement_required", body.fetch("code")
    assert_equal status, body.fetch("observer_acknowledgement")
    refute body.key?("enrollments")
    patch "/api/v1/editor_preferences", headers: headers, params: { mode: "rich" }, as: :json
    assert_response :forbidden
    assert_equal "observer_acknowledgement_required", body.fetch("code")

    receipts = ObserverAcknowledgement.where(school: @school, user: observer, version: version)
    events = SchoolAuditEvent.where(action: "observer_acknowledgement.accepted", actor_id: observer.id)
    assert_no_difference [ "receipts.count", "events.count" ] do
      [ { version: "older-version", accepted: true }, { version: version, accepted: false } ].each do |params|
        post "#{path}/accept", headers: headers, params: params, as: :json
        assert_response :unprocessable_entity
        assert_equal "observer_acknowledgement_version_mismatch", body.fetch("code")
      end
    end

    accepted_status = nil
    assert_difference [ "receipts.count", "events.count" ], 1 do
      post "#{path}/accept", headers: headers, params: { version: version, accepted: true }, as: :json
      assert_response :ok
      accepted_status = body.fetch("observer_acknowledgement")
      assert_equal true, accepted_status.fetch("accepted")
      assert_in_delta receipts.sole.accepted_at, Time.iso8601(accepted_status.fetch("accepted_at")), 0.001

      post "#{path}/accept", headers: headers, params: { version: version, accepted: true }, as: :json
      assert_response :ok
      assert_equal accepted_status, body.fetch("observer_acknowledgement")
    end
    event = events.sole
    assert_equal [ @school.id, observer.id, "user", "ObserverAcknowledgement", receipts.sole.id, "observer-acknowledgement-test" ],
      event.attributes.values_at("school_id", "actor_id", "actor_kind", "subject_type", "subject_id", "request_id")
    assert_equal({ "version" => version }, event.details)

    get "/api/v1/cohorts/#{@cohort.id}/enrollments", headers: headers
    assert_response :ok
    get "/api/v1/session", headers: headers
    assert_response :ok
    assert_equal accepted_status, body.dig("user", "observer_acknowledgement")
  end

  test "an acknowledgement applies only to its school" do
    @foreign_school.school_memberships.create!(user: @observer, role: :observer, state: :active)
    other_headers = headers_for(@observer, @foreign_school.slug)
    get "/api/v1/cohorts", headers: other_headers
    assert_response :forbidden
    assert_equal "observer_acknowledgement_required", body.fetch("code")

    post "/api/v1/observer_acknowledgement/accept", headers: other_headers,
      params: { version: ObserverAcknowledgement::VERSION, accepted: true, school_id: @school.id }, as: :json
    assert_response :ok
    assert ObserverAcknowledgement.exists?(school: @foreign_school, user: @observer, version: ObserverAcknowledgement::VERSION)
    get "/api/v1/cohorts", headers: other_headers
    assert_response :ok
    assert_equal [ @foreign_cohort.id ], body.fetch("cohorts").pluck("id")
  end

  test "learner and staff sessions keep the community policy in scoped and legacy mode" do
    [ "csg,actualize", "" ].each do |activation|
      ENV["ACTIVE_SCHOOL_SLUGS"] = activation
      [ @learner, @admin ].each do |member|
        headers = headers_for(member)
        get "/api/v1/session", headers: headers
        assert_response :ok
        assert_equal CommunityPolicy::VERSION, body.dig("user", "community_policy", "version")
        refute body.fetch("user").key?("observer_acknowledgement")

        get "/api/v1/observer_acknowledgement", headers: headers
        assert_response :not_found
        post "/api/v1/observer_acknowledgement/accept", headers: headers,
          params: { version: ObserverAcknowledgement::VERSION, accepted: true }, as: :json
        assert_response :not_found
      end
    end
  end

  test "observer can bootstrap and switch schools without global role elevation or enrollments" do
    post "/api/v1/sessions", headers: @headers
    assert_response :success
    assert_equal "observer", body.dig("user", "role")
    assert_equal false, body.dig("user", "is_staff")
    assert_empty body.fetch("enrollments")
    assert_equal "student", @observer.reload.role

    @foreign_school.school_memberships.create!(user: @observer, role: :instructor, state: :active)
    post "/api/v1/sessions", headers: headers_for(@observer, "actualize")
    assert_response :success
    assert_equal "instructor", body.dig("user", "role")
  end

  test "school picker preserves pending counts for a dual member and hides observer notifications" do
    @foreign_school.school_memberships.create!(user: @learner, role: :observer, state: :active)
    [ @school, @foreign_school ].each do |school|
      Notification.create!(school: school, user: @learner, notifiable: school, notification_type: :system, title: "Synthetic notification", path: "/dashboard")
    end
    account_headers = headers_for(@learner).except("X-School-Slug")

    post "/api/v1/sessions", headers: account_headers
    assert_response :forbidden
    assert_equal "school_selection_required", body["code"]
    choices = body.fetch("schools").index_by { |school| school.fetch("slug") }
    assert_equal [ "student", 1, 0 ], choices.fetch("csg").values_at("role", "unread_notification_count", "unread_dm_count")
    assert_equal [ "observer", 0, 0 ], choices.fetch("actualize").values_at("role", "unread_notification_count", "unread_dm_count")

    get "/api/v1/my_schools", headers: account_headers
    assert_response :success
    assert_equal choices, body.fetch("schools").index_by { |school| school.fetch("slug") }
  end

  test "dual member can manage account preferences without a school selector" do
    @foreign_school.school_memberships.create!(user: @learner, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @foreign_school, user: @learner, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    account_headers = headers_for(@learner).except("X-School-Slug")
    token = @learner.mobile_push_tokens.create!(token: "ExponentPushToken[observer-test]", platform: "ios", last_seen_at: Time.current)

    patch "/api/v1/profile", headers: account_headers, params: { handle: "observer_fixture" }, as: :json
    assert_response :success
    assert_equal "observer_fixture", @learner.reload.handle
    delete "/api/v1/mobile_push_tokens", headers: account_headers, params: { token: token.token }, as: :json
    assert_response :no_content
    refute MobilePushToken.exists?(token.id)
    patch "/api/v1/editor_preferences", headers: account_headers, params: { mode: "markdown" }, as: :json
    assert_response :success
    assert_equal "markdown", @learner.reload.editor_mode
    patch "/api/v1/nudge_preferences", headers: account_headers, params: { learner_nudges_enabled: false }, as: :json
    assert_response :success
    get "/api/v1/nudge_preferences", headers: account_headers
    assert_response :success
    assert_equal false, body["learner_nudges_enabled"]

    patch "/api/v1/editor_preferences", headers: headers_for(@learner, @foreign_school.slug), params: { mode: "rich" }, as: :json
    assert_response :forbidden
    assert_equal "observer_read_only", body["code"]
    assert_equal "markdown", @learner.reload.editor_mode
  end

  test "observer conversion refuses active enrollments and instructor assignments" do
    instructor = person("assigned-instructor", @school, :instructor)
    assignment = @cohort.cohort_instructor_assignments.create!(user: instructor)

    [ @learner, instructor ].each do |member|
      patch "/api/v1/users/#{member.id}", headers: headers_for(@admin), params: { role: "observer" }, as: :json
      assert_response :unprocessable_entity
      assert_equal "observer_role_conflict", body["code"]
    end

    assert @learner.school_memberships.sole.student?
    assert @enrollment.reload.active?
    assert instructor.school_memberships.sole.instructor?
    assert CohortInstructorAssignment.exists?(assignment.id)
  end

  test "audit history survives cohort and actor deletion" do
    cohort = Cohort.create!(name: "Retired cohort", curriculum: @cohort.curriculum, school_id: @school.id,
      start_date: Date.current)
    audit = SchoolAccessAudit.create!(school: @school, cohort: cohort, actor: @observer,
      export_kind: "grade_progress_csv", row_count: 0, request_id: "observer-deletion-test")

    assert_equal [ @observer.id, cohort.id ], audit.attributes.values_at("actor_reference_id", "cohort_reference_id")
    delete "/api/v1/cohorts/#{cohort.id}", headers: headers_for(@admin)
    assert_response :no_content
    refute Cohort.exists?(cohort.id)
    @observer.school_memberships.sole.destroy!
    @observer.destroy!
    refute User.exists?(@observer.id)
    assert_equal [ @observer.id, cohort.id, @school.id ], audit.reload.attributes.values_at("actor_id", "cohort_id", "school_id")
    assert_nil audit.actor_reference_id
    assert_nil audit.cohort_reference_id
  end

  test "observer-only account has neutral legacy sign-in denial even with a CSG membership" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    post "/api/v1/sessions", headers: @headers
    assert_response :forbidden
    assert_equal "account_not_authorized", body["code"]
    assert_equal "student", LegacyCsgMembership.role_for(@observer)
  end

  test "observer invitation requires an active school and a school admin" do
    post "/api/v1/users", headers: headers_for(@admin), params: { email: "invite@example.test", role: "observer" }, as: :json
    assert_response :accepted
    pending = User.find_by!(email: "invite@example.test").school_memberships.sole
    assert pending.observer?
    assert pending.pending?
    assert_equal "student", pending.user.role
    assert_empty pending.user.enrollments
    assert SchoolInvitation.issue(pending)
    instructor = person("instructor", @school, :instructor)
    post "/api/v1/users", headers: headers_for(instructor), params: { email: "blocked@example.test", role: "observer" }, as: :json
    assert_response :forbidden

    inactive = @foreign_school.school_memberships.build(user: @learner, role: :observer, state: :pending)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    refute inactive.valid?
    assert_raises(ArgumentError) { SchoolInvitation.issue(inactive) }
  end

  test "platform owner can invite an observer into an activated school without joining it" do
    owner = person("owner", @school, :student)
    ENV["PLATFORM_OWNER_USER_ID"] = owner.id.to_s
    path = "/api/v1/schools/#{@foreign_school.id}/observer_invitations"
    post path, headers: headers_for(owner), params: { email: "sponsor@example.test" }, as: :json
    assert_response :accepted
    assert @foreign_school.school_memberships.pending.observer.exists?(user: User.find_by!(email: "sponsor@example.test"))
    post path, headers: headers_for(@admin), params: { email: "not-invited@example.test" }, as: :json
    assert_response :forbidden
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    post path, headers: headers_for(owner), params: { email: "inactive@example.test" }, as: :json
    assert_response :not_found
  end

  test "manifest denied routes stop before mutations or delivery" do
    calls = []
    subscriber = ->(*args) do
      payload = args.last
      calls << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i)
    end
    assert_no_enqueued_jobs do
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        MANIFEST.each do |key, entry|
          next unless entry["observer"] == "deny" && %w[school_scoped cohort_gated legacy_unscoped platform_global].include?(entry["scope"])
          next if ACCOUNT_BOOTSTRAP.include?(key) || !key.start_with?("api/v1/") || key.start_with?("api/v1/agent/", "api/v1/home_base/")

          entry.fetch("routes").each do |route|
            verb, pattern = route.split(" ", 2)
            path = pattern.delete_suffix("(.:format)").gsub(/[:*][a-z_]+/, "1")
            process(verb.downcase, path, headers: @headers, as: :json)
            assert_response :forbidden, route
            assert_equal "observer_read_only", body["code"], route
          rescue StandardError => error
            flunk "#{route} raised #{error.class}: #{error.message}"
          end
        end
      end
    end
    assert_empty calls
  end

  READ_ACTIONS = %w[
    cohorts#index cohorts#accessible cohorts#show dashboard#show
    enrollments#index enrollments#show progress#student modules#show lessons#show content_blocks#video_stream
    grading_queue#index submissions#index submissions#show cohort_grading#index cohort_grading#export_csv
    staff_private_meetings#index office_hours#index cohort_files#index cohort_files#doc cohort_files#download
    recordings#index recordings#show recordings#stream_url
    attendance#observer_summary attendance#observer_learner attendance#observer_notifications
  ].map { |action| "api/v1/#{action}" }.freeze

  test "cohorts roster overview and learner progress are scoped and read only" do
    assert_equal [ @cohort.id ], read("/cohorts").fetch("cohorts").pluck("id")
    assert_equal [ @cohort.id ], read("/cohorts/accessible").fetch("cohorts").pluck("id")
    detail = read("/cohorts/#{@cohort.id}").fetch("cohort")
    assert_equal [ @lesson.id ], detail.fetch("modules").first.fetch("lessons").pluck("id")
    assert_equal({ "cohort_count" => 1, "learner_count" => 1 }, read("/dashboard"))
    roster = read("/cohorts/#{@cohort.id}/enrollments").fetch("enrollments").pluck("user")
    assert_equal [ @learner.id ], roster.pluck("id")
    refute roster.first.key?("email")
    assert_equal @learner.id, read("/enrollments/#{@enrollment.id}").dig("enrollment", "user", "id")
    @draft.content_blocks.create!(block_type: :exercise, position: 0, title: "Draft exercise", submission_type: :text_submission)
    progress = read("/progress/student/#{@learner.id}?cohort_id=#{@cohort.id}")
    assert_equal 1, progress.dig("overall", "total")
    assert_equal @mod.id, progress.dig("modules", 0, "id")
    assert_equal 100.0, progress.dig("modules", 0, "progress_percentage")
    assert_equal [ @lesson.id ], progress.dig("modules", 0, "lessons").pluck("id")
    assert_equal [ @lesson.id ], read("/modules/#{@mod.id}").dig("module", "lessons").pluck("id")
    assert_equal @lesson.id, read("/lessons/#{@lesson.id}").dig("lesson", "id")
    get "/api/v1/cohorts", headers: headers_for(@observer, @foreign_school.slug)
    assert_response :not_found
    get "/api/v1/cohorts", headers: headers_for(@observer, "missing-school")
    assert_response :not_found
    assert_equal({ "error" => "Not found" }, body)
    [ "/cohorts/#{@foreign_cohort.id}", "/modules/#{@foreign_module.id}", "/lessons/#{@foreign_lesson.id}", "/lessons/#{@draft.id}" ].each do |path|
      get "/api/v1#{path}", headers: @headers
      assert_response :not_found, path
    end
  end

  test "grading uses regular learner redaction and the same URL cannot reuse staff content" do
    path = "/api/v1/lessons/#{@lesson.id}"
    get path, headers: headers_for(@admin)
    assert_response :success
    assert_includes response.body, "SECRET ANSWER"
    get path, headers: @headers
    assert_response :success
    refute_includes response.body, "SECRET ANSWER"
    assert_match(/no-store/, response.headers["Cache-Control"])
    assert_equal [ @submission.id ], read("/grading_queue?filter=all").fetch("submissions").pluck("id")
    assert_equal [ @submission.id ], read("/submissions?cohort_id=#{@cohort.id}").fetch("submissions").pluck("id")
    assert_equal "Well done", read("/submissions/#{@submission.id}").dig("submission", "feedback")
    assert_equal [ @submission.id ], read("/cohorts/#{@cohort.id}/modules/#{@mod.id}/submissions").fetch("submissions").pluck("id")
  end

  test "observers read a Python submission's snapshot without its checks, and the lesson without its checks revision" do
    checks = [ { "id" => "total", "name" => "Adds the total", "code" => "assert SECRET_CHECK" } ]
    @block.update!(filename: "receipt.py", submission_config: { runner: { enabled: true, language: "python", checks: checks } })
    @submission.update!(runner_snapshot: PythonSubmissionSnapshot.build(filename: @block.filename, submission_config: @block.submission_config,
      text: @submission.text, loaded_checks_revision: nil))

    get "/api/v1/submissions/#{@submission.id}", headers: headers_for(@admin)
    assert_response :success
    assert_equal checks, body.dig("submission", "runner_snapshot", "checks")

    shown = read("/submissions/#{@submission.id}").dig("submission", "runner_snapshot")
    assert_equal [ "receipt.py", "pyodide-314.0.3", "not_known" ], [ shown["entry_path"], shown.dig("engine", "id"), shown["loaded_checks"] ]
    refute shown.key?("checks")
    listed = read("/submissions?cohort_id=#{@cohort.id}").fetch("submissions").find { |row| row["id"] == @submission.id }
    refute listed.fetch("runner_snapshot").key?("checks")
    refute read("/lessons/#{@lesson.id}").dig("lesson", "content_blocks").find { |block| block["id"] == @block.id }.key?("runner_checks_revision")
    [ "/submissions/#{@submission.id}", "/submissions?cohort_id=#{@cohort.id}", "/lessons/#{@lesson.id}",
      "/grading_queue?filter=all", "/cohorts/#{@cohort.id}/modules/#{@mod.id}/submissions" ].each do |path|
      read(path)
      refute_includes response.body, "SECRET_CHECK", path
    end
  end

  test "communication audiences exclude observer and meetings have no join links" do
    scope = SchoolContext.resolve(user: @observer, selector: @school.slug)
    refute scope.staff?
    refute SchoolRecipients.school_wide(school: @school, all_members: true).exists?(@observer.id)
    refute SchoolRecipients.eligible?(user: @observer, school: @school)
    refute SchoolRecipients.internal(users: [ @observer ], school: @school).exists?
    assert_empty PresenceBroadcastService.streams_for(@observer, context: scope)
    assert_equal [ @cohort.id ], read("/staff/private_meetings").fetch("cohorts").pluck("id")
    office_hours = read("/cohorts/#{@cohort.id}/office_hours")
    assert_equal [ "Live class" ], office_hours.fetch("office_hours").pluck("title")
    refute_includes office_hours.to_json, "secret-meeting"
    refute_includes office_hours.to_json, "meeting_url"
  end

  test "an existing DM is no longer visible or writable after a participant becomes an observer" do
    former_student = person("former-student", @school, :student)
    @cohort.enrollments.create!(user: former_student)
    workspace = Workspace.create!(name: "Observer cohort workspace", slug: "observer-cohort-#{@cohort.id}",
      workspace_type: :cohort, cohort: @cohort, school_id: @school.id)
    admin_context = SchoolContext.resolve(user: @admin, selector: @school.slug)
    conversation = DirectConversation.find_or_create_for!(workspace: workspace, users: [ @admin, former_student ], context: admin_context)
    assert_includes workspace.messageable_users_for(@admin, context: admin_context).reorder(nil).pluck(:id), former_student.id
    former_student.school_memberships.sole.update!(role: :observer)
    refute_includes workspace.messageable_users_for(@admin, context: admin_context).reorder(nil).pluck(:id), former_student.id
    refute DirectConversation.visible_for(@admin, context: admin_context).exists?(conversation.id)
    refute conversation.visible_to?(@admin, context: admin_context)
    refute conversation.can_post?(@admin, context: admin_context)
    assert_raises(ActiveRecord::RecordNotFound) do
      DirectConversation.find_or_create_for!(workspace: workspace, users: [ @admin, former_student ], context: admin_context)
    end
    announcement = Announcement.new(title: "Test", body: "No delivery", audience: :global, school_id: @school.id, author: @admin)
    refute announcement.recipients(context: admin_context).exists?(former_student.id)
  end

  test "published class files and recordings are visible and signed downloads are audited" do
    assert_equal [ @doc.id ], read("/cohorts/#{@cohort.id}/files").fetch("class_files").pluck("id")
    assert_equal @doc.id, read("/cohorts/#{@cohort.id}/files/#{@doc.id}/doc").dig("file", "id")
    assert_equal [ @recording.id ], read("/cohorts/#{@cohort.id}/recordings").fetch("recordings").pluck("id")
    assert_equal @recording.id, read("/cohorts/#{@cohort.id}/recordings/#{@recording.id}").dig("recording", "id")

    file = @cohort.cohort_files.create!(title: "Handout", filename: "handout.pdf", content_type: "application/pdf",
      s3_key: "cohort_files/cohort_#{@cohort.id}/shared/#{SecureRandom.uuid}/handout.pdf",
      file_size: 10, uploaded_by: @admin, ready: true, visibility: "students",
      upload_key: "mock-stage/handout.pdf", upload_expires_at: 1.hour.from_now)
    recording = @cohort.recordings.create!(title: "Uploaded class", source_kind: "uploaded", content_type: "video/mp4", file_size: 10,
      s3_key: "recordings/cohort_#{@cohort.id}/#{Time.current.utc.strftime("%Y%m%d%H%M%S")}_#{SecureRandom.hex(4)}_video.mp4", status: :published)
    video_key = "content_videos/#{SecureRandom.uuid}/lesson.mp4"
    @block.update_columns(s3_video_key: video_key)
    with_fake_storage do
      assert_difference("SchoolAccessAudit.count", 3) do
        assert read("/cohorts/#{@cohort.id}/files/#{file.id}/download").fetch("url")
        assert read("/cohorts/#{@cohort.id}/recordings/#{recording.id}/stream_url").fetch("stream_url")
        assert read("/content_blocks/#{@block.id}/video_stream?cohort_id=#{@cohort.id}").fetch("stream_url")
      end
    end
    audits = SchoolAccessAudit.order(:id)
    assert_equal %w[class_file_download recording_stream lesson_video_stream], audits.pluck(:export_kind)
    assert_equal [ 1, 1, 1 ], audits.pluck(:row_count)
    assert_equal [ @observer.id ], audits.reorder(nil).distinct.pluck(:actor_id)
    assert_equal [ @school.id ], audits.reorder(nil).distinct.pluck(:school_id)
    assert_equal [ @cohort.id ], audits.reorder(nil).distinct.pluck(:cohort_id)
    assert audits.all? { |audit| audit.request_id.present? && audit.created_at.present? }
  end

  test "observer video streams select the requested version and reject unknown versions before signing" do
    original_key = "content_videos/#{SecureRandom.uuid}/lesson.mp4"
    first_key = "content_videos/#{SecureRandom.uuid}/first.mp4"
    second_key = "content_videos/#{SecureRandom.uuid}/second.mp4"
    @block.update_columns(s3_video_key: original_key, metadata: {
      "video_versions" => [
        { "id" => "first", "s3_video_key" => first_key },
        { "id" => "second", "s3_video_key" => second_key }
      ]
    })
    assert_no_difference("S3ObjectGrant.count") do
      post "/api/v1/content_blocks/#{@block.id}/video_presign",
        params: { filename: "observer.mp4" }, headers: @headers, as: :json
      assert_response :forbidden
    end
    path = "/content_blocks/#{@block.id}/video_stream?cohort_id=#{@cohort.id}"
    with_fake_storage do |signed_keys|
      read(path)
      read("#{path}&version_id=second")
      assert_no_difference("SchoolAccessAudit.count") do
        get "/api/v1#{path}&version_id=unknown", headers: @headers
        assert_response :not_found
      end
      assert_equal [ first_key, second_key ], signed_keys
    end
  end

  test "grade progress CSV audits data rows before sending" do
    setting = SchoolSetting.find_or_create_by!(id: 1) { |row| row.school_id = @school.id }
    setting.update!(features: setting.features.merge("grade_progress_csv" => true))
    @cohort.update!(settings: @cohort.settings.merge("features" => { "grade_progress_csv" => true }))
    assert_difference("SchoolAccessAudit.count", 1) do
      get "/api/v1/cohorts/#{@cohort.id}/grade_progress.csv", headers: @headers
      assert_response :success
    end
    audit = SchoolAccessAudit.last
    assert_equal "grade_progress_csv", audit.export_kind
    assert_equal response.body.lines.length - 2, audit.row_count
    assert_match(/Total rows: #{audit.row_count}/, response.body)
    assert_raises(ActiveRecord::ReadOnlyRecord) { audit.destroy! }
  end

  test "cohort CSV opt in cannot override a disabled school switch for observers" do
    setting = SchoolSetting.find_or_create_by!(id: 1) { |row| row.school_id = @school.id }
    setting.update!(features: setting.features.merge("grade_progress_csv" => false))
    @cohort.update!(settings: @cohort.settings.merge("features" => { "grade_progress_csv" => true }))

    assert_no_difference("SchoolAccessAudit.count") do
      get "/api/v1/cohorts/#{@cohort.id}/grade_progress.csv", headers: @headers
      assert_response :forbidden
      assert_equal "feature_disabled", body["code"]
    end
  end

  private

  def headers_for(user, slug = @school.slug)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => slug }
  end

  def person(name, school, role)
    user = User.create!(email: "#{name}@observer.example.test", clerk_id: "observer-test-#{name}")
    user.clerk_identities.find_or_create_by!(issuer: "https://test.clerk.invalid", clerk_user_id: user.clerk_id)
    school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def curriculum_for(school)
    curriculum = Curriculum.create!(name: "#{school.name} Curriculum", school_id: school.id)
    mod = curriculum.modules.create!(name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = mod.all_lessons.create!(title: "First lesson", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    cohort = Cohort.create!(name: "#{school.name} Cohort", school_id: school.id, curriculum: curriculum, start_date: Date.current - 7, status: :active)
    [ cohort, mod, lesson ]
  end

  def with_fake_storage
    configured = S3Service.method(:configured?)
    presign = S3Service.method(:generate_presigned_url)
    S3Service.define_singleton_method(:configured?) { true }
    signed_keys = []
    S3Service.define_singleton_method(:generate_presigned_url) do |key, **|
      signed_keys << key
      "https://example.test/mock-download"
    end
    yield signed_keys
  ensure
    S3Service.define_singleton_method(:configured?, configured)
    S3Service.define_singleton_method(:generate_presigned_url, presign)
  end

  def read(path)
    get "/api/v1#{path}", headers: @headers
    assert_response :success, path
    body
  end

  def body = response.parsed_body
end
