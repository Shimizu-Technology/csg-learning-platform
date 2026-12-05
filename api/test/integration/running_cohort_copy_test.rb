require "test_helper"
require "minitest/mock"
require_relative "../support/cohort_deletion_history_fixtures"

class RunningCohortCopyTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include CohortDeletionHistoryFixtures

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

  %i[create_email_history create_skip_date].each do |create_history|
    test "copied draft deletion preserves #{create_history.to_s.delete_prefix('create_').tr('_', ' ')}" do
      travel_to Time.utc(2027, 3, 1, 18) do
        copy
        assert_response :created
        draft = Cohort.find(response.parsed_body.dig("clone", "id"))
        history = public_send(create_history, draft)
        workspace_id = draft.workspace.id
        assert_predicate draft, :upcoming?

        delete "/api/v1/cohorts/#{draft.id}", headers: auth

        assert_response :conflict
        assert_match(/archive the cohort/i, response.parsed_body.fetch("errors").first)
        assert_predicate draft.reload, :upcoming?
        assert history.reload
        assert_equal workspace_id, draft.workspace.id
      end
    end
  end

  test "copying a cohort with a shifted lesson is refused because the new cohort rebases its dates" do
    mod = @curriculum.modules.create!(name: "First module", position: 0, schedule_days: "weekdays")
    lesson = mod.lessons.create!(title: "First lesson", release_day: 0, published: true)
    key = CohortLearningDateAdjustment.lesson_key(lesson.id)
    adjustment = @source.cohort_learning_date_adjustments.create!(school: @school, schedule_item_key: key,
      nominal_value: "2027-02-22", effective_value: "2027-02-23", frozen_at: Time.utc(2027, 2, 23, 6))

    travel_to Time.utc(2027, 3, 1, 18) do
      assert_no_difference %w[Cohort Curriculum CohortLearningDateAdjustment AuthoringClone].map { |model| "#{model}.count" } do
        copy
        assert_response :unprocessable_entity
        assert_match "published learning date adjustments", response.parsed_body.fetch("errors").sole

        @settings.update!(features: { "class_templates" => false })
        post path, headers: auth, params: @input.slice(:name, :start_date, :client_request_id).merge(clone_curriculum: true), as: :json
        assert_response :unprocessable_entity
        assert_match "published learning date adjustments", response.parsed_body.fetch("errors").sole
      end
    end

    assert_equal Date.new(2027, 2, 23), adjustment.reload.effective_date
    assert_equal Date.new(2027, 2, 23), CohortLearningDateLookup.for_cohort(@source.id).fetch(key).effective_date
  end

  test "copies allowlisted setup into fresh conversations and staff-only sessions without sending" do
    source_workspace = create_workspace
    source_workspace.channels.find_by!(name: "Class discussion").update!(
      name: "Class discussion https://source.example.test/chat", description: "Discussion https://source.example.test/join"
    )
    live = add_event(event_kind: :live_class, title: "Live workshop")
    add_event(event_kind: :office_hours, title: "Drop-in support")
    cancelled = add_event(event_kind: :live_class, title: "Cancelled live session", active: false)
    add_event(event_kind: :office_hours, title: "Cancelled office hours", active: false)
    @source.cohort_setup_session_drafts.create!(school: @school, created_by: @old_staff, activated_event: cancelled,
      event_kind: "live_class", recurrence: "weekly", title: cancelled.title, starts_at: cancelled.starts_at, ends_at: cancelled.ends_at)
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
    assert_equal [ cancelled.id, live.id ].sort, @source.cohort_setup_session_drafts.pluck(:activated_event_id).sort
    assert_equal [ @student.id ], @source.enrollments.pluck(:user_id)
  end

  test "strips meeting links from copied chat definitions and review keys and text" do
    workspace = create_workspace
    zoom = "https://zoom.us/j/987654321?pwd=SecretToken"
    meet = "meet.google.com/secret-google-code"
    teams = "teams.microsoft.com/l/meetup-join/secret-teams-code"
    webex = "example.webex.com/meet/secret-webex-room"
    workspace.channels.find_by!(name: "Staff coordination").update!(name: "Staff coordination #{zoom}")
    workspace.channels.find_by!(name: "Class discussion").update!(name: "Class discussion #{meet}")
    @source.update!(class_setup_snapshot: { "applied_defaults" => { "chat" => [
      { "key" => "legacy-#{meet.parameterize}", "label" => "Class discussion #{meet}",
        "description" => "Notes #{teams} #{webex}", "visibility" => "cohort" }
    ] } })

    travel_to Time.utc(2027, 3, 1, 18) do
      copy
      assert_response :created
      draft = Cohort.find(response.parsed_body.dig("clone", "id"))
      receipt = AuthoringClone.find_by!(record_type: "Cohort", record_id: draft.id)
      setup = response.parsed_body.dig("clone", "class_setup")
      issue = setup.dig("chat", "issues").sole
      assert_match(/\Achat:source_added:staff-coordination-[0-9a-f]{12}\z/, issue.fetch("key"))
      assert_includes issue.fetch("reason"), '"Staff coordination"'
      assert_includes setup.fetch("setup_needed").pluck("key"), issue.fetch("key")
      assert_equal [ "Class discussion", "Notes" ], draft.workspace.channels.sole.values_at(:name, :description)
      [ response.body, draft.class_setup_snapshot.to_json, receipt.definition_map.to_json ].each do |json|
        [ zoom, meet, teams, webex, zoom.parameterize, meet.parameterize, teams.parameterize, webex.parameterize,
          "zoom-us", "meet-google-com", "teams-microsoft-com", "example-webex-com",
          "987654321", "secrettoken", "secret-google-code", "secret-teams-code", "secret-webex-room" ].each do |fragment|
          assert_not_includes json.downcase, fragment.downcase
        end
      end
    end
  end

  test "copies module selections and rebases schedules and template phases in calendar days" do
    scheduled = @curriculum.modules.create!(name: "Scheduled module", position: 0)
    unscheduled = @curriculum.modules.create!(name: "Unscheduled module", position: 1)
    unassigned = @curriculum.modules.create!(name: "Unassigned module", position: 2)
    optional = { "key" => "optional", "label" => "Optional phase", "start_date" => "2027-03-01", "end_date" => nil }
    @source.update!(content_defaults: {
      scheduled.id.to_s => { assigned: true, unlocked: true, unlock_date_override: "2027-02-28" },
      unscheduled.id.to_s => { assigned: true },
      unassigned.id.to_s => { assigned: false }
    }, class_setup_snapshot: { "applied_defaults" => { "phases" => [
      { "key" => "first", "label" => "First phase", "start_date" => "2027-03-01", "end_date" => "2027-03-05",
        "module_ids" => [ scheduled.id ] },
      { "key" => "missing", "label" => "Missing phase", "start_date" => nil, "end_date" => nil,
        "end" => { "anchor" => "end_date", "offset_days" => 0 } },
      optional
    ] } })
    @source.cohort_module_schedules.create!(module_id: scheduled.id, start_date: "2027-03-01")

    travel_to Time.utc(2027, 3, 1, 18) do
      copy(start_date: "2027-03-16")
      assert_response :created
      draft = Cohort.find(response.parsed_body.dig("clone", "id"))
      expected_selections = { scheduled.id.to_s => true, unscheduled.id.to_s => true, unassigned.id.to_s => false }
      assert_equal expected_selections.transform_values { |assigned| { "assigned" => assigned, "unlocked" => false, "unlock_date_override" => nil } },
        draft.content_defaults
      assert_equal [ [ scheduled.id, Date.new(2027, 3, 29) ] ], draft.cohort_module_schedules.pluck(:module_id, :start_date)
      assert_equal({ scheduled.id.to_s => "2027-03-29" }, draft.class_setup_snapshot.dig("applied_defaults", "module_start_dates"))
      setup = response.parsed_body.dig("clone", "class_setup")
      assert_equal [
        [ "first", "2027-03-23", "2027-03-27" ],
        [ "missing", nil, nil ],
        [ "optional", "2027-03-23", nil ]
      ], setup.fetch("phases").map { |phase| phase.values_at("key", "start_date", "end_date") }
      assert_equal [ "module:#{unscheduled.id}", "phase:missing:start", "phase:missing:end" ],
        draft.class_setup_snapshot.fetch("setup_needed").pluck("key")
    end
  end

  test "flags sessions whose rebased time falls in a spring-forward gap" do
    start = Time.utc(2027, 2, 28, 8, 30) # 2:30 AM in Chicago.
    @source.cohort_setup_session_drafts.create!(school: @school, created_by: @old_staff,
      event_kind: "live_class", recurrence: "weekly", title: "Sunday workshop", starts_at: start, ends_at: start + 1.hour)

    travel_to Time.utc(2027, 3, 1, 18) do
      copy(start_date: "2027-03-08")
      assert_response :created
      draft = Cohort.find(response.parsed_body.dig("clone", "id"))
      session = draft.cohort_setup_session_drafts.sole
      assert_nil session.starts_at
      assert_nil session.ends_at
      assert_includes response.parsed_body.dig("clone", "class_setup", "setup_needed"),
        { "key" => "session:0", "label" => "Sunday workshop date and time" }
    end
  end

  test "copies guided access and support windows relative to the new start date" do
    @source.update!(course_delivery: :guided, guided_access_ends_on: "2027-06-10", guided_support_ends_on: "2027-05-10",
      guided_access_months: 6, guided_support_weeks: 8)

    travel_to Time.utc(2027, 3, 1, 18) do
      copy(start_date: "2027-03-16")
      assert_response :created
      draft = Cohort.find(response.parsed_body.dig("clone", "id"))
      assert draft.guided?
      assert_equal Date.new(2027, 7, 2), draft.guided_access_ends_on
      assert_equal Date.new(2027, 6, 1), draft.guided_support_ends_on
      assert_equal 6, draft.guided_access_months
      assert_equal 8, draft.guided_support_weeks
      assert_not draft.guided_access_window_open?(at: Time.utc(2027, 7, 4))
    end
  end

  test "copies the current schedule of activated sessions and keeps an unactivated draft schedule" do
    event = add_event(event_kind: :live_class, title: "Activated workshop")
    @source.cohort_setup_session_drafts.create!(school: @school, created_by: @old_staff, activated_event: event,
      event_kind: "live_class", recurrence: event.recurrence, title: event.title, starts_at: event.starts_at, ends_at: event.ends_at)
    @source.cohort_setup_session_drafts.create!(school: @school, created_by: @old_staff,
      event_kind: "office_hours", recurrence: "weekly", title: "Proposed support", starts_at: event.starts_at, ends_at: event.ends_at)
    event.update!(starts_at: Time.utc(2027, 2, 24, 18), ends_at: Time.utc(2027, 2, 24, 19, 30), recurrence: :once)

    travel_to Time.utc(2027, 3, 1, 18) do
      copy
      assert_response :created
      draft = Cohort.find(response.parsed_body.dig("clone", "id"))
      assert_equal [
        [ "Activated workshop", Time.utc(2027, 3, 17, 17), Time.utc(2027, 3, 17, 18, 30), "once", nil ],
        [ "Proposed support", Time.utc(2027, 3, 16, 16), Time.utc(2027, 3, 16, 17), "weekly", nil ]
      ], draft.cohort_setup_session_drafts.order(:id).pluck(:title, :starts_at, :ends_at, :recurrence, :activated_event_id)
    end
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

  test "rejects observers and completed-deletion staff but accepts eligible staff with a pending deletion" do
    observer = member("observer", :observer)
    removed = member("removed", :instructor)
    DataDeletionRequest.create!(user: removed, status: :completed, retention_note: "Synthetic request completed")
    DataDeletionRequest.create!(user: @new_staff, status: :pending)

    travel_to Time.utc(2027, 3, 1, 18) do
      assert_no_difference [ "Cohort.count", "AuthoringClone.count" ] do
        copy(user: observer)
        assert_response :forbidden
        [ observer, removed ].each do |person|
          copy(staff_ids: [ person.id ])
          assert_response :unprocessable_entity
          assert_equal [ "A selected staff member is unavailable in this school" ], response.parsed_body.fetch("errors")
        end
      end
      copy(staff_ids: [ @new_staff.id ])
      assert_response :created
      draft = Cohort.find(response.parsed_body.dig("clone", "id"))
      assert_equal [ @new_staff.id ], draft.instructors.ids
    end
  end

  test "rejects a non-active source or an archived curriculum" do
    travel_to Time.utc(2027, 3, 1, 18) do
      assert_no_difference [ "Cohort.count", "AuthoringClone.count" ] do
        [ :upcoming, :completed, :archived ].each do |status|
          @source.update!(status: status, start_date: "2027-03-10")
          copy
          assert_response :unprocessable_entity
          assert_equal [ "Choose an active cohort to copy" ], response.parsed_body.fetch("errors")
        end

        # Older data can predate the validation that prevents this pairing.
        @source.update!(status: :active, start_date: "2027-02-22")
        @curriculum.update_column(:status, :archived)
        copy
        assert_response :unprocessable_entity
        assert_equal [ "Choose a cohort with an active or draft curriculum" ], response.parsed_body.fetch("errors")
      end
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

  test "with class templates off, upcoming and completed cohorts can be cloned with the legacy response" do
    @settings.update!(features: { "class_templates" => false })
    @curriculum.modules.create!(name: "Source module", position: 0)

    travel_to Time.utc(2027, 3, 1, 18) do
      [ [ :upcoming, "2027-03-08", "2027-04-25", false ],
        [ :completed, "2027-02-22", "2027-02-28", true ] ].each do |status, starts_on, ends_on, clone_curriculum|
        @source.update!(status: status, start_date: starts_on, end_date: ends_on)
        legacy = @input.slice(:name, :start_date).merge(client_request_id: "legacy-#{status}", clone_curriculum: clone_curriculum)

        assert_difference "Curriculum.count", clone_curriculum ? 1 : 0 do
          post path, params: legacy, headers: auth, as: :json
          assert_response :created
          validate_copy_request!
        end

        body = response.parsed_body
        assert_equal %w[clone replayed], body.keys.sort
        assert_equal false, body.fetch("replayed")
        clone = body.fetch("clone")
        assert_equal %w[curriculum_id end_date enrolled_count feature_overrides features id name start_date status], clone.keys.sort
        assert_equal [ "upcoming", legacy.fetch(:start_date), 0 ], clone.values_at("status", "start_date", "enrolled_count")
        assert_not clone.fetch("features").key?("class_templates")
        draft = Cohort.find(clone.fetch("id"))
        assert_nil draft.class_setup_snapshot
        if clone_curriculum
          assert_not_equal @curriculum.id, clone.fetch("curriculum_id")
          assert_predicate draft.curriculum, :draft?
          assert_equal "Source module", draft.curriculum.modules.sole.name
        else
          assert_equal @curriculum.id, clone.fetch("curriculum_id")
        end
      end
    end
  end

  test "owner enabling class templates lets the school admin use the new copy path" do
    previous_owner = ENV["PLATFORM_OWNER_USER_ID"]
    @settings.update!(features: {})
    owner = member("platform-owner", :admin)
    ENV["PLATFORM_OWNER_USER_ID"] = owner.id.to_s
    patch "/api/v1/feature_settings", params: { features: { class_templates: true } }, headers: auth(user: owner), as: :json
    assert_response :ok

    travel_to Time.utc(2027, 3, 1, 18) do
      copy
      assert_response :created
      clone = response.parsed_body.fetch("clone")
      assert_equal true, clone.fetch("features").fetch("class_templates")
      assert_predicate clone.fetch("class_setup"), :present?
      assert_predicate Cohort.find(clone.fetch("id")).class_setup_snapshot, :present?
    end
  ensure
    ENV["PLATFORM_OWNER_USER_ID"] = previous_owner
  end

  test "feature off rejects fresh copy options and still replays a completed copy" do
    travel_to Time.utc(2027, 3, 1, 18) do
      copy
      assert_response :created
      id = response.parsed_body.dig("clone", "id")
      @settings.update!(features: {})

      assert_no_difference [ "Cohort.count", "AuthoringClone.count" ] do
        copy
        assert_response :ok
        assert_equal id, response.parsed_body.dig("clone", "id")
        assert response.parsed_body.fetch("replayed")

        legacy = @input.slice(:name, :start_date).merge(client_request_id: "fresh-copy-after-off")
        @input.slice(:end_date, :staff_ids, :staff_confirmed).each do |field, value|
          post path, params: legacy.merge(field => value), headers: auth, as: :json
          assert_response :unprocessable_entity
          assert_equal [ "Cohort setup copying is unavailable for the selected school" ], response.parsed_body.fetch("errors")
        end
      end
    end
  end

  private

  def validate_copy_request!
    schema = OpenapiContract.operation_for(request).last.dig("requestBody", "content", "application/json", "schema")
    assert_empty JSONSchemer.schema(schema).validate(JSON.parse(request.raw_post)).to_a
  end

  def member(label, role, school: @school, state: :active)
    user = User.create!(clerk_id: "copy-#{label}", email: "copy-#{label}@example.test", role: role == :observer ? :student : role)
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
