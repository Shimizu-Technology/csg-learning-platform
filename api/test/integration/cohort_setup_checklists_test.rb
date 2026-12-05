require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"

class CohortSetupChecklistsTest < ActionDispatch::IntegrationTest
  include QueryCounter

  setup do
    @environment = ENV.to_h
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      { "sub" => token, "email" => User.find_by!(clerk_id: token).email, "iss" => "https://test.clerk.invalid", "email_verified" => true }
    end
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "checklist-school", name: "Checklist School", time_zone: "America/Chicago")
    @other = School.create!(slug: "checklist-other", name: "Other Checklist School", time_zone: "America/Chicago")
    ENV.update("ACTIVE_SCHOOL_SLUGS" => "#{@school.slug},#{@other.slug}",
      "PUBLIC_FRONTEND_URL" => "https://learn.example.test",
      "RESEND_API_KEY" => "re_fake", "RESEND_FROM_EMAIL" => "Invitations <sender@example.test>")
    @setting = SchoolSetting.create!(school_id: @school.id, features: { "class_templates" => true })
    SchoolSetting.create!(school_id: @other.id, features: { "class_templates" => true })
    SchoolCommunityPolicy.create!(school: @school, version: "test-v1", privacy_url: "https://school.example.test/privacy",
      terms_url: "https://school.example.test/terms", deletion_url: "https://school.example.test/delete")
    @admin = member("admin", :admin)
    @other.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @teacher = member("teacher", :instructor)
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Synthetic curriculum", status: :active)
    @mod = @curriculum.modules.create!(name: "Practice module", position: 0, day_offset: 0)
    @start = LearningCalendar.today(school_id: @school.id) + 20
  end

  teardown do
    ENV.replace(@environment)
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "current dates, required modules, staff and chat are projected from a template draft" do
    cohort = template_draft(staff: {}, phases: true)
    first = checklist(cohort)
    assert_equal %w[date:orientation end_date phase:practice:end phase:practice:start], first.fetch("dates").pluck("key").sort
    assert first.fetch("dates").all? { |row| row["date"].nil? }
    assert_not first.dig("curriculum", "ready")
    assert_equal [ { "id" => @mod.id, "name" => "Practice module" } ], first.dig("curriculum", "missing")
    assert_not first.fetch("staff_confirmed")
    assert_empty first.fetch("chat_issues")
    assert_equal({ "live_class" => 1, "office_hours" => 1 }, first.fetch("sessions"))
    assert_equal "needed", first.fetch("meetings")

    cohort.workspace.channels.find_by!(name: "Discussion").update!(status: :archived)
    assert_includes checklist(cohort).fetch("chat_issues").pluck("code"), "archived_conflict"
    cohort.workspace.channels.find_by!(name: "Discussion").update!(status: :active)

    dates = { "date:orientation" => @start.iso8601, "phase:practice:start" => @start.iso8601 }
    patch path(cohort), params: { dates: dates.merge("phase:practice:end" => (@start - 1).iso8601) }, headers: auth, as: :json
    assert_response :unprocessable_entity
    assert cohort.reload.class_setup_snapshot.dig("dates", "date:orientation").nil?

    queries = capture_queries do
      patch path(cohort), params: { dates: dates.merge("phase:practice:end" => (@start + 7).iso8601) }, headers: auth, as: :json
    end
    assert_response :ok
    locks = queries.filter_map { |sql| sql[/FROM "(schools|school_settings|users|cohorts)".*FOR NO KEY UPDATE/, 1] }
    assert_equal %w[schools school_settings users cohorts], locks
    OpenapiContract.validate_request!(request)
    assert response.parsed_body.fetch("dates").select { |row| row["editable"] }.all? { |row| row["date"].present? }
    patch "/api/v1/cohorts/#{cohort.id}", params: { end_date: (@start + 30).iso8601 }, headers: auth, as: :json
    assert_response :ok

    publish_content
    patch "/api/v1/cohorts/#{cohort.id}/module_access", params: { module_id: @mod.id, assigned: true, module_start_date: @mod.next_start_date_on_or_after(@start).iso8601 },
      headers: auth, as: :json
    assert_response :ok
    post "/api/v1/cohorts/#{cohort.id}/instructor_assignments", params: { user_id: @teacher.id }, headers: auth, as: :json
    assert_response :created

    ready = checklist(cohort)
    assert ready.fetch("dates").all? { |row| row["date"].present? }
    assert ready.dig("curriculum", "ready")
    assert ready.fetch("staff_confirmed")
    assert_empty ready.fetch("chat_issues")
    assert_equal %w[applied_defaults confirmed_staff dates meetings setup_needed source time_zone], cohort.reload.class_setup_snapshot.keys.sort
  end

  test "session activation and picking the Meetings host update the checklist" do
    cohort = template_draft
    assert checklist(cohort, user: @teacher).fetch("staff_confirmed")
    schedule = "/api/v1/cohorts/#{cohort.id}/schedule_setup"

    cohort.cohort_setup_session_drafts.order(:id).each do |draft|
      assert_equal 1, checklist(cohort).dig("sessions", draft.event_kind)
      post "#{schedule}/sessions/#{draft.id}/activate", params: { meeting_url: "https://meet.example.test/new", verified: true },
        headers: auth(@teacher), as: :json
      assert_response :ok
      assert_equal 0, checklist(cohort).dig("sessions", draft.event_kind)
    end

    assert_equal "needed", checklist(cohort).fetch("meetings")
    post "/api/v1/staff/private_meeting_configs", params: { cohort_id: cohort.id, instructor_id: @teacher.id, activate_defaults: true },
      headers: auth, as: :json
    assert_response :created
    assert_equal "ready", checklist(cohort).fetch("meetings")
  end

  test "date updates refuse a rollout disabled after the first check" do
    cohort = template_draft
    patch_after_school_lock(cohort) { @setting.update!(features: { "class_templates" => false }) }

    assert_response :not_found
    assert_nil cohort.reload.class_setup_snapshot.dig("dates", "date:orientation")
  end

  test "date updates refuse an admin whose account deletion just completed" do
    cohort = template_draft
    deletion = @admin.data_deletion_requests.create!
    deletion.update!(status: :processing)
    patch_after_school_lock(cohort) do
      deletion.update!(status: :completed, retention_note: "Synthetic deletion completed")
    end

    assert_response :forbidden
    assert_nil cohort.reload.class_setup_snapshot.dig("dates", "date:orientation")
  end

  test "live copies keep live setup and self-paced templates and copies omit it" do
    publish_content
    live = copy_from("program")
    assert_nil live.class_template_id
    assert_equal({ "live_class" => 1, "office_hours" => 1 }, checklist(live).fetch("sessions"))
    assert_equal "needed", checklist(live).fetch("meetings")
    assert_empty checklist(live).fetch("chat_issues")

    copy = copy_from("self_paced")
    module_key = "module:#{@mod.id}"
    refute_includes response.parsed_body.dig("clone", "class_setup", "setup_needed").pluck("key"), module_key
    refute_includes copy.class_setup_snapshot.fetch("setup_needed").pluck("key"), module_key
    assert_empty copy.cohort_module_schedules

    [ template_draft(delivery: "self_paced"), copy ].each do |cohort|
      assert_equal 2, cohort.cohort_setup_session_drafts.count
      row = checklist(cohort)
      assert_empty row.fetch("sessions")
      assert_nil row.fetch("meetings")
      assert_equal 0, row.dig("invitations", "total")
    end
    assert_equal({ "ready" => true, "missing" => [] }, checklist(copy).fetch("curriculum"))
  end

  test "existing self-paced snapshots with module warnings only require assignment" do
    publish_content
    copy = copy_from("self_paced")
    entry = { "key" => "module:#{@mod.id}", "label" => "#{@mod.name} release schedule" }
    snapshot = copy.class_setup_snapshot.merge("setup_needed" => [ entry ])
    copy.update!(class_setup_snapshot: snapshot)

    refute_includes ClassTemplateCohortSetup.summary(copy).fetch(:setup_needed).pluck("key"), entry.fetch("key")
    assert_equal({ "ready" => true, "missing" => [] }, checklist(copy).fetch("curriculum"))

    copy.update!(content_defaults: { @mod.id.to_s => { "assigned" => false } })
    summary = checklist(copy).fetch("curriculum")
    assert_not summary.fetch("ready")
    assert_equal [ { "id" => @mod.id, "name" => @mod.name } ], summary.fetch("missing")
  end

  test "real enrollment sends and school invitation redemption update the counts" do
    cohort = template_draft
    learner = member("invitee", :student, state: :pending)
    post "/api/v1/cohorts/#{cohort.id}/enrollments", params: { user_id: learner.id, send_invite: false }, headers: auth, as: :json
    assert_response :created
    assert_equal [ 0, 0, 1 ], checklist(cohort).fetch("invitations").values_at("invited", "accepted", "not_invited")

    service = Object.new
    redirect = nil
    service.define_singleton_method(:configured?) { true }
    service.define_singleton_method(:create_invitation) do |redirect_url:, **|
      redirect = redirect_url
      { success: true, url: "https://clerk.example.test/invite" }
    end
    ClerkInvitationService.stub(:new, service) do
      UserInviteEmailService.stub(:send_invite, true) do
        post "/api/v1/users/#{learner.id}/resend_invite", headers: auth
        assert_response :ok
        assert_equal "sent", response.parsed_body.dig("invitation", "status")
      end
    end
    token = URI.decode_www_form(URI.parse(redirect).query).to_h.fetch("invite")
    assert_equal [ 1, 0, 1 ], checklist(cohort).fetch("invitations").values_at("invited", "accepted", "pending")

    post "/api/v1/sessions", headers: auth(learner).merge("X-School-Invite" => token)
    assert_response :ok
    assert_equal [ 1, 1, 0 ], checklist(cohort).fetch("invitations").values_at("invited", "accepted", "pending")
  end

  test "only the school admin and assigned teaching staff can see rollout data" do
    cohort = template_draft
    get path(cohort)
    assert_response :unauthorized
    observer = member("observer", :observer)
    ObserverAcknowledgement.create!(school: @school, user: observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    [ observer, member("unassigned", :instructor), member("learner", :student) ].each do |user|
      get path(cohort), headers: auth(user)
      assert_response :forbidden
    end
    get path(cohort), headers: auth(school: @other)
    assert_response :not_found
    patch path(cohort), params: { dates: { "date:orientation" => @start.iso8601 } }, headers: auth(school: @other), as: :json
    assert_response :not_found
    patch path(cohort), params: { dates: { "date:orientation" => @start.iso8601 } }, headers: auth(@teacher), as: :json
    assert_response :forbidden
    patch path(cohort), params: { dates: { "end_date" => @start.iso8601 } }, headers: auth, as: :json
    assert_response :unprocessable_entity

    plain = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Ordinary cohort", start_date: @start)
    assert_legacy_checklist(plain)
    get "/api/v1/cohorts/#{cohort.id}", headers: auth
    assert_equal true, response.parsed_body.dig("cohort", "class_setup_available")
    @setting.update!(features: {})
    assert_legacy_checklist(cohort)
  end

  test "query count stays fixed as draft sessions, modules and the roster grow" do
    cohort = template_draft
    checklist(cohort)
    baseline = count_queries { checklist(cohort) }
    10.times do |index|
      cohort.enrollments.create!(user: member("roster-#{index}", :student, state: :pending))
      @curriculum.modules.create!(name: "Additional module #{index}", position: index + 1)
      cohort.cohort_setup_session_drafts.create!(school: @school, created_by: @admin, title: "Additional session #{index}",
        event_kind: "live_class", recurrence: "once")
    end
    assert_operator baseline, :<=, 30
    assert_equal baseline, count_queries { assert_equal 10, checklist(cohort).dig("invitations", "not_invited") }
  end

  test "switching off cohort email preserves the baseline checklist even with a saved email sequence" do
    cohort = template_draft
    baseline = checklist(cohort)
    refute baseline.key?("email")

    enable_cohort_email!
    assert_equal({ "configured" => false, "sender_ready" => true, "reply_to_configured" => true,
      "schedule" => "needs_review", "review_blocked" => true, "required_timing_issues" => 0, "open_delivery_issues" => 0,
      "personal_rules" => [] }, checklist(cohort).fetch("email"))
    save_email_sequence(cohort)
    assert checklist(cohort).dig("email", "configured")

    @setting.update!(features: { "class_templates" => true, "cohort_emails" => false })
    assert_equal baseline, checklist(cohort)
  end

  test "signers and sender readiness read current school state" do
    enable_cohort_email!
    cohort = template_draft
    save_email_sequence(cohort, signer_role: "lead_instructor")
    missing = checklist(cohort).fetch("email")
    assert missing.fetch("configured")
    refute missing.fetch("signers_ready")
    assert missing.fetch("review_blocked")

    CohortEmailRoleAssignment.create!(school: @school, cohort:, role_key: "lead_instructor", staff_user: @teacher)
    assert checklist(cohort).dig("email", "signers_ready")
    refute checklist(cohort).dig("email", "review_blocked")

    ENV["RESEND_FROM_EMAIL"] = "unverified@example.test"
    unready = checklist(cohort).fetch("email")
    refute unready.fetch("sender_ready")
    assert unready.fetch("configured")
    assert unready.fetch("reply_to_configured")
  end

  test "checklist reflects timeline approval and reapproval after a date edit" do
    enable_cohort_email!
    cohort = template_draft
    save_email_sequence(cohort)
    assert_equal "needs_review", checklist(cohort).dig("email", "schedule")

    get "/api/v1/cohorts/#{cohort.id}/email_timeline", headers: auth
    assert_response :ok
    review = response.parsed_body.slice("activation_version", "draft_fingerprint")
    post "/api/v1/cohorts/#{cohort.id}/email_schedule/approve", headers: auth, params: review, as: :json
    assert_response :ok
    assert_equal "approved", checklist(cohort).dig("email", "schedule")

    cohort.update!(start_date: @start + 1)
    assert_equal "needs_reapproval", checklist(cohort).dig("email", "schedule")
  end

  test "self-paced copies show configured purchase rules with no live setup" do
    enable_cohort_email!
    cohort = copy_from("self_paced")
    save_email_sequence(cohort, trigger: { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 })
    summary = checklist(cohort)
    assert_empty summary.fetch("sessions")
    assert_nil summary.fetch("meetings")
    assert_equal [ { "key" => "welcome-0", "name" => "Welcome 0", "event" => "purchase_fulfillment", "offset_days" => 3,
      "recipient_local" => true } ], summary.dig("email", "personal_rules")
  end

  test "authorized staff see email review and only admins see open delivery follow-ups" do
    enable_cohort_email!
    cohort = template_draft
    save_email_sequence(cohort, window: { "weekdays" => %w[monday], "start_minute" => 541, "end_minute" => 550 })
    CohortEmailAttentionItem.create!(school: @school, cohort:, dedupe_key: "open", reason_code: "required_delivery_failed")
    CohortEmailAttentionItem.create!(school: @school, cohort:, dedupe_key: "resolved", reason_code: "required_delivery_failed",
      resolved_at: Time.current)
    unrelated = template_draft
    CohortEmailAttentionItem.create!(school: @school, cohort: unrelated, dedupe_key: "other", reason_code: "required_delivery_failed")

    admin = checklist(cohort).fetch("email")
    teacher = checklist(cohort, user: @teacher).fetch("email")
    assert_equal 1, admin.fetch("open_delivery_issues")
    assert_equal 1, admin.fetch("required_timing_issues")
    assert_equal admin.except("open_delivery_issues"), teacher

    get path(cohort), headers: auth(member("email-unassigned", :instructor))
    assert_response :forbidden
    get path(cohort), headers: auth(school: @other)
    assert_response :not_found

    plain = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Ordinary email draft", start_date: @start)
    save_email_sequence(plain)
    assert_legacy_checklist(plain)
  end

  test "required timing issues include enabled required variants of optional templates" do
    enable_cohort_email!
    cohort = template_draft
    variant = { "key" => "access", "progress_filter" => "not_started", "enabled" => true,
      "category" => "required_logistics", "subject" => "Need help?", "body" => "Open the course." }
    config = save_email_sequence(cohort,
      window: { "weekdays" => %w[monday], "start_minute" => 541, "end_minute" => 550 },
      rules: { "category" => "optional", "variants" => [ variant ] })

    assert_equal 1, checklist(cohort).dig("email", "required_timing_issues")

    sequence = config.sequence_overrides.deep_dup
    sequence.fetch("entries").first.fetch("variant_overrides")["access"] = false
    config.update!(sequence_overrides: sequence)

    assert_equal 0, checklist(cohort).dig("email", "required_timing_issues")
  end

  test "email checklist query count stays flat as versions, signers, learners and delivery issues grow" do
    enable_cohort_email!
    cohort = template_draft
    cohort.enrollments.create!(user: member("email-learner", :student))
    CohortEmailRoleAssignment.create!(school: @school, cohort:, role_key: "lead_instructor", staff_user: @teacher)
    save_email_sequence(cohort, signer_role: "lead_instructor")
    checklist(cohort)
    small = count_queries { assert checklist(cohort).dig("email", "signers_ready") }
    8.times do |index|
      cohort.enrollments.create!(user: member("email-learner-#{index}", :student))
      CohortEmailAttentionItem.create!(school: @school, cohort:, dedupe_key: "open-#{index}", reason_code: "required_delivery_failed")
    end
    CohortEmailRoleAssignment.create!(school: @school, cohort:, role_key: "prework_instructor", staff_user: @admin)
    save_email_sequence(cohort, count: 10, signer_role: "lead_instructor", other_signer: "prework_instructor")
    assert_equal small, count_queries { assert_equal 8, checklist(cohort).dig("email", "open_delivery_issues") }
  end

  private

  def enable_cohort_email!
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    @setting.update!(features: @setting.features.merge("cohort_emails" => true), cohort_email_reply_to: "reply@example.test")
  end

  def save_email_sequence(cohort, count: 1, signer_role: "school", other_signer: signer_role, window: {}, trigger: nil, rules: {})
    trigger ||= { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 }
    entries = Array.new(count) do |index|
      key = "welcome-#{index}"
      template = CohortEmailTemplateVersion.find_or_create_by!(school: @school, template_key: key, version: 1) do |version|
        version.assign_attributes(name: "Welcome #{index}", subject: "Welcome", body: "Welcome to the course.",
          rules: { "trigger" => trigger, "signer_role_key" => index.even? ? signer_role : other_signer }.merge(rules))
      end
      { "key" => key, "template_key" => key, "template_version_id" => template.id, "variant_overrides" => {} }
    end
    config = CohortEmailConfiguration.find_or_initialize_by(school: @school, cohort:)
    config.update!(sequence_overrides: { "mode" => "custom", "entries" => entries, "omitted_keys" => [] }, send_window_override: window)
    config
  end

  def patch_after_school_lock(cohort)
    changed = false
    after_lock = lambda do |*, payload|
      next if changed || !payload[:sql].match?(/FROM "schools".*FOR NO KEY UPDATE/)

      changed = true
      yield
    end
    ActiveSupport::Notifications.subscribed(after_lock, "sql.active_record") do
      patch path(cohort), params: { dates: { "date:orientation" => @start.iso8601 } }, headers: auth, as: :json
    end
    assert changed, "Expected the request to acquire the school lock"
  end

  def member(label, role, state: :active)
    user = User.create!(clerk_id: "checklist-#{label}", email: "checklist-#{label}@example.test", role: role == :observer ? :student : role)
    @school.school_memberships.create!(user:, role:, state:)
    user
  end

  def auth(user = @admin, school: @school)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => school.slug }
  end

  def path(cohort)
    "/api/v1/cohorts/#{cohort.id}/setup_checklist"
  end

  def checklist(cohort, user: @admin)
    get path(cohort), headers: auth(user)
    assert_response :ok
    assert_equal "no-store", response.headers["Cache-Control"]
    response.parsed_body
  end

  def assert_legacy_checklist(cohort)
    get path(cohort), headers: auth
    assert_response :not_found
    get "/api/v1/cohorts/#{cohort.id}", headers: auth
    assert_response :ok
    refute response.parsed_body.fetch("cohort").key?("class_setup_available")
  end

  def publish_content
    lesson = @mod.lessons.create!(title: "Published practice", position: 0, published: true)
    lesson.content_blocks.create!(block_type: :text, position: 0)
  end

  def template_draft(delivery: "program", staff: { teacher: @teacher.id }, phases: false)
    defaults = {
      course_delivery: delivery, require_end_date: true,
      date_inputs: [ { key: "orientation", label: "Orientation date", required: true } ],
      roles: [ { key: "teacher", label: "Lead instructor", required: true } ],
      modules: [ { module_id: @mod.id, assigned: true, start: { anchor: "date:orientation", offset_days: 0 } } ],
      sessions: %w[live_class office_hours].map do |kind|
        { event_kind: kind, title: "Draft #{kind.tr('_', ' ')}", recurrence: "once",
          date: { anchor: "start_date", offset_days: 2 }, local_time: "10:00", duration_minutes: 30 }
      end,
      meetings: { duration_minutes: 30, weeks: 4 },
      chat: [ { key: "discussion", label: "Discussion", visibility: "cohort" } ]
    }
    if phases
      defaults[:phases] = [ { key: "practice", label: "Practice phase", module_ids: [ @mod.id ],
        start: { anchor: "date:orientation" }, end: { anchor: "date:orientation", offset_days: 7 } } ]
    end
    post "/api/v1/class_templates", params: { name: "Setup template", curriculum_id: @curriculum.id, defaults: }, headers: auth, as: :json
    assert_response :created
    id = response.parsed_body.dig("template", "id")
    post "/api/v1/class_templates/#{id}/cohorts", params: {
      name: "Template draft", start_date: @start.iso8601, staff:, staff_confirmed: true, client_request_id: "setup-draft-#{id}"
    }, headers: auth, as: :json
    assert_response :created
    Cohort.find(response.parsed_body.dig("clone", "id"))
  end

  def copy_from(delivery)
    source = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Running #{delivery}",
      start_date: @start - 30, status: :active, course_delivery: delivery)
    source.cohort_instructor_assignments.create!(user: @teacher)
    %w[live_class office_hours].each do |kind|
      starts_at = 3.days.from_now
      source.office_hours.create!(created_by: @teacher, title: kind.tr("_", " "),
        event_kind: kind, starts_at:, ends_at: starts_at + 1.hour, meeting_url: "https://meet.example.test/source")
    end
    source.create_private_meeting_config!(instructor: @teacher)
    workspace = Workspace.create!(school_id: @school.id, cohort: source, workspace_type: :cohort,
      name: source.name, slug: "source-#{source.id}")
    workspace.channels.create!(school_id: @school.id, name: "Source discussion", visibility: :cohort)
    post "/api/v1/cohorts/#{source.id}/clone", params: {
      name: "Copied #{delivery}", start_date: @start.iso8601, staff_ids: [ @teacher.id ], staff_confirmed: true,
      client_request_id: "setup-copy-#{delivery}"
    }, headers: auth, as: :json
    assert_response :created
    Cohort.find(response.parsed_body.dig("clone", "id"))
  end
end
