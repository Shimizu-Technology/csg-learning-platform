require "test_helper"

class ClassTemplatesTest < ActionDispatch::IntegrationTest
  setup do
    @previous_activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @previous_verifier = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end

    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @legacy = School.csg
    @school = School.create!(slug: "template-school", name: "Template School", time_zone: "America/Chicago")
    @other = School.create!(slug: "other-template-school", name: "Other Template School", time_zone: "Australia/Brisbane")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @legacy.slug, @school.slug, @other.slug ].join(",")
    @admin = member(@school, :admin, "admin")
    @other.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @legacy.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @instructor = member(@school, :instructor, "teacher")
    @foreign_staff = member(@other, :instructor, "foreign")
    @school_settings = SchoolSetting.find_or_create_by!(school_id: @school.id)
    @school_settings.update!(features: { "class_templates" => true, "learner_nudges" => true })
    SchoolSetting.find_or_create_by!(school_id: @other.id).update!(features: { "class_templates" => true })
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Foundations", status: :active)
    @foreign_curriculum = Curriculum.create!(school_id: @other.id, name: "Foreign", status: :active)
    @mod = @curriculum.modules.create!(name: "Practice", position: 0, day_offset: 0, schedule_days: "tth")
    @excluded = @curriculum.modules.create!(name: "Optional work", position: 1, day_offset: 7, schedule_days: "daily")
    @defaults = {
      course_delivery: "program", require_end_date: true, end: nil,
      date_inputs: [ { key: "orientation", label: "Orientation", required: true } ],
      modules: [ { module_id: @mod.id, name: @mod.name, assigned: true, release_pattern: @mod.schedule_days,
        start: { anchor: "start_date", offset_days: 1 }, day_offset: @mod.day_offset } ],
      phases: [ { key: "practice", label: "Practice", start: { anchor: "module:#{@mod.id}:start", offset_days: 0 }, end: nil, module_ids: [ @mod.id ] } ],
      roles: [
        { key: "teacher", label: "Lead instructor", required: true, user_id: @foreign_staff.id },
        { key: "lead", label: "Program lead", required: true, title: "Program coordinator" }
      ],
      chat: [ { key: "announcements", label: "Announcements", visibility: "cohort" }, { key: "staff", label: "Teaching team", visibility: "staff" } ],
      sessions: [
        { event_kind: "live_class", title: "Practice live", description: nil, recurrence: "weekly", date: { anchor: "phase:practice:start", offset_days: 0 },
          local_time: "10:00", duration_minutes: 90, meeting_url: "https://source.example.test", host_id: @foreign_staff.id },
        { event_kind: "office_hours", title: "Office hours", description: nil, recurrence: "once",
          date: { anchor: "date:orientation", offset_days: 1 }, local_time: "14:00", duration_minutes: 45 }
      ],
      meetings: { duration_minutes: 30, weeks: 4, host_id: @foreign_staff.id, meeting_url: "https://source.example.test" },
      attendance: { attendance_absence_threshold: 4, attendance_lates_per_absence: 2 },
      reminders: { learner_nudges: true },
      checklist: [ { key: "orientation", label: "Check orientation dates" } ]
    }
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_activation
    ClerkAuth.define_singleton_method(:verify, @previous_verifier)
  end

  test "a pinned version creates a school-calendar draft, applies reusable defaults and stays empty" do
    first = create_template
    OpenapiContract.validate_request!(request)
    patch "/api/v1/class_templates/#{first.fetch('id')}", params: { name: "Version two", curriculum_id: @curriculum.id,
      defaults: @defaults.deep_merge(attendance: { attendance_absence_threshold: 6 }) }, headers: auth, as: :json
    assert_response :created
    OpenapiContract.validate_request!(request)
    second = response.parsed_body.fetch("template")
    assert_equal [ first.fetch("template_key"), 2 ], second.values_at("template_key", "version")

    get "/api/v1/class_templates", headers: auth
    assert_response :ok
    assert_equal [ second.fetch("id") ], response.parsed_body.fetch("templates").pluck("id")
    assert_equal "no-store", response.headers.fetch("Cache-Control")

    travel_to Time.utc(2027, 3, 9, 4, 30) do # Chicago is still March 8.
      assert_no_difference [ "Enrollment.count", "OfficeHour.count", "PrivateMeetingConfig.count" ] do
        assert_difference [ "Cohort.count", "AuthoringClone.count", "Workspace.count" ], 1 do
          assert_difference "Channel.count", 2 do
            create_draft(first, name: "Practice class", start_date: "2027-03-09", staff: { teacher: @instructor.id, lead: @admin.id }, staff_confirmed: true)
            assert_response :created
            OpenapiContract.validate_request!(request)
          end
        end
      end

      body = response.parsed_body.fetch("clone")
      cohort = Cohort.find(body.fetch("id"))
      assert_equal [ "program", "upcoming", false, first.fetch("id") ],
        [ cohort.course_delivery, cohort.status, cohort.public_checkout_enabled?, cohort.class_template_id ]
      assert_empty cohort.enrollments
      assert_not_nil cohort.workspace
      assert_equal [ "Announcements", "Teaching team" ], cohort.workspace.channels.ordered.pluck(:name)
      assert_equal %w[cohort staff_only], cohort.workspace.channels.ordered.pluck(:visibility)
      assert_not cohort.workspace.channels.exists?(name: "Class Chat")
      assert_equal [ @instructor.id ], cohort.instructors.ids
      assert_equal [ @mod.id.to_s ], cohort.content_defaults.keys
      assert_equal Date.new(2027, 3, 16), cohort.cohort_module_schedules.first.start_date
      assert_equal 4, AttendanceSettings.threshold(cohort, @school_settings)
      assert_equal 2, AttendanceSettings.lates_per_absence(cohort)
      assert FeatureSwitches.enabled?("learner_nudges", cohort: cohort, school: FeatureSwitches.for_school_id(@school.id))

      snapshot = cohort.class_setup_snapshot
      assert_equal 1, snapshot.dig("source", "version")
      assert_equal "tth", snapshot.dig("applied_defaults", "modules", 0, "release_pattern")
      assert_equal %w[cohort staff], snapshot.dig("applied_defaults", "chat").pluck("visibility")
      assert_equal %w[lead teacher], snapshot.fetch("confirmed_staff").keys.sort
      assert_equal "Program coordinator", snapshot.dig("applied_defaults", "roles", 1, "title")
      assert_equal [ "orientation" ], snapshot.dig("applied_defaults", "checklist").pluck("key")
      assert_equal({ "duration_minutes" => 30, "weeks" => 4, "timezone" => "America/Chicago" }, snapshot.fetch("meetings"))
      assert_not_includes snapshot.to_json, "source.example"
      assert_not_includes ClassTemplate.find(first.fetch("id")).defaults.to_json, "host_id"

      setup = body.fetch("class_setup")
      assert_equal %w[date:orientation end_date session:1], setup.fetch("setup_needed").pluck("key")
      assert_equal "2027-03-16", setup.dig("phases", 0, "start_date")
      assert_equal [ "Announcements", "Teaching team" ], setup.dig("chat", "channels").pluck("name")
      assert_equal %w[cohort staff_only], setup.dig("chat", "channels").pluck("visibility")
      assert_empty setup.dig("chat", "issues")
      live, office = cohort.cohort_setup_session_drafts.order(:id)
      assert_equal [ "live_class", "weekly", Time.utc(2027, 3, 16, 15), Time.utc(2027, 3, 16, 16, 30) ],
        [ live.event_kind, live.recurrence, live.starts_at, live.ends_at ]
      assert_equal [ "office_hours", nil, nil ], [ office.event_kind, office.starts_at, office.activated_event_id ]
    end
  end

  test "stays idempotent across map order, version changes and deletion" do
    template = create_template
    options = { staff_confirmed: true, staff: { teacher: @instructor.id, lead: @admin.id } }
    create_draft(template, **options)
    assert_response :created
    cohort_id = response.parsed_body.dig("clone", "id")

    assert_no_difference [ "Cohort.count", "AuthoringClone.count", "CohortSetupSessionDraft.count", "Workspace.count", "Channel.count" ] do
      create_draft(template, staff: { lead: @admin.id, teacher: @instructor.id }, staff_confirmed: true)
      assert_response :ok
      assert_equal true, response.parsed_body.fetch("replayed")
      assert_equal cohort_id, response.parsed_body.dig("clone", "id")
      assert_equal [ "Announcements", "Teaching team" ], response.parsed_body.dig("clone", "class_setup", "chat", "channels").pluck("name")
      create_draft(template, **options, name: "Different")
      assert_response :conflict
    end

    delete "/api/v1/cohorts/#{cohort_id}", headers: auth
    assert_response :no_content
    assert_not CohortSetupSessionDraft.exists?(cohort_id: cohort_id)
    assert_not Workspace.exists?(cohort_id: cohort_id)
    assert_not Channel.exists?(cohort_id: cohort_id)
    assert_no_difference [ "Cohort.count", "AuthoringClone.count" ] do
      create_draft(template, **options)
      assert_response :conflict
      assert_match(/deleted/, response.parsed_body.fetch("errors").first)
    end
  end

  test "small and self-paced delivery accept configured schedules and create their own empty drafts" do
    %w[guided self_paced].each do |delivery|
      defaults = @defaults.merge(course_delivery: delivery, sessions: [], meetings: nil, roles: [],
        date_inputs: [], require_end_date: false, end: { anchor: "start_date", offset_days: 35 })
      template = create_template(defaults:)
      create_draft(template, client_request_id: "draft-#{delivery}")
      assert_response :created
      cohort = Cohort.find(response.parsed_body.dig("clone", "id"))
      assert_equal delivery, cohort.course_delivery
      assert_equal cohort.start_date + 35, cohort.end_date
      assert_empty cohort.enrollments
      assert_empty response.parsed_body.dig("clone", "class_setup", "sessions")
    end
  end

  test "keeps invalid or contradictory calendar bindings and DST gaps marked for setup" do
    defaults = @defaults.merge(phases: [
      { key: "cyclic", label: "Cyclic", start: { anchor: "phase:cyclic:end" }, end: { anchor: "phase:cyclic:start" } },
      { key: "reverse", label: "Reverse", start: { anchor: "start_date" }, end: { anchor: "start_date", offset_days: -1 } }
    ], sessions: [
      { event_kind: "live_class", title: "Early session", recurrence: "once",
        date: { anchor: "start_date" }, local_time: "02:30", duration_minutes: 60 }
    ])
    template = create_template(defaults:)
    travel_to Time.utc(2027, 3, 1) do
      create_draft(template, start_date: "2027-03-14")
    end
    assert_response :created
    setup = response.parsed_body.dig("clone", "class_setup")
    assert_includes setup.fetch("setup_needed").pluck("key"), "phase:cyclic:start"
    assert_includes setup.fetch("setup_needed").pluck("key"), "phase:reverse:end"
    assert_includes setup.fetch("setup_needed").pluck("key"), "session:0"
    assert_nil setup.dig("sessions", 0, "starts_at")
  end

  test "leaves inverted phase dates and their dependencies unset after direct and indirect end bindings" do
    defaults = @defaults.merge(phases: [
      { key: "direct", label: "Direct", start: { anchor: "phase:direct:end", offset_days: 1 }, end: { anchor: "start_date" } },
      { key: "indirect", label: "Indirect", start: { anchor: "phase:bridge:start", offset_days: 1 }, end: { anchor: "start_date" } },
      { key: "bridge", label: "Bridge", start: { anchor: "phase:indirect:end" } },
      { key: "ordered", label: "Ordered", start: { anchor: "phase:ordered:end", offset_days: -1 }, end: { anchor: "start_date", offset_days: 2 } }
    ], sessions: [
      @defaults.fetch(:sessions).first.merge(date: { anchor: "phase:direct:end" })
    ])
    template = create_template(defaults:)
    travel_to Time.utc(2027, 3, 1) do
      create_draft(template, start_date: "2027-03-14")
    end
    assert_response :created

    cohort = Cohort.find(response.parsed_body.dig("clone", "id"))
    snapshot = cohort.class_setup_snapshot
    phases = snapshot.dig("applied_defaults", "phases").index_by { |phase| phase.fetch("key") }
    needs = snapshot.fetch("setup_needed").pluck("key")
    %w[direct indirect].each do |key|
      assert_equal [ nil, nil ], phases.fetch(key).values_at("start_date", "end_date")
      assert_includes needs, "phase:#{key}:start"
      assert_includes needs, "phase:#{key}:end"
    end
    assert_nil phases.dig("bridge", "start_date")
    assert_includes needs, "phase:bridge:start"
    assert_includes needs, "session:0"
    assert_nil cohort.cohort_setup_session_drafts.sole.starts_at
    assert_equal %w[2027-03-15 2027-03-16], phases.fetch("ordered").values_at("start_date", "end_date")
  end

  test "flags a changed release pattern and leaves the module unassigned" do
    template = create_template
    @mod.update!(schedule_days: "daily")

    create_draft(template)
    assert_response :created

    clone = response.parsed_body.fetch("clone")
    assert_includes clone.dig("class_setup", "setup_needed").pluck("key"), "module:#{@mod.id}"
    cohort = Cohort.find(clone.fetch("id"))
    assert_not cohort.content_defaults.key?(@mod.id.to_s)
    assert_not cohort.cohort_module_schedules.exists?(module_id: @mod.id)
  end

  test "rejects URLs in reusable session titles and descriptions" do
    { title: "Join at https://example.test/room", description: "Join at www.example.test/room" }.each do |field, text|
      session = @defaults.fetch(:sessions).first.merge(field => text)
      assert_no_difference "ClassTemplate.count" do
        post "/api/v1/class_templates", params: {
          name: "Foundations template", curriculum_id: @curriculum.id, defaults: @defaults.merge(sessions: [ session ])
        }, headers: auth, as: :json
      end
      assert_response :unprocessable_entity
      OpenapiContract.validate_request!(request)
      assert_equal [ "Leave links out of reusable session text" ], response.parsed_body.fetch("errors")
    end
  end

  test "school, role, and current staff eligibility are enforced" do
    template = create_template
    create_draft(template, headers: auth(school: @other))
    assert_response :not_found
    post "/api/v1/class_templates", params: { name: "Foreign curriculum", curriculum_id: @foreign_curriculum.id,
      defaults: @defaults }, headers: auth, as: :json
    assert_response :not_found
    get "/api/v1/class_templates", headers: auth(user: @instructor)
    assert_response :forbidden

    pending = member(@school, :instructor, "pending-invite", state: :pending)
    removed = member(@school, :instructor, "completed-deletion")
    DataDeletionRequest.create!(user: removed, status: :completed, retention_note: "Synthetic request completed")
    DataDeletionRequest.create!(user: @instructor, status: :processing)
    get "/api/v1/class_templates", headers: auth
    assert_response :ok
    assert_equal [ @admin.id, @instructor.id ].sort, response.parsed_body.fetch("staff").pluck("id").sort

    assert_no_difference [ "Cohort.count", "AuthoringClone.count" ] do
      [ @foreign_staff, pending, removed ].each do |unavailable|
        create_draft(template, staff: { teacher: unavailable.id }, staff_confirmed: true)
        assert_response :unprocessable_entity
        assert_equal [ "A selected staff member is unavailable in this school" ], response.parsed_body.fetch("errors")
      end
      create_draft(template, staff: { teacher: @instructor.id })
      assert_response :unprocessable_entity
    end
    create_draft(template)
    assert_response :created
    assert_includes response.parsed_body.dig("clone", "class_setup", "setup_needed").pluck("key"), "staff:teacher"
  end

  test "archives the current version without letting archived or stale rows return to the library" do
    template = create_template
    patch "/api/v1/class_templates/#{template.fetch('id')}", params: { name: "New version", curriculum_id: @curriculum.id,
      defaults: @defaults }, headers: auth, as: :json
    version_two = response.parsed_body.fetch("template")

    assert_no_difference "ClassTemplate.count" do
      patch "/api/v1/class_templates/#{template.fetch('id')}", params: { name: "Stale version", curriculum_id: @curriculum.id,
        defaults: @defaults }, headers: auth, as: :json
      assert_response :conflict
      OpenapiContract.validate_request!(request)
    end
    delete "/api/v1/class_templates/#{template.fetch('id')}", headers: auth
    assert_response :conflict
    delete "/api/v1/class_templates/#{version_two.fetch('id')}", headers: auth
    assert_response :no_content
    get "/api/v1/class_templates", headers: auth
    assert_empty response.parsed_body.fetch("templates")
    create_draft(template)
    assert_response :unprocessable_entity
  end

  test "another school cannot version or archive a class template" do
    template = create_template
    path = "/api/v1/class_templates/#{template.fetch('id')}"

    assert_no_difference "ClassTemplate.count" do
      patch path, params: { name: "Foreign version", curriculum_id: @foreign_curriculum.id, defaults: @defaults },
        headers: auth(school: @other), as: :json
      assert_response :not_found
      OpenapiContract.validate_request!(request)
    end
    delete path, headers: auth(school: @other)
    assert_response :not_found
    assert_nil ClassTemplate.find(template.fetch("id")).archived_at
  end

  test "rejects an invalid update without saving a new version" do
    template = create_template
    assert_no_difference "ClassTemplate.count" do
      patch "/api/v1/class_templates/#{template.fetch('id')}", params: { name: "", curriculum_id: @curriculum.id,
        defaults: @defaults }, headers: auth, as: :json
      assert_response :unprocessable_entity
      OpenapiContract.validate_request!(request)
      assert_match(/Name can't be blank/, response.parsed_body.fetch("errors").first)
    end
  end

  test "class templates default off, reject overrides, and leave ordinary creation and default chat in place" do
    template = create_template
    @school_settings.update!(features: {})
    get "/api/v1/class_templates", headers: auth
    assert_response :forbidden
    create_draft(template)
    assert_response :forbidden
    get "/api/v1/session", headers: auth(school: @legacy)
    assert_response :ok
    assert_not response.parsed_body.dig("school", "features").key?("class_templates")

    csg_curriculum = Curriculum.create!(school_id: @legacy.id, name: "Legacy curriculum", status: :active)
    assert_no_difference [ "ClassTemplate.count", "CohortSetupSessionDraft.count", "AuthoringClone.count" ] do
      post "/api/v1/cohorts", params: { name: "Ordinary class", curriculum_id: csg_curriculum.id,
        start_date: (LearningCalendar.today(school_id: @legacy.id) + 10).iso8601 }, headers: auth(school: @legacy), as: :json
      assert_response :created
    end
    cohort = Cohort.find(response.parsed_body.dig("cohort", "id"))
    assert_equal 1, cohort.workspace.channels.count
    assert_nil cohort.class_setup_snapshot
    patch "/api/v1/cohorts/#{cohort.id}/feature_settings", params: { features: { class_templates: true } }, headers: auth(school: @legacy), as: :json
    assert_response :unprocessable_entity

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    get "/api/v1/class_templates", headers: { "Authorization" => "Bearer #{@admin.clerk_id}" }
    assert_response :forbidden
  end

  test "saving other school switches keeps class templates enabled when omitted" do
    patch "/api/v1/feature_settings", params: { features: { recordings: false } }, headers: auth, as: :json

    assert_response :ok
    assert_equal false, @school_settings.reload.features.fetch("recordings")
    assert_equal true, @school_settings.features.fetch("class_templates")
    assert_equal true, response.parsed_body.dig("features", "class_templates")
  end

  test "learners see only learner-visible conversations while staff see staff-only conversations too" do
    defaults = @defaults.merge(chat: [
      { key: "announcements", label: "Class announcements", visibility: "cohort" },
      { key: "questions", label: "Questions", visibility: "cohort" },
      { key: "staff", label: "Instructor lounge", visibility: "staff" }
    ])
    template = create_template(defaults:)
    create_draft(template, name: "Visibility cohort", staff: { teacher: @instructor.id, lead: @admin.id }, staff_confirmed: true)
    assert_response :created
    cohort = Cohort.find(response.parsed_body.dig("clone", "id"))
    learner_channel = cohort.workspace.channels.find_by!(name: "Class announcements")
    staff_channel = cohort.workspace.channels.find_by!(name: "Instructor lounge")

    SchoolCommunityPolicy.create!(
      school: @school, version: "2026-12-01",
      privacy_url: "https://template-school.example.test/privacy",
      terms_url: "https://template-school.example.test/terms",
      deletion_url: "https://template-school.example.test/account-deletion"
    )
    student = member(@school, :student, "learner")
    unassigned_instructor = member(@school, :instructor, "unassigned")
    observer = member(@school, :observer, "observer")
    cohort.enrollments.create!(school_id: @school.id, user: student, status: :active)

    [ @admin, @instructor, student ].each do |participant|
      post "/api/v1/community_policy/accept", params: { accepted: true, version: "2026-12-01" },
        headers: auth(user: participant), as: :json
      assert_response :ok
    end

    post "/api/v1/channels/#{staff_channel.id}/messages", params: { body: "Confidential staff planning note" },
      headers: auth(user: @admin), as: :json
    assert_response :created

    get "/api/v1/channels", headers: auth(user: student)
    assert_response :ok
    assert_equal [ "Class announcements", "Questions" ], response.parsed_body.fetch("channels").pluck("name")

    post "/api/v1/channels/#{learner_channel.id}/messages", params: { body: "Hello classmates" },
      headers: auth(user: student), as: :json
    assert_response :created

    get "/api/v1/channels/#{staff_channel.id}", headers: auth(user: student)
    assert_response :forbidden

    post "/api/v1/channels/#{staff_channel.id}/messages", params: { body: "Should be blocked" },
      headers: auth(user: student), as: :json
    assert_response :forbidden

    get "/api/v1/messages/search", params: { q: "Confidential" }, headers: auth(user: student)
    assert_response :ok
    assert_empty response.parsed_body.fetch("results")

    [ @admin, @instructor ].each do |staff_member|
      get "/api/v1/channels", headers: auth(user: staff_member)
      assert_response :ok
      assert_equal [ "Class announcements", "Questions", "Instructor lounge" ], response.parsed_body.fetch("channels").pluck("name")
      get "/api/v1/channels/#{staff_channel.id}", headers: auth(user: staff_member)
      assert_response :ok
    end

    get "/api/v1/channels", headers: auth(user: unassigned_instructor)
    assert_response :ok
    assert_empty response.parsed_body.fetch("channels")

    get "/api/v1/channels", headers: auth(user: observer)
    assert_response :forbidden
    get "/api/v1/channels/#{staff_channel.id}", headers: auth(user: observer)
    assert_response :forbidden

    get "/api/v1/channels", headers: auth(school: @other, user: @admin)
    assert_response :ok
    assert_empty response.parsed_body.fetch("channels")
  end

  test "flags missing and conflicting chat defaults in template setup instead of silently skipping" do
    missing_template = create_template(defaults: @defaults.merge(chat: []))
    create_draft(missing_template, client_request_id: "missing-chat-draft", name: "No chat draft")
    assert_response :created
    OpenapiContract.validate_request!(request)
    missing_setup = response.parsed_body.dig("clone", "class_setup")
    assert_empty missing_setup.dig("chat", "channels")
    assert_equal [ "missing_defaults" ], missing_setup.dig("chat", "issues").pluck("code")
    assert_includes missing_setup.fetch("setup_needed").pluck("key"), "chat:missing"

    conflict_template = create_template(defaults: @defaults.merge(chat: [
      { key: "team-a", label: "Team", visibility: "cohort" },
      { key: "team-b", label: "Team", visibility: "staff" },
      { key: "qa-1", label: "Q&A", visibility: "cohort" },
      { key: "qa-2", label: "Q&A", visibility: "cohort" },
      { key: "staff", label: "Mentors", visibility: "staff" }
    ]))
    create_draft(conflict_template, client_request_id: "conflict-chat-draft", name: "Conflict chat draft")
    assert_response :created
    OpenapiContract.validate_request!(request)
    conflict_setup = response.parsed_body.dig("clone", "class_setup")
    conflict_cohort = Cohort.find(response.parsed_body.dig("clone", "id"))
    assert_not conflict_cohort.class_setup_snapshot.key?("chat_issues")
    assert_equal %w[applied_defaults confirmed_staff dates meetings setup_needed source time_zone],
      conflict_cohort.class_setup_snapshot.keys.sort
    assert_equal [ "Q&A", "Mentors" ], conflict_setup.dig("chat", "channels").pluck("name")
    assert_equal %w[cohort staff_only], conflict_setup.dig("chat", "channels").pluck("visibility")
    assert_equal %w[duplicate_name_visibility_conflict duplicate_name], conflict_setup.dig("chat", "issues").pluck("code")
    assert_includes conflict_setup.fetch("setup_needed").pluck("key"), "chat:conflict:team-a"
    assert_includes conflict_setup.fetch("setup_needed").pluck("key"), "chat:duplicate:qa-2"

    # Replaying leaves the exact same conversations and review issues without duplicates.
    assert_no_difference [ "Cohort.count", "Workspace.count", "Channel.count" ] do
      create_draft(conflict_template, client_request_id: "conflict-chat-draft", name: "Conflict chat draft")
      assert_response :ok
      assert_equal true, response.parsed_body.fetch("replayed")
      assert_equal [ "Q&A", "Mentors" ], response.parsed_body.dig("clone", "class_setup", "chat", "channels").pluck("name")
      assert_equal %w[duplicate_name_visibility_conflict duplicate_name],
        response.parsed_body.dig("clone", "class_setup", "chat", "issues").pluck("code")
    end
  end

  test "ordinary cohort creation retains its single default conversation even when class templates are enabled" do
    post "/api/v1/cohorts", params: {
      name: "Standard cohort", curriculum_id: @curriculum.id,
      start_date: (LearningCalendar.today(school_id: @school.id) + 15).iso8601
    }, headers: auth, as: :json
    assert_response :created

    cohort = Cohort.find(response.parsed_body.dig("cohort", "id"))
    assert_equal [ "Class Chat" ], cohort.workspace.channels.pluck(:name)
    assert_equal [ "cohort" ], cohort.workspace.channels.pluck(:visibility)
  end

  test "self-paced drafts report peer-space review issue without flipping opt-in while guided drafts allow learner access" do
    SchoolCommunityPolicy.create!(
      school: @school, version: "2026-12-01",
      privacy_url: "https://template-school.example.test/privacy",
      terms_url: "https://template-school.example.test/terms",
      deletion_url: "https://template-school.example.test/account-deletion"
    )
    guided_student = member(@school, :student, "guided-learner")
    self_paced_student = member(@school, :student, "self-paced-learner")
    [ guided_student, self_paced_student ].each do |participant|
      post "/api/v1/community_policy/accept", params: { accepted: true, version: "2026-12-01" },
        headers: auth(user: participant), as: :json
      assert_response :ok
    end

    base = @defaults.merge(sessions: [], meetings: nil, roles: [], date_inputs: [], require_end_date: false)
    guided_template = create_template(defaults: base.merge(course_delivery: "guided"))
    create_draft(guided_template, client_request_id: "guided-chat-draft", name: "Guided Chat Draft")
    assert_response :created
    guided_setup = response.parsed_body.dig("clone", "class_setup")
    assert_empty guided_setup.dig("chat", "issues")
    guided_cohort = Cohort.find(response.parsed_body.dig("clone", "id"))
    guided_cohort.enrollments.create!(school_id: @school.id, user: guided_student, status: :active)
    guided_channel = guided_cohort.workspace.channels.find_by!(name: "Announcements")

    get "/api/v1/channels", headers: auth(user: guided_student)
    assert_response :ok
    assert_equal [ "Announcements" ], response.parsed_body.fetch("channels").pluck("name")
    get "/api/v1/channels/#{guided_channel.id}", headers: auth(user: guided_student)
    assert_response :ok

    self_paced_template = create_template(defaults: base.merge(course_delivery: "self_paced"))
    create_draft(self_paced_template, client_request_id: "self-paced-chat-draft", name: "Self-paced Chat Draft")
    assert_response :created
    OpenapiContract.validate_request!(request)
    self_paced_setup = response.parsed_body.dig("clone", "class_setup")
    assert_equal [ "self_paced_peer_space_disabled" ], self_paced_setup.dig("chat", "issues").pluck("code")
    assert_includes self_paced_setup.fetch("setup_needed").pluck("key"), "chat:self_paced_peer_space"

    self_paced_cohort = Cohort.find(response.parsed_body.dig("clone", "id"))
    assert_nil self_paced_cohort.settings.dig("features", "self_paced_peer_space")
    assert_not self_paced_cohort.class_setup_snapshot.key?("chat_issues")
    self_paced_cohort.enrollments.create!(school_id: @school.id, user: self_paced_student, status: :active)
    self_paced_channel = self_paced_cohort.workspace.channels.find_by!(name: "Announcements")
    self_paced_staff_channel = self_paced_cohort.workspace.channels.find_by!(name: "Teaching team")

    get "/api/v1/channels", headers: auth(user: self_paced_student)
    assert_response :ok
    assert_empty response.parsed_body.fetch("channels")
    get "/api/v1/channels/#{self_paced_channel.id}", headers: auth(user: self_paced_student)
    assert_response :forbidden

    @school_settings.update!(features: @school_settings.features.merge("self_paced_peer_space" => true))
    self_paced_cohort.update!(settings: self_paced_cohort.settings.deep_merge("features" => { "self_paced_peer_space" => true }))

    get "/api/v1/channels", headers: auth(user: self_paced_student)
    assert_response :ok
    assert_equal [ "Announcements" ], response.parsed_body.fetch("channels").pluck("name")
    get "/api/v1/channels/#{self_paced_channel.id}", headers: auth(user: self_paced_student)
    assert_response :ok
    get "/api/v1/channels/#{self_paced_staff_channel.id}", headers: auth(user: self_paced_student)
    assert_response :forbidden
    assert_empty ClassTemplateCohortSetup.summary(self_paced_cohort).dig(:chat, :issues)
  end

  test "pre-cutover receipt replay idempotently provisions missing Class chat conversations" do
    template = create_template
    create_draft(template, client_request_id: "pre-cutover-replay", name: "Pre-cutover Draft")
    assert_response :created
    cohort = Cohort.find(response.parsed_body.dig("clone", "id"))

    # Simulate a B3-01-created draft with configured chat defaults, a receipt, and no workspace yet.
    cohort.workspace.destroy!
    assert_nil cohort.reload.workspace

    pre_summary = ClassTemplateCohortSetup.summary(cohort)
    assert_empty pre_summary.dig(:chat, :channels)
    assert_equal [ "not_provisioned" ], pre_summary.dig(:chat, :issues).pluck("code")
    assert_includes pre_summary.fetch(:setup_needed).pluck("key"), "chat:not_provisioned"

    assert_difference "Workspace.count", 1 do
      assert_difference "Channel.count", 2 do
        create_draft(template, client_request_id: "pre-cutover-replay", name: "Pre-cutover Draft")
        assert_response :ok
        OpenapiContract.validate_request!(request)
      end
    end

    assert_equal true, response.parsed_body.fetch("replayed")
    assert_equal [ "Announcements", "Teaching team" ], response.parsed_body.dig("clone", "class_setup", "chat", "channels").pluck("name")
    assert_equal %w[cohort staff_only], response.parsed_body.dig("clone", "class_setup", "chat", "channels").pluck("visibility")
    assert_empty response.parsed_body.dig("clone", "class_setup", "chat", "issues")

    assert_no_difference [ "Cohort.count", "Workspace.count", "Channel.count" ] do
      create_draft(template, client_request_id: "pre-cutover-replay", name: "Pre-cutover Draft")
      assert_response :ok
      assert_equal true, response.parsed_body.fetch("replayed")
    end
  end

  test "DM-created empty workspace before replay gets provisioned, while later replay preserves deleted provisioned channels" do
    template = create_template
    create_draft(template, client_request_id: "dm-empty-ws-replay", name: "DM Pre-cutover Draft")
    assert_response :created
    cohort = Cohort.find(response.parsed_body.dig("clone", "id"))

    # Simulate a pre-cutover draft with no workspace yet, followed by a DM recipient lookup creating an empty workspace.
    cohort.workspace.destroy!
    assert_nil cohort.reload.workspace

    assert_difference "Workspace.count", 1 do
      assert_no_difference "Channel.count" do
        get "/api/v1/direct_conversations/available_users", params: { cohort_id: cohort.id }, headers: auth
        assert_response :ok
      end
    end
    assert_not_nil cohort.reload.workspace
    assert_equal 0, cohort.workspace.channels.count

    # Replay detects unfinished setup on the empty workspace and provisions the snapshot conversations.
    assert_no_difference [ "Cohort.count", "Workspace.count" ] do
      assert_difference "Channel.count", 2 do
        create_draft(template, client_request_id: "dm-empty-ws-replay", name: "DM Pre-cutover Draft")
        assert_response :ok
        OpenapiContract.validate_request!(request)
      end
    end
    assert_equal true, response.parsed_body.fetch("replayed")
    assert_equal [ "Announcements", "Teaching team" ], response.parsed_body.dig("clone", "class_setup", "chat", "channels").pluck("name")
    assert_equal %w[cohort staff_only], response.parsed_body.dig("clone", "class_setup", "chat", "channels").pluck("visibility")
    assert_empty response.parsed_body.dig("clone", "class_setup", "chat", "issues")

    # After an admin deliberately deletes one provisioned channel, a later replay does not recreate it and reports the issue.
    cohort.workspace.channels.find_by!(name: "Teaching team").destroy!
    assert_no_difference [ "Cohort.count", "Workspace.count", "Channel.count" ] do
      create_draft(template, client_request_id: "dm-empty-ws-replay", name: "DM Pre-cutover Draft")
      assert_response :ok
      OpenapiContract.validate_request!(request)
    end
    assert_equal true, response.parsed_body.fetch("replayed")
    assert_equal [ "Announcements" ], cohort.workspace.channels.reload.ordered.pluck(:name)
    assert_equal [ "Announcements" ], response.parsed_body.dig("clone", "class_setup", "chat", "channels").pluck("name")
    assert_equal [ "missing_channel" ], response.parsed_body.dig("clone", "class_setup", "chat", "issues").pluck("code")
    assert_equal [ "Teaching team" ], response.parsed_body.dig("clone", "class_setup", "chat", "issues").pluck("label")
    assert_includes response.parsed_body.dig("clone", "class_setup", "setup_needed").pluck("key"), "chat:missing:staff"
  end

  test "pre-cutover workspace with only generic default gets provisioned on replay without overriding deliberate edits" do
    template = create_template
    create_draft(template, client_request_id: "generic-default-replay", name: "Generic Default Draft")
    assert_response :created
    cohort = Cohort.find(response.parsed_body.dig("clone", "id"))

    # Simulate a pre-cutover workspace that received the generic default "Class Chat" before template provisioning.
    cohort.workspace.channels.destroy_all
    cohort.workspace.ensure_default_channels!
    assert_equal [ "Class Chat" ], cohort.workspace.channels.reload.pluck(:name)

    assert_no_difference [ "Cohort.count", "Workspace.count" ] do
      assert_difference "Channel.count", 2 do
        create_draft(template, client_request_id: "generic-default-replay", name: "Generic Default Draft")
        assert_response :ok
      end
    end
    assert_equal [ "Class Chat", "Announcements", "Teaching team" ], cohort.workspace.channels.reload.ordered.pluck(:name)

    # When a snapshot itself includes "Class Chat" and the admin deletes the other conversation, replay preserves the deletion.
    named_default_template = create_template(defaults: @defaults.merge(chat: [
      { key: "general", label: "Class Chat", visibility: "cohort" },
      { key: "staff", label: "Teaching team", visibility: "staff" }
    ]))
    create_draft(named_default_template, client_request_id: "snapshot-class-chat-replay", name: "Snapshot Class Chat Draft")
    assert_response :created
    named_cohort = Cohort.find(response.parsed_body.dig("clone", "id"))
    named_cohort.workspace.channels.find_by!(name: "Teaching team").destroy!

    assert_no_difference [ "Cohort.count", "Workspace.count", "Channel.count" ] do
      create_draft(named_default_template, client_request_id: "snapshot-class-chat-replay", name: "Snapshot Class Chat Draft")
      assert_response :ok
    end
    assert_equal [ "Class Chat" ], named_cohort.workspace.channels.reload.ordered.pluck(:name)
    assert_equal [ "missing_channel" ], response.parsed_body.dig("clone", "class_setup", "chat", "issues").pluck("code")

    # When an admin replaces snapshot channels with a custom non-default channel, replay leaves it alone and reports issues.
    named_cohort.workspace.channels.destroy_all
    named_cohort.workspace.channels.create!(school_id: @school.id, cohort_id: named_cohort.id, name: "Custom Lounge", visibility: :cohort, status: :active, position: 0)
    assert_no_difference [ "Cohort.count", "Workspace.count", "Channel.count" ] do
      create_draft(named_default_template, client_request_id: "snapshot-class-chat-replay", name: "Snapshot Class Chat Draft")
      assert_response :ok
    end
    assert_equal [ "Custom Lounge" ], named_cohort.workspace.channels.reload.ordered.pluck(:name)
    assert_equal %w[missing_channel missing_channel], response.parsed_body.dig("clone", "class_setup", "chat", "issues").pluck("code")
  end

  private

  def member(school, role, key, state: :active)
    user = User.create!(clerk_id: "template-#{key}", email: "template-#{key}@example.test", role: :admin, first_name: key.capitalize)
    school.school_memberships.create!(user: user, role: role, state: state)
    user
  end

  def create_template(defaults: @defaults)
    post "/api/v1/class_templates", params: { name: "Foundations template", curriculum_id: @curriculum.id, defaults: defaults },
      headers: auth, as: :json
    assert_response :created
    response.parsed_body.fetch("template")
  end

  def create_draft(template, headers: auth, **attributes)
    options = { name: "A new draft", client_request_id: "draft-request", start_date: (LearningCalendar.today(school_id: @school.id) + 30).iso8601 }
    post "/api/v1/class_templates/#{template.fetch('id')}/cohorts", params: options.merge(attributes), headers: headers, as: :json
  end

  def auth(school: @school, user: @admin)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => school.slug }
  end
end

class ClassTemplatesConcurrencyTest < ActiveSupport::TestCase
  include NonTransactionalTestCleanup
  self.use_transactional_tests = false

  setup do
    @previous_activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "draft-race-school"
    @school = School.create!(slug: "draft-race-school", name: "Draft Race School", time_zone: "Australia/Brisbane")
    @actor = User.create!(email: "draft-race-admin@example.test", clerk_id: "draft-race-admin", role: :admin)
    @school.school_memberships.create!(user: @actor, role: :admin, state: :active)
    SchoolSetting.create!(school_id: @school.id, features: { "class_templates" => true })
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Draft Race Curriculum")
    @template = ClassTemplate.create!(school: @school, curriculum: @curriculum, created_by: @actor,
      template_key: SecureRandom.uuid, version: 1, name: "Draft Race Setup",
      defaults: ClassTemplateDefaults.new({
        "course_delivery" => "guided",
        "chat" => [
          { "key" => "general", "label" => "Announcements", "visibility" => "cohort" },
          { "key" => "staff", "label" => "Teaching team", "visibility" => "staff" }
        ]
      }, modules: []).call)
    @options = { "client_request_id" => "concurrent-template-draft", "name" => "Concurrent draft",
      "start_date" => (LearningCalendar.today(school_id: @school.id) + 30).iso8601 }
  end

  teardown do
    finish_test_threads(@workers)
    if @school
      Cohort.where(school_id: @school.id).find_each(&:destroy!)
      AuthoringClone.where(school_id: @school.id).delete_all
      ClassTemplate.where(school_id: @school.id).delete_all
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

  test "concurrent template requests commit only one draft and one durable receipt" do
    entered = Queue.new
    release = Queue.new
    @workers = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true) do
          context = SchoolContext.for_school(@actor, @school.id)
          entered << true
          raise "Concurrent request barrier timed out" unless release.pop(timeout: 10)

          AuthoringCloneService.new(user: @actor, context: context, kind: "class_template",
            source_id: @template.id, attributes: @options).call
        end
      end
    end
    2.times { assert entered.pop(timeout: 10) }
    2.times { release << true }

    results = @workers.map do |worker|
      assert worker.join(15), "Concurrent request did not finish"
      worker.value
    end
    assert_equal [ false, true ], results.map(&:replayed).sort_by { |value| value ? 1 : 0 }
    assert_equal 1, results.map { |result| result.record.id }.uniq.size
    assert_equal 1, Cohort.where(school_id: @school.id, class_template_id: @template.id).count
    assert_equal 1, AuthoringClone.where(school_id: @school.id, client_request_id: @options.fetch("client_request_id")).count
    cohort = Cohort.find_by!(school_id: @school.id, class_template_id: @template.id)
    assert_equal 1, Workspace.where(cohort_id: cohort.id).count
    assert_equal [ "Announcements", "Teaching team" ], cohort.workspace.channels.ordered.pluck(:name)
    assert_equal %w[cohort staff_only], cohort.workspace.channels.ordered.pluck(:visibility)
  end
end
