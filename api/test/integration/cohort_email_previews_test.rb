require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"

class CohortEmailPreviewsTest < ActionDispatch::IntegrationTest
  include QueryCounter

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PUBLIC_FRONTEND_URL RESEND_FROM_EMAIL EMAIL_SENDER_NAME PLATFORM_OWNER_USER_ID].freeze
  NOT_ELIGIBLE = { "error" => "Not eligible for email", "code" => "not_eligible_for_email" }.freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run
    @school = School.create!(name: "North School", slug: "north-school", time_zone: "America/Chicago")
    @other_school = School.create!(name: "West School", slug: "west-school", time_zone: "America/Los_Angeles")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @other_school.slug ].join(",")
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV.delete("EMAIL_SENDER_NAME")
    [ @school, @other_school ].each do |school|
      SchoolCommunityPolicy.create!(school: school, version: "2026-12-04", privacy_url: "https://example.test/privacy",
        terms_url: "https://example.test/terms", deletion_url: "https://example.test/delete")
    end
    @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true },
      cohort_email_reply_to: "help@example.test", cohort_email_defaults: {
        "roles" => { "program_lead" => { "label" => "Program lead", "title" => "Director" } }
      })
    @cohort = create_cohort(@school, "Day & evening class")
    @foreign = create_cohort(@other_school, "Foreign class")
    @mod = @cohort.curriculum.modules.create!(name: "Foundations", position: 0, day_offset: 0, schedule_days: "daily")
    @cohort.update!(content_defaults: { @mod.id.to_s => { "assigned" => true, "unlocked" => true } })
    @admin = person("Riley", role: :admin, last_name: "Admin")
    @teacher = person("Avery", role: :instructor, last_name: "Teacher")
    @observer = person("Sky", role: :observer)
    @learner = person("Sam")
    @enrollment = enroll(@learner)
    CohortInstructorAssignment.create!(cohort: @cohort, user: @teacher)
    @config = CohortEmailConfiguration.create!(school: @school, cohort: @cohort)
    @template = template("welcome", body: "Hello {first_name}")
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "previews the selected category footer with a school-scoped optional link" do
    optional = template("optional-note", body: "Hello {first_name}", rules: { "category" => "optional" })
    preview(template_key: optional.template_key)
    assert_response :ok
    assert_includes payload.fetch("footer"), 'href="https://learn.example.test/profile?school_slug=north-school#cohort-email-preference"'

    preview(template_key: @template.template_key)
    assert_response :ok
    assert_includes payload.fetch("footer"), "You receive it even if optional email is off."
    assert_not_includes payload.fetch("footer"), "href="
  end

  test "renders a pinned template with two signers, phase dates, schedule and protected links" do
    live = session("Live class", kind: :live_class)
    session("Office hours")
    lesson = add_lesson(@mod, "Welcome")
    add_lesson(@mod, "Unpublished", day: 0, position: 0, published: false)
    add_lesson(@mod, "Later", day: 4)
    bind_phase(live)
    lead = assign("program_lead", @admin)
    assign("lead_instructor", @teacher, title: "Lead coach")
    copy = template("orientation", subject: "Welcome {first_name} to {cohort_name}", body: <<~BODY, rules: { "signer_role_key" => "lead_instructor" })
      {school_name}, {start_date}, {live_start_date}, {phase.live.end_date}
      {sender_name} — {sender_title}; {instructor_name}; {lead_instructor_name}
      {role.program_lead.name} — {role.program_lead.title}; {program_lead_name} — {program_lead_title}
      {sign_in_link}
      {first_lesson_link}
      {office_hours}
      {live_class_link}
      {phase.live.session_link}
      {class_schedule}
    BODY
    @config.update!(sequence_overrides: { "mode" => "custom", "entries" => [
      { "key" => "intro", "template_key" => copy.template_key, "template_version_id" => copy.id, "variant_overrides" => {} }
    ], "omitted_keys" => [] })
    template("orientation", version: 2, body: "Newer copy")
    @learner.update!(first_name: "Sam <b>&")
    travel_to Time.utc(2026, 12, 8, 16) do
      preview(entry_key: "intro", template_key: nil)
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal "private, no-store", response.headers["Cache-Control"]
      assert_equal "Welcome Sam &lt;b&gt;&amp; to Day &amp; evening class", payload.fetch("subject")
      body = payload.fetch("body")
      assert_includes body, "North School, December 7, 2026, December 9, 2026, December 14, 2026"
      assert_includes body, "Avery Teacher — Lead coach; Avery Teacher; Avery Teacher"
      assert_includes body, "Riley Admin — Director; Riley Admin — Director"
      sign_in = CGI.unescapeHTML(body[/href="([^"]+\/sign-in[^"]+)"/, 1])
      sign_in_query = URI.decode_www_form(URI.parse(sign_in).query).to_h
      assert_equal "/dashboard?cohort_id=#{@cohort.id}&school_slug=north-school", sign_in_query.fetch("redirect_url")
      assert_includes body, "https://learn.example.test/lessons/#{lesson.id}?cohort_id=#{@cohort.id}&amp;school_slug=north-school"
      assert_equal 3, body.scan(%r{href="https://learn.example.test/dashboard\?cohort_id=#{@cohort.id}&amp;school_slug=north-school"}).size
      assert_includes body, "Every Wednesday, 10:00 AM–11:00 AM (America/Chicago)"
      assert_not_includes body, live.meeting_url

      @config.update!(class_schedule_override: "Wednesday at ten.")
      preview(entry_key: "intro", template_key: nil)
      assert_includes payload.fetch("body"), "Wednesday at ten."
      assert_not_includes payload.fetch("body"), "Every Wednesday"

      lead.destroy!
      preview(entry_key: "intro", template_key: nil)
      assert_response :unprocessable_entity
      assert_equal "role.program_lead.name", payload.fetch("field")

      assign("program_lead", @admin)
      live.update!(active: false)
      preview(entry_key: "intro", template_key: nil)
      assert_response :unprocessable_entity
      assert_equal "live_class_link", payload.fetch("field")
    end
  end

  test "Guam preview shows the locked Chicago lesson and keeps the saved plan after a profile edit" do
    @cohort.update!(start_date: Date.new(2027, 3, 15))
    @learner.update!(time_zone: "Pacific/Guam")
    lesson = add_lesson(@mod, "Monday lesson")
    copy = template("monday", body: "Read {first_lesson_link}", rules: {
      "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 }
    })
    window = { "weekdays" => %w[monday], "start_minute" => 540, "end_minute" => 600 }
    @config.update!(send_window_override: window, sequence_overrides: { "mode" => "custom", "entries" => [
      { "key" => "monday", "template_key" => copy.template_key, "template_version_id" => copy.id, "variant_overrides" => {} }
    ], "omitted_keys" => [] })
    occurrence_attributes = {
      school: @school, cohort: @cohort, source_kind: "fixed_schedule", source_key: "monday", activation_version: 0,
      template_key: copy.template_key, sequence_entry_key: "monday", template_version: copy, state: "planned",
      message_snapshot: { "school_time_zone" => @school.time_zone, "rules" => copy.rules, "send_window" => window }
    }
    key_ring = CohortEmails::RecipientKey.new({ current: "test", keys: { test: "f0" * 32 } }.to_json)

    travel_to Time.utc(2027, 3, 13, 5) do
      preview(entry_key: "monday", template_key: nil)
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal "projected", payload.dig("timing", "status")
      assert_equal "locked", payload.dig("timing", "linked_lesson_access")
      assert_includes payload.fetch("body"), "/lessons/#{lesson.id}?"
      assert_equal "2027-03-14T23:00:00Z", payload.dig("timing", "send_at")

      intent = CohortEmailOccurrence.create!(**occurrence_attributes, occurrence_key: "first", anchor_date: @cohort.start_date)
      planned = CohortEmailRecipientDelivery.plan_for_recipient!(occurrence: intent, recipient_user: @learner, learner: true, key_ring: key_ring)
      @learner.update!(time_zone: "America/Chicago")
      assert_no_difference "CohortEmailRecipientDelivery.count" do
        assert_equal planned.id, CohortEmailRecipientDelivery.plan_for_recipient!(occurrence: intent, recipient_user: @learner,
          learner: true, key_ring: key_ring).id
      end
      preview(entry_key: "monday", template_key: nil)
      assert_response :ok
      assert_equal "frozen", payload.dig("timing", "status")
      assert_equal "Pacific/Guam", payload.dig("timing", "send_zone")
      assert_equal "2027-03-14T23:00:00Z", payload.dig("timing", "send_at")
      assert_equal "locked", payload.dig("timing", "linked_lesson_access")

      later = CohortEmailOccurrence.create!(**occurrence_attributes, occurrence_key: "later", anchor_date: @cohort.start_date + 7)
      future = CohortEmailRecipientDelivery.plan_for_recipient!(occurrence: later, recipient_user: @learner, learner: true, key_ring: key_ring)
      assert_equal "America/Chicago", future.dispatch_timing.fetch("send_zone")
      assert_equal Time.utc(2027, 3, 22, 14), future.next_eligible_at
      assert_equal "Pacific/Guam", planned.reload.dispatch_timing.fetch("send_zone")
    end
  end

  test "preview distinguishes an unresolved fixed date from an event trigger" do
    fixed = template("fixed", body: "Check your schedule", rules: {
      "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "unbound", "offset_days" => 0 }
    })
    event = template("event", body: "Check your schedule", rules: { "trigger" => { "kind" => "first_enrollment" } })

    { fixed => "unresolved_date", event => "awaiting_event" }.each do |copy, status|
      preview(template_key: copy.template_key)
      assert_response :ok
      assert_equal status, payload.dig("timing", "status")
      assert_nil payload.dig("timing", "send_at")
    end
  end

  test "schedule includes only published breaks for this cohort and school" do
    skip "Requires published skip-date storage from B1.01a" unless defined?(LearningSkipDate) && LearningSkipDate.table_exists?

    @setting.update!(features: @setting.features.merge("learning_skip_dates" => true))
    session("Class", kind: :live_class)
    other_cohort = create_cohort(@school, "Other cohort")
    LearningSkipDate.create!(school: @school, skip_on: Date.new(2026, 12, 16), label: "School break")
    LearningSkipDate.create!(school: @school, cohort: @cohort, skip_on: Date.new(2026, 12, 23), label: "Cohort break")
    LearningSkipDate.create!(school: @school, cohort: other_cohort, skip_on: Date.new(2026, 12, 23), label: "Other cohort break")
    LearningSkipDate.create!(school: @other_school, skip_on: Date.new(2026, 12, 16), label: "Foreign break")
    template("schedule", body: "{class_schedule}")
    travel_to Time.utc(2026, 12, 8, 16) do
      preview(template_key: "schedule")
      assert_response :ok
      assert_includes payload.fetch("body"), "No class on Wednesday, December 16, 2026: School break"
      assert_includes payload.fetch("body"), "No class on Wednesday, December 23, 2026: Cohort break"
      assert_not_includes payload.fetch("body"), "Other cohort break"
      assert_not_includes payload.fetch("body"), "Foreign break"
    end
  end

  test "school calendar release and shared progress use the selected enrollment and phase modules, including zero" do
    bind_phase
    first = add_lesson(@mod, "In phase")
    outside = @cohort.curriculum.modules.create!(name: "Outside phase", day_offset: 0, position: 1, schedule_days: "daily")
    second = add_lesson(outside, "Outside")
    draft = add_lesson(@mod, "Draft", published: false)
    stub_progress = draft.content_blocks.create!(block_type: :text, body: "Unpublished")
    other_user = person("Other")
    other_enrollment = enroll(other_user)
    [ first.content_blocks.first, second.content_blocks.first, stub_progress ].each do |block|
      Progress.create!(user: other_user, enrollment: other_enrollment, content_block: block, status: :completed)
    end
    Progress.create!(user: @learner, enrollment: @enrollment, content_block: second.content_blocks.first, status: :completed)
    copy = template("progress", body: "{completed_lessons_count} completed of {released_lessons_count} released",
      rules: { "progress_scope" => { "kind" => "phase", "phase_key" => "live" } })

    travel_to Time.utc(2026, 12, 7, 5, 59) do
      preview(template_key: copy.template_key)
      assert_response :ok
      assert_equal "0 completed of 0 released", payload.fetch("body")
    end
    travel_to Time.utc(2026, 12, 7, 6) do
      preview(template_key: copy.template_key)
      assert_response :ok
      assert_equal "0 completed of 1 released", payload.fetch("body")
      Progress.create!(user: @learner, enrollment: @enrollment, content_block: first.content_blocks.first, status: :completed)
      preview(template_key: copy.template_key)
      assert_equal "1 completed of 1 released", payload.fetch("body")
    end
  end

  test "unresolved required values avoid partial copy and first name uses only an authored greeting" do
    @learner.update!(first_name: nil)
    preview
    assert_response :unprocessable_entity
    assert_equal "first_name", payload.fetch("field")
    assert_not payload.key?("body")
    template("fallback", body: "Hello {first_name}", rules: { "fields" => { "first_name" => "there" } })
    preview(template_key: "fallback")
    assert_response :ok
    assert_equal "Hello there", payload.fetch("body")
    template("locked", body: "{first_lesson_link}")
    add_lesson(@mod, "Not released", day: 4)
    travel_to Time.utc(2026, 12, 7, 16) do
      preview(template_key: "locked")
      assert_response :unprocessable_entity
      assert_equal "first_lesson_link", payload.fetch("field")
    end
  end

  test "plain text is escaped and unsafe or raw join URLs fail even when they come from merged data" do
    classroom = session("Class", kind: :live_class)
    office = session("Office hours")
    slot_config = @cohort.create_private_meeting_config!(instructor: @teacher, duration_minutes: 30)
    future = Time.utc(2026, 12, 9, 16)
    booking = nil
    travel_to(Time.utc(2026, 12, 8, 16)) do
      slot = slot_config.private_meeting_slots.create!(instructor: @teacher, starts_at: future, ends_at: future + 30.minutes)
      booking = PrivateMeetingBooking.create!(private_meeting_slot: slot, cohort: @cohort, enrollment: @enrollment,
        instructor: @teacher, student: @learner, starts_at: slot.starts_at, ends_at: slot.ends_at,
        week_number: 1, zoom_url: "https://sessions.example.test/private-room")
    end
    template("safety", subject: "<b>{first_name}</b>", body: "{first_name} {class_schedule}")
    @config.update!(class_schedule_override: "Take <script>notes</script> & bring your laptop.")
    preview(template_key: "safety")
    assert_response :ok
    assert_equal "&lt;b&gt;Sam&lt;/b&gt;", payload.fetch("subject")
    assert_includes payload.fetch("body"), "&lt;script&gt;notes&lt;/script&gt; &amp;"

    [ "javascript:alert(1)", "//external.example.test/file", "https://meet.google.com/raw", "#{classroom.meeting_url}?pwd=3",
      office.meeting_url, booking.zoom_url ].each do |url|
      @config.update!(class_schedule_override: "Details at #{url}")
      preview(template_key: "safety")
      assert_response :unprocessable_entity
      assert_equal "unsafe_preview_link", payload.fetch("code")
      assert_equal "class_schedule", payload.fetch("field")
      assert_not_includes response.body, url
    end

    @learner.update!(first_name: "https://arbitrary.example.test")
    preview
    assert_response :unprocessable_entity
    assert_equal "first_name", payload.fetch("field")
    template("bad-literal", body: "Open https://zoom.us/j/123")
    preview(template_key: "bad-literal")
    assert_response :unprocessable_entity
    assert_equal "body", payload.fetch("field")
  end

  test "audience-approved resource links are rechecked and raw URLs still fail if approved earlier" do
    copy = template("resource", body: "{resource.guide.link}", rules: pending_rules)
    link = { "key" => "guide", "label" => "Guide", "url" => "https://docs.example.test/guide", "allowed_audiences" => %w[students] }
    @config.update!(approved_resource_links: [ link ])
    pending = invited_person("Pending")
    enroll(pending)

    preview(template_key: copy.template_key)
    assert_response :ok
    assert_includes payload.fetch("body"), 'href="https://docs.example.test/guide"'
    preview(recipient: pending.id, template_key: copy.template_key)
    assert_response :unprocessable_entity
    assert_equal "resource.guide.link", payload.fetch("field")

    [ "https://127.0.0.1/guide", "https://staff.example.internal/guide" ].each do |url|
      @config.update_columns(approved_resource_links: [ link.merge("url" => url) ])
      preview(template_key: copy.template_key)
      assert_response :unprocessable_entity
      assert_not_includes response.body, url
    end
    @config.update!(approved_resource_links: [ link ])
    session("Private room", url: link.fetch("url"))
    [ link.fetch("url"), "https://docs.example.test./unrelated/../%67uide" ].each do |url|
      @config.update_columns(approved_resource_links: [ link.merge("url" => url) ])
      preview(template_key: copy.template_key)
      assert_response :unprocessable_entity
      assert_not_includes response.body, url
    end
  end

  test "only permitted pending invitees appear and their email has no progress or raw links" do
    live = session("Class", kind: :live_class)
    bind_phase(live)
    pending = invited_person("Invitee")
    enroll(pending)
    template("logistics", body: "{first_name}: {live_class_link}", rules: pending_rules)
    template("progress", body: "{completed_lessons_count}", rules: pending_rules)

    picker(template_key: "logistics")
    assert_response :ok
    assert_equal [ pending.id, @learner.id ], payload.fetch("recipients").pluck("user_id")
    assert_equal [ true, false ], payload.fetch("recipients").pluck("pending")
    preview(recipient: pending.id, template_key: "logistics")
    assert_response :ok
    assert_includes payload.fetch("body"), "/dashboard?cohort_id=#{@cohort.id}&amp;school_slug=north-school"
    assert_not_includes payload.fetch("body"), live.meeting_url
    preview(recipient: pending.id, template_key: "progress")
    assert_response :not_found
    assert_equal NOT_ELIGIBLE, payload
    picker(template_key: "progress")
    assert_equal [ @learner.id ], payload.fetch("recipients").pluck("user_id")
  end

  test "audience progress filters and enabled variants reuse the learner progress scope" do
    lesson = add_lesson(@mod, "Open")
    other = person("Unstarted")
    enroll(other)
    assign("program_lead", @admin)
    rule = { "signer_role_key" => "program_lead",
      "audience" => pending_rules.fetch("audience").merge("include_pending_students" => false, "progress_filter" => "started"),
      "variants" => [ { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "required_logistics",
        "subject" => "Great start", "body" => "{completed_lessons_count}\n\n{sender_name}\n{sender_title}" } ] }
    template("started", body: "Default", rules: rule)
    travel_to Time.utc(2026, 12, 8, 16) do
      Progress.create!(user: @learner, enrollment: @enrollment, content_block: lesson.content_blocks.first, status: :in_progress)
      picker(template_key: "started")
      assert_response :ok
      assert_equal [ @learner.id ], payload.fetch("recipients").pluck("user_id")
      preview(template_key: "started", recipient: other.id)
      assert_response :not_found
      assert_equal NOT_ELIGIBLE, payload
      preview(template_key: "started")
      assert_response :ok
      assert_equal "Great start", payload.fetch("subject")
      assert_equal "0\n\nRiley Admin\nDirector", payload.fetch("body")
      assert_equal({ "name" => nil, "title" => nil }, payload.fetch("signature"))
    end
  end

  test "a turned-off variant skips its group instead of previewing the main message" do
    lesson = add_lesson(@mod, "Open")
    idle = person("Unstarted")
    enroll(idle)
    assign("program_lead", @admin)
    variant = { "key" => "great_start", "progress_filter" => "started", "enabled" => false, "category" => "optional",
      "subject" => "Great start", "body" => "Keep going." }
    template("follow-up", body: "Need help getting started?", rules: { "signer_role_key" => "program_lead",
      "audience" => progress_audience(nil).except("progress_filter"), "variants" => [ variant ] })
    travel_to Time.utc(2026, 12, 8, 16) do
      Progress.create!(user: @learner, enrollment: @enrollment, content_block: lesson.content_blocks.first, status: :in_progress)
      picker(template_key: "follow-up")
      assert_response :ok
      assert_equal [ idle.id ], payload.fetch("recipients").pluck("user_id")
      preview(template_key: "follow-up")
      assert_response :not_found
      assert_equal NOT_ELIGIBLE, payload
      preview(template_key: "follow-up", recipient: idle.id)
      assert_response :ok
      assert_equal "Welcome", payload.fetch("subject")
      assert_includes payload.fetch("footer"), "You receive it even if optional email is off."
    end
  end

  test "all unavailable learners return identical 404s and the picker excludes them" do
    foreign = person("Foreign", school: @other_school)
    enroll(foreign, cohort: @foreign)
    dropped = person("Dropped")
    enroll(dropped, status: :dropped)
    expired = person("Expired")
    enroll(expired, access_expires_at: 1.day.ago)
    revoked = person("Revoked", state: :revoked)
    enroll(revoked)
    archived = person("Archived")
    enroll(archived)
    archived.update_columns(archived_at: Time.current)
    deleted = person("Deleted")
    enroll(deleted)
    @other_school.school_memberships.create!(user: deleted, role: :student)
    request = DataDeletionRequest.create!(user: deleted)
    template("missing-phase", body: "Progress check", rules: {
      "audience" => progress_audience("started"),
      "progress_scope" => { "kind" => "phase", "phase_key" => "live" }
    })
    [
      [ { template_key: "nonexistent" }, "invalid_preview_template" ],
      [ { template_key: nil, entry_key: "nonexistent" }, "invalid_preview_template" ],
      [ { template_key: "missing-phase" }, "unresolved_preview_field" ]
    ].each do |selector, code|
      preview(**selector)
      assert_response :unprocessable_entity
      error = payload
      assert_equal code, error.fetch("code")
      preview(recipient: deleted.id, **selector)
      assert_response :unprocessable_entity
      assert_equal error, payload
    end
    hidden = [ foreign.id, dropped.id, expired.id, revoked.id, archived.id, deleted.id, User.maximum(:id) + 1, nil, "#{@learner.id}extra" ]
    hidden.each do |id|
      preview(recipient: id)
      assert_response :not_found
      assert_equal NOT_ELIGIBLE, payload
    end
    request.update!(status: :processing)
    preview(recipient: deleted.id)
    assert_equal NOT_ELIGIBLE, payload
    request.update!(status: :completed, retention_note: "Synthetic deletion complete")
    preview(recipient: deleted.id)
    assert_equal NOT_ELIGIBLE, payload
    picker
    assert_response :ok
    assert_equal [ @learner.id ], payload.fetch("recipients").pluck("user_id")
  end

  test "scope and feature gates apply to both operations for admins and platform owners" do
    unassigned = person("Unassigned", role: :instructor)
    [ method(:picker), method(:preview) ].each do |operation|
      operation.call(user: @teacher)
      assert_response :ok
      operation.call(user: unassigned)
      assert_response :not_found
      operation.call(user: @observer)
      assert_response :forbidden
      operation.call(cohort: @foreign)
      assert_response :not_found
      operation.call(school: @other_school)
      assert_response :forbidden
      operation.call(user: @learner)
      assert_response :forbidden
      @setting.update!(features: { "cohort_emails" => false })
      [ nil, @admin.id.to_s ].each do |owner_id|
        ENV["PLATFORM_OWNER_USER_ID"] = owner_id
        [ @cohort, @foreign ].each do |cohort|
          operation.call(cohort: cohort)
          assert_response :forbidden
          assert_equal "cohort_email_unavailable", payload.fetch("code")
          as_user(@admin, @school) { |headers| get "/api/v1/cohorts/#{cohort.id}/email_configuration", headers: headers }
          assert_response :forbidden
          assert_equal "cohort_email_unavailable", payload.fetch("code")
        end
      end
      ENV.delete("PLATFORM_OWNER_USER_ID")
      @setting.update!(features: { "cohort_emails" => true })
    end
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    preview
    assert_response :forbidden
    picker
    assert_response :forbidden
  end

  test "requires authentication and reports rate limiting, missing storage and bad template selectors" do
    get path(@cohort), params: { template_key: "welcome" }
    assert_response :unauthorized
    post path(@cohort)
    assert_response :unauthorized

    picker(template_key: "nonexistent")
    assert_response :unprocessable_entity
    preview(entry_key: "nonexistent", template_key: nil)
    assert_response :unprocessable_entity
    preview(entry_key: "nonexistent", template_key: "welcome")
    assert_response :unprocessable_entity

    CohortEmailRoleAssignment.stub(:table_exists?, false) do
      picker
      assert_response :service_unavailable
      preview
      assert_response :service_unavailable
    end

    bucket = ApiRateLimits::AUTHENTICATED.fetch(:all)
    ApiRateLimits::STORE.write("rate-limit:authenticated-api:all:#{@admin.id}", bucket[:to], expires_in: bucket[:within])
    get path(@cohort)
    assert_response :unauthorized
    picker
    assert_response :too_many_requests
    preview
    assert_response :too_many_requests
    assert_equal bucket[:within].to_i.to_s, response.headers["Retry-After"]
  end

  test "pending membership requires a current sent invitation that has not expired" do
    current = invited_person("Current")
    staged = person("Staged", state: :pending)
    failed = person("Failed", state: :pending)
    failed.school_memberships.find_by!(school: @school).update_columns(invitation_dispatch: { "suppressed_at" => Time.current.iso8601 })
    stale = invited_person("Stale")
    stale.school_memberships.find_by!(school: @school).update_columns(updated_at: 1.minute.from_now)
    revoked = invited_person("Revoked")
    revoked.school_memberships.find_by!(school: @school).update!(state: :revoked)
    expired = invited_person("Expired", sent_at: User::INVITE_LINK_LIFETIME.ago)
    excluded = [ staged, failed, stale, revoked, expired ]
    [ current, *excluded ].each { |user| enroll(user) }
    template("logistics", body: "Welcome", rules: pending_rules)

    picker(template_key: "logistics")
    assert_response :ok
    assert_equal [ current.id, @learner.id ], payload.fetch("recipients").pluck("user_id")
    excluded.each do |user|
      preview(recipient: user.id, template_key: "logistics")
      assert_response :not_found
      assert_equal NOT_ELIGIBLE, payload
    end
  end

  test "released progress excludes lessons with no completion blocks and optional plan lessons" do
    required = add_lesson(@mod, "Required")
    required.update!(required: true)
    empty = @mod.all_lessons.create!(title: "No steps", release_day: 0, position: 2, published: true, required: true)
    optional = add_lesson(@mod, "Optional", position: 3)
    @enrollment.create_learning_plan!(title: "Plan", active: true,
      milestones: [ { "title" => "Start here", "due_on" => "2026-12-14", "lesson_ids" => [ required.id, empty.id, optional.id ] } ],
      lesson_overrides: [ { "lesson_id" => optional.id, "required" => false, "reason" => "Extra practice" } ])
    [ required, optional ].each { |lesson| mark_complete(lesson.content_blocks.first) }
    template("progress", body: "{completed_lessons_count} of {released_lessons_count}")

    travel_to Time.utc(2026, 12, 8, 16) do
      preview(template_key: "progress")
      assert_response :ok
      assert_equal "1 of 1", payload.fetch("body")
    end
  end

  test "below threshold uses whole released lessons and excludes learners with zero released lessons" do
    done = add_lesson(@mod, "Complete")
    partial = add_lesson(@mod, "Partial", position: 2)
    last_step = partial.content_blocks.create!(block_type: :text, body: "Finish this lesson.", position: 3)
    later = add_lesson(@mod, "Unreleased", day: 7, position: 3)
    3.times { |i| later.content_blocks.create!(block_type: :text, body: "Future step", position: i + 1) }
    template("behind", body: "Check-in", rules: { "audience" => progress_audience("below_threshold").merge("threshold_percent" => 60) })

    travel_to Time.utc(2026, 12, 7, 5, 59) do
      picker(template_key: "behind")
      assert_response :ok
      assert_empty payload.fetch("recipients")
      preview(template_key: "behind")
      assert_response :not_found
      assert_equal NOT_ELIGIBLE, payload
    end

    travel_to Time.utc(2026, 12, 8, 16) do
      mark_complete(done.content_blocks.first)
      mark_complete(partial.content_blocks.first)
      picker(template_key: "behind")
      assert_response :ok
      assert_equal [ @learner.id ], payload.fetch("recipients").pluck("user_id")
      preview(template_key: "behind")
      assert_response :ok
      mark_complete(last_step)
      picker(template_key: "behind")
      assert_response :ok
      assert_empty payload.fetch("recipients")
    end
  end

  test "a preview instance recomputes progress for each recipient" do
    lesson = add_lesson(@mod, "Open")
    other = enroll(person("Another"))
    mark_complete(lesson.content_blocks.first)
    template("progress", body: "{first_name}: {completed_lessons_count} of {released_lessons_count}")
    context = SchoolContext.resolve(selector: @school.slug, user: @admin)
    now = Time.utc(2026, 12, 8, 16)
    renderer = CohortEmails::Preview.new(@cohort, school: @school, context: context, setting: @setting, template_key: "progress", entry_key: nil, now: now)
    recipients = CohortEmails::PreviewRecipients.new(@cohort, context: context, now: now)

    assert_equal "Sam: 1 of 1", renderer.call(recipients.find(@learner.id)).fetch(:body)
    assert_equal "Another: 0 of 1", renderer.call(recipients.find(other.user_id)).fetch(:body)
  end

  test "personal start uses learner-local dates and the signature is returned without a sender merge field" do
    template("personal", body: "Start: {start_date}", rules: {
      "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 0 },
      "signer_role_key" => "program_lead"
    })
    assign("program_lead", @admin)
    @enrollment.update_columns(first_opened_at: Time.utc(2026, 12, 9, 2))

    preview(template_key: "personal")
    assert_response :ok
    OpenapiContract.validate_request!(request)
    assert_equal "Start: December 8, 2026", payload.fetch("body")
    assert_equal({ "name" => "Riley Admin", "title" => "Director" }, payload.fetch("signature"))

    @cohort.update!(course_delivery: :guided, learner_pace_weeks: [ 4 ])
    @enrollment.update!(starts_on: Date.new(2026, 12, 10))
    preview(template_key: "personal")
    assert_response :ok
    assert_equal "Start: December 10, 2026", payload.fetch("body")
  end

  test "personal start preview distinguishes trigger date and zone from in-app personal start including staff-set start" do
    @cohort.update!(course_delivery: :self_paced, start_date: Date.new(2027, 3, 1), learner_pace_weeks: [ 4 ])
    @learner.update!(time_zone: "America/Los_Angeles")
    @enrollment.update!(starts_on: Date.new(2027, 3, 20))
    window = { "weekdays" => %w[monday tuesday wednesday thursday friday], "start_minute" => 540, "end_minute" => 600 }
    copy = template("personal-purchase", body: "Start: {start_date}", rules: {
      "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 },
      "recipient_local_send_window" => true
    })
    @config.update!(send_window_override: window, sequence_overrides: { "mode" => "custom", "entries" => [
      { "key" => "personal_buy", "template_key" => copy.template_key, "template_version_id" => copy.id, "variant_overrides" => {} }
    ], "omitted_keys" => [] })

    travel_to Time.utc(2027, 3, 11, 5, 5) do
      # Before trigger event: awaiting_event still shows trigger_zone and staff-set personal_start_date
      preview(entry_key: "personal_buy", template_key: nil)
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal "Start: March 20, 2027", payload.fetch("body")
      assert_equal "awaiting_event", payload.dig("timing", "status")
      assert_equal "purchase_fulfillment", payload.dig("timing", "trigger_event")
      assert_nil payload.dig("timing", "trigger_date")
      assert_equal "America/Los_Angeles", payload.dig("timing", "trigger_zone")
      assert_equal "2027-03-20", payload.dig("timing", "personal_start_date")

      # After purchase_fulfilled on Wednesday 2027-03-10 21:00 LA (2027-03-11 05:00 UTC)
      event = CohortEmailTriggerEvent.create!(
        school: @school, cohort: @cohort, recipient_user: @learner,
        recipient_key: "k1:#{"a" * 64}", source_key: "k1:#{"b" * 64}",
        kind: "purchase_fulfilled", occurred_at: Time.utc(2027, 3, 11, 5), capture_seq: 1
      )
      preview(entry_key: "personal_buy", template_key: nil)
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal "Start: March 20, 2027", payload.fetch("body")
      assert_equal "projected", payload.dig("timing", "status")
      assert_equal "purchase_fulfillment", payload.dig("timing", "trigger_event")
      assert_equal "2027-03-10", payload.dig("timing", "trigger_date")
      assert_equal "America/Los_Angeles", payload.dig("timing", "trigger_zone")
      assert_equal "2027-03-20", payload.dig("timing", "personal_start_date")
      assert_equal "2027-03-13", payload.dig("timing", "target_date")
      assert_equal "2027-03-15T16:00:00Z", payload.dig("timing", "send_at")

      # Without in-app personal_start_on, {start_date} falls back to the trigger date in the chosen/frozen send zone
      @enrollment.update!(starts_on: nil)
      @cohort.update!(learner_pace_weeks: nil)
      preview(entry_key: "personal_buy", template_key: nil)
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal "Start: March 10, 2027", payload.fetch("body")
      assert_equal "2027-03-10", payload.dig("timing", "trigger_date")
      assert_equal "America/Los_Angeles", payload.dig("timing", "trigger_zone")
      assert_nil payload.dig("timing", "personal_start_date")

      # Once frozen, editing the learner profile time zone keeps trigger_zone, trigger_date, and {start_date} frozen
      key_ring = CohortEmails::RecipientKey.new({ current: "test", keys: { test: "f0" * 32 } }.to_json)
      occurrence = CohortEmailOccurrence.create!(
        school: @school, cohort: @cohort, source_kind: "event_trigger", source_key: event.source_key,
        activation_version: 0, template_key: copy.template_key, sequence_entry_key: "personal_buy",
        occurrence_key: "entry:personal_buy:trigger:#{event.id}", template_version: copy, state: "active",
        scheduled_at: event.occurred_at,
        message_snapshot: { "school_time_zone" => @school.time_zone, "rules" => copy.rules, "send_window" => window }
      )
      planned = CohortEmailRecipientDelivery.plan_for_recipient!(occurrence:, recipient_user: @learner, learner: true, event:, key_ring:)
      assert_equal "planned", planned.state
      @learner.update!(time_zone: "Pacific/Guam")

      preview(entry_key: "personal_buy", template_key: nil)
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal "frozen", payload.dig("timing", "status")
      assert_equal "America/Los_Angeles", payload.dig("timing", "trigger_zone")
      assert_equal "2027-03-10", payload.dig("timing", "trigger_date")
      assert_equal "2027-03-15T16:00:00Z", payload.dig("timing", "send_at")
      assert_equal "Start: March 10, 2027", payload.fetch("body")
    end
  end

  test "a personal start preview before the event shows the start date as pending while sending still needs the date" do
    @cohort.update!(course_delivery: :self_paced, start_date: Date.new(2027, 3, 1), learner_pace_weeks: nil)
    @enrollment.update!(starts_on: nil)
    template("personal-pending", body: "Start: {start_date}", rules: {
      "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 }
    })

    preview(template_key: "personal-pending")
    assert_response :ok
    OpenapiContract.validate_request!(request)
    assert_equal "Start: [start date pending]", payload.fetch("body")
    assert_equal "awaiting_event", payload.dig("timing", "status")
    assert_nil payload.dig("timing", "trigger_date")
    assert_nil payload.dig("timing", "personal_start_date")

    context = SchoolContext.resolve(selector: @school.slug, user: @admin)
    renderer = CohortEmails::Preview.new(@cohort, school: @school, context:, setting: @setting,
      template_key: "personal-pending", entry_key: nil)
    recipient = CohortEmails::PreviewRecipients.new(@cohort, context:, now: Time.current).find(@learner.id)
    error = assert_raises(CohortEmails::Preview::Unavailable) { renderer.dispatch(recipient:, user: @learner) }
    assert_equal "start_date", error.field
  end

  test "the learner preview appends the full signature unless the body ends with a sign-off" do
    assign("program_lead", @admin)
    rules = { "signer_role_key" => "program_lead" }
    cases = {
      "trailing-both" => [ "{sender_name}\r\n{sender_title}\r\n \t\r\n", "Riley Admin\r\nDirector\r\n \t\r\n", nil, nil ],
      "trailing-name" => [ "{sender_name}", "Riley Admin", nil, nil ],
      "trailing-title" => [ "{sender_title}", "Director", nil, nil ],
      "mid-body-name" => [ "{sender_name}\nSee you soon.", "Riley Admin\nSee you soon.", "Riley Admin", "Director" ],
      "mid-body-both" => [ "{sender_name}\n{sender_title}\n\nSee you soon.", "Riley Admin\nDirector\n\nSee you soon.", "Riley Admin", "Director" ],
      "automatic" => [ "See you soon.", "See you soon.", "Riley Admin", "Director" ]
    }

    cases.each do |key, (copy, body, name, title)|
      template("signoff-#{key}", body: "Hello {first_name}\n\n#{copy}", subject: "A note from {sender_name}", rules: rules)
      preview(template_key: "signoff-#{key}")
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal "A note from Riley Admin", payload.fetch("subject")
      assert_equal "Hello Sam\n\n#{body}", payload.fetch("body")
      assert_equal({ "name" => name, "title" => title }, payload.fetch("signature"))
    end
  end

  test "synthetic personal start falls back to the school date when the cohort has no date" do
    template("personal", body: "Start: {start_date}", rules: {
      "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 0 }
    })
    @cohort.start_date = nil
    context = SchoolContext.resolve(selector: @school.slug, user: @admin)
    Time.use_zone("UTC") do
      renderer = CohortEmails::Preview.new(@cohort, school: @school, context: context, setting: @setting,
        template_key: "personal", entry_key: nil, now: Time.utc(2026, 12, 9, 2))
      assert_equal "Start: December 8, 2026", renderer.synthetic.fetch(:body)
    end
  end

  test "picker query counts stay flat from one to fifteen enrollments with and without a progress filter" do
    add_lesson(@mod, "Open")
    template("progress", body: "Progress", rules: { "audience" => progress_audience("not_started") })
    selectors = %w[welcome progress]
    selectors.each { |key| picker(template_key: key) } # Warm framework paths before counting.
    one = selectors.map do |key|
      count_queries { picker(template_key: key) }.tap do
        assert_response :ok
        assert_equal 1, payload.fetch("recipients").size
      end
    end

    14.times { |i| enroll(person("Learner #{i}")) }
    fifteen = selectors.map do |key|
      count_queries { picker(template_key: key) }.tap do
        assert_response :ok
        assert_equal 15, payload.fetch("recipients").size
      end
    end
    assert_equal one, fifteen
  end

  test "rendering one preview keeps query counts flat as modules and lessons grow" do
    add_lesson(@mod, "Open")
    template("progress", body: "{first_lesson_link} {completed_lessons_count} of {released_lessons_count}")

    travel_to Time.utc(2026, 12, 8, 16) do
      preview(template_key: "progress") # Warm framework paths before counting.
      before = count_queries { preview(template_key: "progress") }
      assert_response :ok
      assert_match(/0 of 1$/, payload.fetch("body"))
      4.times do |i|
        mod = @cohort.curriculum.modules.create!(name: "Module #{i}", position: i + 1, day_offset: 0, schedule_days: "daily")
        @enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
        5.times { |j| add_lesson(mod, "Lesson #{j}", position: j) }
      end
      after = count_queries { preview(template_key: "progress") }
      assert_response :ok
      assert_match(/0 of 21$/, payload.fetch("body"))
      assert_equal before, after
    end
  end

  private

  def invited_person(name, sent_at: Time.current)
    person(name, state: :pending).tap do |user|
      user.school_memberships.find_by!(school: @school).update_columns(updated_at: sent_at, invitation_sent_at: sent_at)
    end
  end

  def mark_complete(block)
    Progress.create!(user: @learner, enrollment: @enrollment, content_block: block, status: :completed)
  end

  def progress_audience(filter)
    pending_rules.fetch("audience").merge("include_pending_students" => false, "progress_filter" => filter)
  end

  def create_cohort(school, name)
    curriculum = Curriculum.create!(school_id: school.id, name: "#{name} curriculum")
    Cohort.create!(school_id: school.id, curriculum: curriculum, name: name, start_date: Date.new(2026, 12, 7), status: :active)
  end

  def person(first_name, school: @school, role: :student, state: :active, last_name: nil)
    identity = "#{first_name.parameterize}-preview"
    user = User.create!(clerk_id: identity, email: "#{identity}@example.test", role: role == :observer ? :student : role,
      first_name: first_name, last_name: last_name)
    school.school_memberships.create!(user: user, role: role, state: state)
    user
  end

  def enroll(user, cohort: @cohort, **attributes)
    Enrollment.create!(user: user, cohort: cohort, **{ status: :active }.merge(attributes)).tap do |enrollment|
      enrollment.module_assignments.find_or_create_by!(curriculum_module: @mod) { |record| record.unlocked = true } if cohort == @cohort
    end
  end

  def add_lesson(mod, title, day: 0, position: 1, published: true)
    lesson = mod.all_lessons.create!(title: title, release_day: day, position: position, published: published, required: false)
    lesson.content_blocks.create!(block_type: :text, body: "Read the notes.") if published
    lesson
  end

  def assign(role, user, title: nil)
    CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, staff_user: user, role_key: role, title_override: title)
  end

  def template(key, body:, subject: "Welcome", rules: {}, version: 1)
    CohortEmailTemplateVersion.create!(school: @school, template_key: key, name: key.humanize, version: version, subject: subject, body: body, rules: rules)
  end

  def session(title, kind: :office_hours, url: "https://sessions.example.test/#{title.parameterize}")
    start = Time.utc(2026, 12, 9, 16)
    @cohort.office_hours.create!(title: title, starts_at: start, ends_at: start + 1.hour, recurrence: :weekly, event_kind: kind, meeting_url: url)
  end

  def bind_phase(live = nil)
    @config.update!(phase_bindings: {
      "live" => { "label" => "Live", "start_anchor" => { "kind" => "date", "date" => "2026-12-09" },
        "end_anchor" => { "kind" => "date", "date" => "2026-12-14" }, "session_office_hour_id" => live&.id,
        "progress_module_ids" => [ @mod.id ] }
    }, field_alias_bindings: { "live_class_link" => "live", "live_start_date" => "live", **CohortEmails::SchoolDefaults::ROLE_ALIASES })
  end

  def pending_rules
    { "audience" => { "students" => true, "staff" => false, "include_pending_students" => true } }
  end

  def path(cohort) = "/api/v1/cohorts/#{cohort.id}/email_preview"

  def picker(user: @admin, cohort: @cohort, school: @school, template_key: "welcome")
    as_user(user, school) { |headers| get path(cohort), params: { template_key: template_key }, headers: headers }
  end

  def preview(user: @admin, cohort: @cohort, school: @school, recipient: @learner.id, template_key: "welcome", entry_key: nil)
    as_user(user, school) do |headers|
      post path(cohort), params: { recipient_user_id: recipient, template_key: template_key, entry_key: entry_key }.compact,
        headers: headers, as: :json
    end
  end

  def as_user(user, school)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      yield({ "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug })
    end
  end

  def payload = response.parsed_body
end
