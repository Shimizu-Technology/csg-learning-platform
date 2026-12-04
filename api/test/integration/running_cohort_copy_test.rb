require "test_helper"
require "minitest/mock"

class RunningCohortCopyTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @previous_activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @previous_verifier = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "copy-school", name: "Copy School", time_zone: "America/Chicago")
    @other = School.create!(slug: "other-copy-school", name: "Other Copy School", time_zone: "Pacific/Auckland")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ School.csg.slug, @school.slug, @other.slug ].join(",")
    @settings = SchoolSetting.create!(school_id: @school.id, features: { "class_templates" => true, "learner_nudges" => true })
    SchoolSetting.create!(school_id: @other.id, features: { "class_templates" => true })
    @admin = member("admin", :admin)
    @other.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @old_staff = member("former", :instructor)
    @new_staff = member("current", :instructor)
    @student = member("learner", :student)
    @pending_staff = member("pending", :instructor, state: :pending)
    @curriculum = Curriculum.create!(name: "Copy Curriculum", school_id: @school.id)
    @source = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Running Cohort",
      start_date: "2027-02-22", end_date: "2027-04-25", status: :active,
      public_image_url: "https://source.example.test/banner", stripe_price_id: "price_source",
      settings: { "attendance_absence_threshold" => 4, "attendance_lates_per_absence" => 2,
        "features" => { "learner_nudges" => true, "office_hours" => false },
        "class_resources" => [ { "title" => "Source", "url" => "https://source.example.test/resource" } ] })
    @input = { name: "Copied draft", start_date: "2027-03-15", end_date: "2027-04-30",
      staff_ids: [ @new_staff.id, @admin.id ], staff_confirmed: true, client_request_id: "running-copy-1" }
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_activation
    ClerkAuth.define_singleton_method(:verify, @previous_verifier)
  end

  test "copies allowlisted setup into fresh conversations and staff-only sessions without sending" do
    source_workspace = create_workspace
    source_workspace.channels.find_by!(name: "Class discussion").update!(
      name: "Class discussion https://source.example.test/chat", description: "Discussion https://source.example.test/join"
    )
    live = add_event(event_kind: :live_class, title: "Live workshop")
    add_event(event_kind: :office_hours, title: "Drop-in support")
    add_event(event_kind: :live_class, title: "Archived session", active: false)
    @source.cohort_setup_session_drafts.create!(school: @school, created_by: @old_staff, activated_event: live,
      event_kind: "live_class", recurrence: "weekly", title: live.title, starts_at: live.starts_at, ends_at: live.ends_at,
      description: "Practice with https://source.example.test/session")
    @source.cohort_instructor_assignments.create!(user: @old_staff, can_edit_lessons: true, edit_granted_by: @admin, edit_granted_at: Time.current)
    @source.update!(support_instructor: @old_staff)
    enrollment = @source.enrollments.create!(user: @student, invited_at: Time.current, access_expires_at: 3.months.from_now)
    seed_private_activity(source_workspace, live, enrollment)
    source_attributes = @source.reload.attributes

    unchanged = %w[User SchoolMembership ActivityEvent Enrollment CoursePurchase Submission SubmissionGradeSuggestion SchoolAccessAudit
      AttendanceRecord OfficeHour PrivateMeetingConfig PrivateMeetingSlot PrivateMeetingBooking PrivateMeetingBookingEvent
      CalendarSubscription AgentPostingToken WorkspaceMembership Message DirectConversation Announcement Notification
      ScheduledNotificationAttempt SchoolMailDelivery ResendMailEvent SubmissionGradeNotificationIntent SchoolSendHold].map { |model| "#{model}.count" }
    travel_to Time.utc(2027, 3, 1, 18) do
      Resend::Emails.stub(:send, ->(*) { flunk "Copy attempted to send email" }) do
        assert_no_enqueued_jobs do
          assert_no_difference unchanged do
            assert_difference [ "Cohort.count", "Workspace.count", "AuthoringClone.count" ], 1 do
              assert_difference [ "Channel.count", "CohortSetupSessionDraft.count" ], 2 do
                copy
                assert_response :created
                validate_copy_request!
              end
            end
          end
        end
      end
    end

    body = response.parsed_body.fetch("clone")
    draft = Cohort.find(body.fetch("id"))
    assert_equal 0, body.fetch("enrolled_count")
    assert_equal [ @school.id, @curriculum.id, "upcoming", false ], [ draft.school_id, draft.curriculum_id, draft.status, draft.public_checkout_enabled? ]
    assert_equal [ Date.new(2027, 3, 15), Date.new(2027, 4, 30) ], [ draft.start_date, draft.end_date ]
    assert_empty draft.enrollments
    assert_equal [ @new_staff.id ], draft.instructors.ids
    assert_nil draft.support_instructor_id
    assert_not draft.cohort_instructor_assignments.sole.can_edit_lessons?
    assert_nil draft.public_image_url
    assert_nil draft.stripe_price_id
    assert_not_equal source_workspace.id, draft.workspace.id
    assert_empty draft.workspace.channels.joins(:messages)
    assert_empty draft.workspace.workspace_memberships
    assert_equal [ [ "Class discussion", "cohort" ], [ "Staff coordination", "staff_only" ] ],
      draft.workspace.channels.ordered.pluck(:name, :visibility)
    assert_equal "Discussion", draft.workspace.channels.find_by!(name: "Class discussion").description
    assert source_workspace.channels.exists?(name: "Class discussion https://source.example.test/chat")
    assert_empty body.dig("class_setup", "chat", "issues")
    assert_equal({ "duration_minutes" => 35, "weeks" => 4, "reschedule_cutoff_hours" => 12, "max_student_changes" => 2,
      "timezone" => "America/Chicago" }, body.dig("class_setup", "meetings"))
    assert_nil draft.private_meeting_config
    assert_equal({ "attendance_absence_threshold" => 4, "attendance_lates_per_absence" => 2, "features" => { "learner_nudges" => true } }, draft.settings)
    assert_equal %w[applied_defaults confirmed_staff dates meetings setup_needed source time_zone], draft.class_setup_snapshot.keys.sort
    assert_not_includes body.to_json, "source.example.test"
    assert_not_includes draft.class_setup_snapshot.to_json, "source.example.test"

    first, second = draft.cohort_setup_session_drafts.order(:id)
    assert_equal [ "live_class", "weekly", Time.utc(2027, 3, 16, 16), Time.utc(2027, 3, 16, 17), @admin.id, nil ],
      [ first.event_kind, first.recurrence, first.starts_at, first.ends_at, first.created_by_id, first.activated_event_id ]
    assert_equal [ "office_hours", "weekly", @admin.id, nil ], [ second.event_kind, second.recurrence, second.created_by_id, second.activated_event_id ]
    assert_equal source_attributes, @source.reload.attributes
    assert_equal live.id, @source.cohort_setup_session_drafts.first.activated_event_id
    assert_equal [ @student.id ], @source.enrollments.pluck(:user_id)
  end

  test "keeps pinned chat text and narrowed visibility, and preserves review issues across retries" do
    workspace = create_workspace
    source_channel = workspace.channels.find_by!(name: "Class discussion")
    source_channel.update!(description: "Live edits", visibility: :staff_only)
    workspace.channels.find_by!(name: "Staff coordination").update!(name: "Staff coordination https://source.example.test/staff")
    @source.update!(class_setup_snapshot: {
      "source" => { "template_key" => "original", "name" => "Pinned setup", "version" => 1 },
      "applied_defaults" => { "chat" => [
        { "key" => "general", "label" => "Class discussion", "description" => "Pinned text", "visibility" => "cohort" }
      ] },
      "meetings" => { "duration_minutes" => 45, "host_id" => @old_staff.id }
    })

    travel_to Time.utc(2027, 3, 1, 18) do
      copy
      assert_response :created
      body = response.parsed_body
      id = body.dig("clone", "id")
      draft = Cohort.find(id)
      assert_equal [ [ "Class discussion", "Pinned text", "staff_only" ] ], draft.workspace.channels.pluck(:name, :description, :visibility)
      assert_equal %w[source_visibility_conflict source_channel_added], body.dig("clone", "class_setup", "chat", "issues").pluck("code")
      assert_not_includes body.to_json, "source.example.test"
      assert_not_includes AuthoringClone.find_by!(record_type: "Cohort", record_id: id).definition_map.to_json, "source.example.test"
      assert_equal({ "duration_minutes" => 45, "timezone" => "America/Chicago" }, body.dig("clone", "class_setup", "meetings"))

      # Replays return the original diagnostics and never provision again.
      source_channel.update!(visibility: :cohort)
      draft.workspace.channels.destroy_all
      assert_no_difference [ "Cohort.count", "Workspace.count", "Channel.count", "AuthoringClone.count" ] do
        copy(staff_ids: @input[:staff_ids].reverse)
        assert_response :ok
        assert_equal true, response.parsed_body.fetch("replayed")
        assert_equal id, response.parsed_body.dig("clone", "id")
        assert_equal body.dig("clone", "class_setup", "chat", "issues"), response.parsed_body.dig("clone", "class_setup", "chat", "issues")
        copy(end_date: "2027-04-29")
        assert_response :conflict
        copy(staff_ids: [ @admin.id ])
        assert_response :conflict
      end

      delete "/api/v1/cohorts/#{id}", headers: auth
      assert_response :no_content
      @settings.update!(features: {})
      assert_no_difference [ "Cohort.count", "AuthoringClone.count", "Workspace.count", "Channel.count" ] do
        copy
        assert_response :conflict
        assert_match(/deleted/, response.parsed_body.fetch("errors").first)
      end
    end
  end

  test "rejects cross-school sources, ineligible staff and unconfirmed or invalid dates" do
    foreign = member("other", :instructor, school: @other)
    travel_to Time.utc(2027, 3, 9, 4, 30) do # Still March 8 in Chicago.
      assert_no_difference [ "Cohort.count", "AuthoringClone.count" ] do
        copy(school: @other)
        assert_response :not_found
        copy(user: @new_staff)
        assert_response :forbidden
        [ foreign, @student, @pending_staff ].each do |person|
          copy(staff_ids: [ person.id ])
          assert_response :unprocessable_entity
          assert_match(/unavailable/, response.parsed_body.fetch("errors").first)
        end
        copy(staff_confirmed: false)
        assert_response :unprocessable_entity
        copy(staff_ids: "12")
        assert_response :unprocessable_entity
        copy(start_date: "2027-03-08")
        assert_response :unprocessable_entity
        copy(end_date: "2027-03-12")
        assert_response :unprocessable_entity
      end
      copy(start_date: "2027-03-09", staff_ids: [])
      assert_response :created
    end
  end

  test "feature-off schools retain the legacy clone and legacy receipts" do
    @settings.update!(features: {})
    create_workspace
    add_event(event_kind: :office_hours, title: "Legacy office hours")
    @source.cohort_instructor_assignments.create!(user: @old_staff)
    @source.update!(support_instructor: @old_staff)
    create_meeting_config
    legacy = @input.slice(:name, :start_date, :client_request_id).merge(clone_curriculum: false)
    travel_to Time.utc(2027, 3, 1, 18) do
      assert_no_difference [ "Workspace.count", "Channel.count", "CohortSetupSessionDraft.count" ] do
        post path, params: legacy, headers: auth, as: :json
        assert_response :created
        validate_copy_request!
      end
      draft = Cohort.find(response.parsed_body.dig("clone", "id"))
      assert_nil response.parsed_body.dig("clone", "class_setup")
      assert_equal @old_staff.id, draft.support_instructor_id
      assert_equal @old_staff.id, draft.private_meeting_config.instructor_id
      assert_equal "https://source.example.test/join", draft.office_hours.first.meeting_url
      assert_equal false, draft.settings.dig("features", "office_hours")

      @settings.update!(features: { "class_templates" => true })
      post path, params: legacy, headers: auth, as: :json
      assert_response :ok
      assert_equal draft.id, response.parsed_body.dig("clone", "id")
    end
  end

  private

  def validate_copy_request!
    schema = OpenapiContract.operation_for(request).last.dig("requestBody", "content", "application/json", "schema")
    assert_empty JSONSchemer.schema(schema).validate(JSON.parse(request.raw_post)).to_a
  end

  def member(label, role, school: @school, state: :active)
    user = User.create!(clerk_id: "copy-#{label}", email: "copy-#{label}@example.test", role: role)
    school.school_memberships.create!(user: user, role: role, state: state)
    user
  end

  def create_workspace
    workspace = Workspace.find_or_create_for_cohort!(@source, context: SchoolContext.for_school(@admin, @school.id), default_channels: false)
    workspace.channels.create!(school_id: @school.id, cohort: @source, name: "Class discussion", visibility: :cohort, position: 0)
    workspace.channels.create!(school_id: @school.id, cohort: @source, name: "Staff coordination", visibility: :staff_only, position: 1)
    workspace
  end

  def add_event(**attributes)
    @source.office_hours.create!(school_id: @school.id, created_by: @old_staff,
      starts_at: Time.utc(2027, 2, 23, 17), ends_at: Time.utc(2027, 2, 23, 18),
      recurrence: :weekly, meeting_url: "https://source.example.test/join", **attributes)
  end

  def create_meeting_config
    @source.create_private_meeting_config!(school_id: @school.id, instructor: @old_staff,
      duration_minutes: 35, weeks: 4, reschedule_cutoff_hours: 12, max_student_changes: 2)
  end

  def seed_private_activity(workspace, event, enrollment)
    config = create_meeting_config
    @school.school_memberships.find_by!(user: @pending_staff).update!(invitation_sent_at: Time.current)
    mod = @curriculum.modules.create!(name: "Practice", position: 0)
    lesson = mod.lessons.create!(title: "Review", position: 0)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0)
    submission = Submission.create!(content_block: block, enrollment: enrollment, user: @student,
      grade: :B, graded_at: Time.current, grader: @old_staff, text: "Private work")
    SubmissionGradeSuggestion.create!(school_id: @school.id, curriculum_id: @curriculum.id, submission: submission,
      enrollment: enrollment, content_block: block, evaluated_at: Time.current, outcome: "suggest_b",
      suggested_grade: "B", reason_code: "all_required_checks_passed", reason_summary: "Synthetic approval",
      decision: "accepted", decided_by_id: @old_staff.id, decided_at: Time.current)
    SchoolMailDelivery.create!(school_id: @school.id, provider_id: "source-delivery", recipient_digest: Digest::SHA256.hexdigest(@student.email))
    workspace.channels.first.messages.create!(school_id: @school.id, author: @student, body: "Private source discussion")
    CalendarSubscription.create!(school: @school, cohort: @source, user: @old_staff, token_digest: Digest::SHA256.hexdigest("source token"))
    CoursePurchase.create!(school_id: @school.id, cohort: @source, user: @student, stripe_price_id: "price_source",
      checkout_url: "https://source.example.test/purchase")
    AttendanceRecord.create!(school_id: @school.id, cohort: @source, office_hour: event, enrollment: enrollment,
      user: @student, occurrence_starts_at: event.starts_at, status: :present, marked_by: @old_staff)
    starts = Time.utc(2027, 2, 24, 17)
    slot = config.private_meeting_slots.create!(school_id: @school.id, cohort_id: @source.id, instructor: @old_staff,
      starts_at: starts, ends_at: starts + 35.minutes)
    booking = PrivateMeetingBooking.insert!({ school_id: @school.id, cohort_id: @source.id, private_meeting_slot_id: slot.id,
      enrollment_id: enrollment.id, student_id: @student.id, instructor_id: @old_staff.id, week_number: 1, starts_at: starts,
      ends_at: slot.ends_at, zoom_url: "https://source.example.test/private" }).first.fetch("id")
    PrivateMeetingBookingEvent.create!(private_meeting_booking_id: booking, actor: @old_staff, action: :booked)
  end

  def auth(user: @admin, school: @school)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => school.slug }
  end

  def path
    "/api/v1/cohorts/#{@source.id}/clone"
  end

  def copy(user: @admin, school: @school, **overrides)
    post path, params: @input.merge(overrides), headers: auth(user: user, school: school), as: :json
  end
end

class RunningCohortCopyConcurrencyTest < ActiveSupport::TestCase
  include NonTransactionalTestCleanup
  self.use_transactional_tests = false

  setup do
    @previous_activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "concurrent-copy-school"
    @school = School.create!(slug: "concurrent-copy-school", name: "Concurrent Copy School", time_zone: "UTC")
    @actor = User.create!(email: "concurrent-copy@example.test", clerk_id: "concurrent-copy-admin", role: :admin)
    @school.school_memberships.create!(user: @actor, role: :admin, state: :active)
    SchoolSetting.create!(school_id: @school.id, features: { "class_templates" => true })
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Copy curriculum")
    @source = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Running",
      start_date: Date.current - 10, status: :active)
    context = SchoolContext.for_school(@actor, @school.id)
    Workspace.find_or_create_for_cohort!(@source, context: context, default_channels: true)
    @options = { name: "Concurrent draft", start_date: (Date.current + 30).iso8601,
      staff_ids: [], staff_confirmed: true, client_request_id: "concurrent-cohort-copy" }
  end

  teardown do
    finish_test_threads(@workers)
    if @school
      Cohort.where(school_id: @school.id).find_each(&:destroy!)
      AuthoringClone.where(school_id: @school.id).delete_all
      @curriculum&.destroy!
      SchoolSetting.where(school_id: @school.id).delete_all
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      SchoolMembership.where(school_id: @school.id).delete_all
      @school.reload.destroy!
      delete_test_users(@actor)
    end
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_activation
  end

  test "concurrent copy requests create one draft, one receipt and one fresh conversation set" do
    entered = Queue.new
    release = Queue.new
    @workers = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true) do
          context = SchoolContext.for_school(@actor, @school.id)
          entered << true
          raise "Concurrent request barrier timed out" unless release.pop(timeout: 10)

          AuthoringCloneService.new(user: @actor, context: context, kind: "cohort", source_id: @source.id, attributes: @options).call
        end
      end
    end
    2.times { assert entered.pop(timeout: 10) }
    2.times { release << true }

    results = @workers.map do |thread|
      assert thread.join(15), "Concurrent copy did not finish"
      thread.value
    end
    assert_equal [ false, true ], results.map(&:replayed).sort_by { |value| value ? 1 : 0 }
    draft = Cohort.where(school_id: @school.id).where.not(id: @source.id).sole
    assert_equal [ draft.id ], results.map { |result| result.record.id }.uniq
    assert_equal 1, AuthoringClone.where(school_id: @school.id, client_request_id: @options.fetch(:client_request_id)).count
    assert_equal 1, Workspace.where(cohort_id: draft.id).count
    assert_equal @source.workspace.channels.ordered.pluck(:name, :visibility), draft.workspace.channels.ordered.pluck(:name, :visibility)
    assert_not_empty draft.workspace.channels
  end
end
