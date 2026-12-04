require "test_helper"

class CohortScheduleSetupTest < ActionDispatch::IntegrationTest
  setup do
    @environment = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "CALENDAR_FEED_ORIGIN", "PUBLIC_FRONTEND_URL")
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      { "sub" => token, "email" => User.find_by!(clerk_id: token).email, "iss" => "https://test.clerk.invalid" }
    end
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "schedule-setup", name: "Schedule Setup School", time_zone: "America/Chicago")
    @other = School.create!(slug: "schedule-setup-other", name: "Another School", time_zone: "America/Chicago")
    ENV.update("ACTIVE_SCHOOL_SLUGS" => "#{@school.slug},#{@other.slug}", "CALENDAR_FEED_ORIGIN" => "https://calendar.example.test",
      "PUBLIC_FRONTEND_URL" => "https://class.example.test")
    @features = { "class_templates" => true, "calendar_subscriptions" => true }
    @settings = SchoolSetting.create!(school_id: @school.id, features: @features)
    SchoolSetting.create!(school_id: @other.id, features: @features)
    @admin = member("admin", :admin)
    @other.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @teacher = member("instructor", :instructor)
    @unassigned = member("unassigned", :instructor)
    @student = member("student", :student)
    @observer = member("observer", :observer)
    ObserverAcknowledgement.create!(school: @school, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    curriculum = Curriculum.create!(school_id: @school.id, name: "Synthetic curriculum", status: :active)
    @starts = 4.days.from_now.change(usec: 0)
    @ends = @starts + 1.hour
    @snapshot = { "time_zone" => @school.time_zone, "meetings" => { "duration_minutes" => 25, "weeks" => 4,
      "max_student_changes" => 2, "reschedule_cutoff_hours" => 12, "timezone" => @school.time_zone } }
    @cohort = Cohort.create!(school_id: @school.id, curriculum: curriculum, name: "Synthetic cohort", status: :active,
      start_date: 1.day.ago.to_date, end_date: 30.days.from_now.to_date, class_setup_snapshot: @snapshot)
    @assignment = @cohort.cohort_instructor_assignments.create!(user: @teacher)
    @cohort.enrollments.create!(user: @student, status: :active)
    @live = create_draft("Draft practice class", "live_class", starts_at: @starts, ends_at: @ends, recurrence: "weekly")
    @office = create_draft("Draft help session", "office_hours")
    @base = "/api/v1/cohorts/#{@cohort.id}"
    @setup = "#{@base}/schedule_setup"
    @join = { meeting_url: "https://meet.example.test/fresh", verified: true }
  end

  teardown do
    %w[ACTIVE_SCHOOL_SLUGS CALENDAR_FEED_ORIGIN PUBLIC_FRONTEND_URL].each { |key| ENV[key] = @environment[key] }
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "only eligible staff get drafts and learners see sessions only after activation" do
    get @setup
    assert_response :unauthorized
    [ @student, @observer, @unassigned ].each do |user|
      get @setup, headers: auth(user)
      assert_response :forbidden
    end

    get @setup, headers: auth(@teacher)
    assert_response :ok
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal [ @live.id, @office.id ], response.parsed_body.fetch("sessions").pluck("id")
    assert_nil response.parsed_body.fetch("meetings")
    refute_match(/meeting_url|host_id/, response.body)

    get "#{@base}/office_hours", headers: auth(@student)
    assert_response :ok
    assert_empty response.parsed_body.fetch("office_hours")
    get "/api/v1/dashboard", headers: auth(@student)
    assert_response :ok
    refute_includes response.body, @live.title
    refute_includes response.body, @office.title
    get "#{@base}/home", headers: auth(@student)
    assert_response :ok
    refute_includes response.body, @live.title
    refute_includes response.body, @office.title
    get "/api/v1/private_meetings", headers: auth(@student)
    assert_response :ok
    assert_empty response.parsed_body.fetch("cohorts")

    get "/api/v1/calendar_subscription", headers: auth(@student)
    generation = response.parsed_body.fetch("generation")
    post "/api/v1/calendar_subscription", params: { generation: generation }, headers: auth(@student), as: :json
    assert_response :created
    feed = URI(response.parsed_body.fetch("url")).request_uri
    get feed
    assert_response :ok
    refute_includes response.body, "BEGIN:VEVENT"

    activate(@live)
    assert_response :ok
    get "#{@base}/office_hours", headers: auth(@student)
    assert_response :ok
    assert_equal [ @live.title ], response.parsed_body.fetch("office_hours").pluck("title")
    get feed
    assert_response :ok
    assert_includes response.body, @live.title
    refute_includes response.body, @office.title
    refute_includes response.body, @join.fetch(:meeting_url)
  end

  test "removing an activated live class with attendance keeps the event and marks" do
    activate(@live)
    event = @live.reload.activated_event
    mark = AttendanceRecord.create!(school: @school, cohort: @cohort, office_hour: event, user: @student,
      enrollment: @cohort.enrollments.find_by!(user: @student), marked_by: @teacher, occurrence_starts_at: event.starts_at, status: :present)

    delete "#{@base}/office_hours/#{event.id}", headers: auth
    assert_response :no_content
    assert_not event.reload.active?
    assert_equal event.id, @live.reload.activated_event_id
    assert mark.reload.present?
    assert_no_difference "OfficeHour.count" do
      activate(@live)
      assert_response :ok
      assert_equal event.id, response.parsed_body.fetch("office_hour_id")
    end
    refute event.reload.active?
  end

  test "fresh verified URL, rebased times and idempotent activation" do
    assert_no_difference "OfficeHour.count" do
      [
        { verified: true }, @join.merge(verified: "true"),
        @join.merge(meeting_url: "javascript:alert(1)"), @join.merge(meeting_url: "https:///no-host")
      ].each do |attributes|
        activate(@live, **attributes)
        assert_response :unprocessable_entity
      end
    end

    assert_difference "OfficeHour.count" do
      activate(@live, **@join.merge(starts_at: (@starts + 1.day).iso8601))
      assert_response :ok
      OpenapiContract.validate_request!(request)
      id = response.parsed_body.fetch("office_hour_id")
      activate(@live, **@join.merge(meeting_url: "https://meet.example.test/retry"))
      assert_response :ok
      assert_equal id, response.parsed_body.fetch("office_hour_id")
    end
    event = @live.reload.activated_event
    assert_equal [ @starts, @ends, "weekly", "live_class", @teacher.id, @school.id, @school.time_zone, @join.fetch(:meeting_url) ],
      [ event.starts_at, event.ends_at, event.recurrence, event.event_kind, event.created_by_id, event.school_id, event.timezone, event.meeting_url ]

    delete "#{@setup}/sessions/#{@live.id}", headers: auth
    assert_response :conflict
    assert event.reload.active?
    delete "#{@base}/office_hours/#{event.id}", headers: auth
    assert_response :no_content
    assert_not CohortSetupSessionDraft.exists?(@live.id)
    assert_not OfficeHour.exists?(event.id)
    activate(@live)
    assert_response :not_found
  end

  test "missing times require a valid pair and a separate untouched draft can be removed" do
    [ @join, @join.merge(starts_at: @starts.iso8601), @join.merge(starts_at: @ends.iso8601, ends_at: @starts.iso8601) ].each do |attributes|
      activate(@office, **attributes)
      assert_response :unprocessable_entity
    end
    assert_nil @office.reload.activated_event_id

    activate(@office, **@join.merge(starts_at: @starts.iso8601, ends_at: @ends.iso8601))
    assert_response :ok
    assert @office.reload.activated_event.event_kind_office_hours?
    assert_equal [ @starts, @ends ], [ @office.starts_at, @office.ends_at ]

    assert_no_difference "OfficeHour.count" do
      assert_difference "CohortSetupSessionDraft.count", -1 do
        delete "#{@setup}/sessions/#{@live.id}", headers: auth(@teacher)
        assert_response :no_content
      end
    end
    delete "#{@setup}/sessions/#{@live.id}", headers: auth
    assert_response :not_found
  end

  test "Meetings defaults are hostless until admin activation with an eligible assigned host" do
    get @setup, headers: auth
    assert_response :ok
    pending = response.parsed_body.fetch("meetings")
    assert_equal [ @teacher.id ], pending.fetch("eligible_hosts").pluck("id")
    assert_equal @snapshot.fetch("meetings"), pending.fetch("defaults")
    refute_match(/meeting_url|instructor_id/, pending.fetch("defaults").to_json)

    assert_no_difference "PrivateMeetingConfig.count" do
      configure(@teacher, actor: @teacher)
      assert_response :forbidden
      [ @admin, @unassigned, @student, member("foreign", :instructor, school: @other) ].each do |host|
        configure(host)
        assert_response :forbidden
        assert_equal "Instructor is not assigned to this cohort", response.parsed_body.fetch("error")
      end
    end

    assert_difference "PrivateMeetingConfig.count" do
      configure(@teacher)
      assert_response :created
      OpenapiContract.validate_request!(request)
    end
    config = @cohort.reload.private_meeting_config
    assert config.enabled?
    assert_equal @teacher, config.instructor
    assert_equal @snapshot.fetch("meetings"), config.attributes.slice(*@snapshot.fetch("meetings").keys)
    assert_equal @snapshot, @cohort.class_setup_snapshot
    assert_empty config.private_meeting_slots
    configure(@teacher)
    assert_response :conflict
    get @setup, headers: auth
    assert_nil response.parsed_body.fetch("meetings")
  end

  test "pending and processing accounts keep ordinary eligibility; completed accounts cannot host" do
    deletion = DataDeletionRequest.create!(user: @teacher, status: :pending)
    activate(@live)
    assert_response :ok
    configure(@teacher)
    assert_response :created
    @cohort.reload.private_meeting_config.destroy!

    deletion.update!(status: :processing)
    configure(@teacher)
    assert_response :created
    @cohort.reload.private_meeting_config.destroy!

    deletion.update!(status: :completed, retention_note: "Synthetic account processing completed")
    get @setup, headers: auth
    assert_empty response.parsed_body.dig("meetings", "eligible_hosts")
    get @setup, headers: auth(@teacher)
    assert_response :forbidden
    assert_equal "Session host is unavailable", response.parsed_body.fetch("error")
    assert_no_difference "CohortSetupSessionDraft.count" do
      delete "#{@setup}/sessions/#{@office.id}", headers: auth(@teacher)
      assert_response :forbidden
      assert_equal "Session host is unavailable", response.parsed_body.fetch("error")
    end
    activate(@office)
    assert_response :forbidden
    assert_equal "Session host is unavailable", response.parsed_body.fetch("error")
    configure(@teacher)
    assert_response :forbidden
    assert_equal "Instructor is not assigned to this cohort", response.parsed_body.fetch("error")
    assert_nil @cohort.reload.private_meeting_config
  end

  test "revoked and cross-school members cannot change setup" do
    get @setup, headers: auth(school: @other)
    assert_response :not_found
    post "#{@setup}/sessions/#{@live.id}/activate", params: @join, headers: auth(school: @other), as: :json
    assert_response :not_found

    post "#{@setup}/sessions/#{@live.id}/activate", params: @join, headers: auth(@observer), as: :json
    assert_response :forbidden
    delete "#{@setup}/sessions/#{@live.id}", headers: auth(@unassigned)
    assert_response :forbidden

    @school.school_memberships.find_by!(user: @teacher).update!(state: :revoked)
    configure(@teacher)
    assert_response :forbidden
    assert_equal "Instructor is not assigned to this cohort", response.parsed_body.fetch("error")
    post "/api/v1/staff/private_meeting_configs", params: { cohort_id: @cohort.id }, headers: auth, as: :json
    assert_response :bad_request
    post "/api/v1/staff/private_meeting_configs", params: { cohort_id: @cohort.id, instructor_id: @teacher.id },
      headers: auth(school: @other), as: :json
    assert_response :not_found
    @cohort.update!(status: :completed)
    configure(@teacher)
    assert_response :unprocessable_entity
  end

  test "switch off leaves ordinary office hours, live classes and Meetings alone" do
    @settings.update!(features: @features.merge("class_templates" => false))
    get @setup, headers: auth
    assert_response :forbidden
    activate(@live)
    assert_response :forbidden
    delete "#{@setup}/sessions/#{@live.id}", headers: auth
    assert_response :forbidden
    configure(@teacher)
    assert_response :forbidden
    %w[live_class office_hours].each do |kind|
      post "#{@base}/office_hours", params: { title: "Regular session", event_kind: kind, starts_at: @starts.iso8601,
        ends_at: @ends.iso8601, meeting_url: "https://meet.example.test/regular" }, headers: auth(@teacher), as: :json
      assert_response :created
    end
    configure(@teacher, activate_defaults: false)
    assert_response :created
    assert_equal 60, @cohort.reload.private_meeting_config.duration_minutes
    assert_empty @cohort.cohort_setup_session_drafts.where.not(activated_event_id: nil)
  end

  test "office hours disabled for the cohort hides drafts and blocks activation without hiding Meetings" do
    @cohort.update!(settings: { "features" => { "office_hours" => false } })

    get @setup, headers: auth
    assert_response :ok
    assert_empty response.parsed_body.fetch("sessions")
    assert_equal [ @teacher.id ], response.parsed_body.dig("meetings", "eligible_hosts").pluck("id")

    assert_no_difference "OfficeHour.count" do
      activate(@live)
      assert_response :forbidden
      assert_equal "feature_disabled", response.parsed_body.fetch("code")
      assert_equal "office_hours", response.parsed_body.fetch("feature")
    end
    assert_nil @live.reload.activated_event_id
  end

  test "legacy unscoped access cannot open or mutate schedule setup" do
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    get @setup, headers: auth
    assert_response :forbidden
    activate(@live, actor: @admin)
    assert_response :forbidden
    delete "#{@setup}/sessions/#{@live.id}", headers: auth
    assert_response :forbidden
  end

  private

  def member(label, role, school: @school)
    user = User.create!(clerk_id: "schedule-setup-#{label}", email: "schedule-setup-#{label}@example.test", role: role == :observer ? :student : role)
    school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def auth(user = @admin, school: @school)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => school.slug }
  end

  def create_draft(title, event_kind, starts_at: nil, ends_at: nil, recurrence: "once")
    @cohort.cohort_setup_session_drafts.create!(school: @school, created_by: @admin, title: title, event_kind: event_kind,
      recurrence: recurrence, starts_at: starts_at, ends_at: ends_at)
  end

  def activate(draft, actor: @teacher, **attributes)
    post "#{@setup}/sessions/#{draft.id}/activate", params: attributes.presence || @join, headers: auth(actor), as: :json
  end

  def configure(host, actor: @admin, activate_defaults: true)
    post "/api/v1/staff/private_meeting_configs", params: { cohort_id: @cohort.id, instructor_id: host.id, activate_defaults: activate_defaults },
      headers: auth(actor), as: :json
  end
end
