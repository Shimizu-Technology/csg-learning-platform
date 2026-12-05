require "test_helper"
require "minitest/mock"

class CohortEmailConfigurationsTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS RESEND_FROM_EMAIL EMAIL_SENDER_NAME].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run
    @school = create_school("North School", enabled: true)
    @other = create_school("West School", enabled: false)
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school, @other ].map(&:slug).join(",")
    @cohort = create_cohort(@school, "Day cohort")
    @second = create_cohort(@school, "Evening cohort")
    @foreign = create_cohort(@other, "Other school cohort")
    @admin = create_user("draft-admin", @school => :admin, @other => :admin)
    @instructor = create_user("draft-instructor", @school => :instructor)
    @observer = create_user("draft-observer", @school => :observer)
    CohortInstructorAssignment.create!(cohort: @cohort, user: @instructor)
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV.delete("EMAIL_SENDER_NAME")
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "a two-phase draft saves stable aliases, pinned copy, windows and an audience-specific resource" do
    mod = @cohort.curriculum.modules.first
    mod.update!(total_days: 3)
    session = @cohort.office_hours.create!(school_id: @school.id, title: "Class session",
      starts_at: Time.utc(2026, 12, 5, 2), ends_at: Time.utc(2026, 12, 5, 3),
      event_kind: :live_class, timezone: "America/Chicago", meeting_url: "https://example.test/join")
    welcome = create_template("welcome")
    live = create_template("live", body: "Join: {live_class_link}")
    phases = {
      "onboarding" => { label: "Onboarding", start_anchor: { kind: "cohort_start" },
        end_anchor: { kind: "date", date: "2026-12-07" } },
      "class" => { label: "Class", start_anchor: { kind: "module_start", module_id: mod.id },
        end_anchor: { kind: "module_end", module_id: mod.id }, session_office_hour_id: session.id, progress_module_ids: [ mod.id ] }
    }
    url = "https://example.test/handbook"
    override = { weekdays: %w[tuesday thursday], start_minute: 9 * 60, end_minute: 9 * 60 + 15 }
    assert_difference "CohortEmailConfiguration.count", 1 do
      update_draft(phase_bindings: phases, field_alias_bindings: { live_class_link: "class", live_start_date: "class" },
        sequence_overrides: sequence(entry("welcome", welcome), entry("live", live), mode: "custom"),
        approved_resource_links: [ { key: "handbook", label: "Handbook", url: url, allowed_audiences: %w[students] } ],
        class_schedule_override: "Tuesday and Thursday, 10 am school time.", send_window_override: override, updated_at: nil)
      assert_response :ok
    end
    first = response.parsed_body
    assert_empty first.fetch("validation_errors")
    assert_equal "America/Chicago", first.fetch("school_time_zone")
    assert_equal "2026-12-04", first.fetch("sessions").sole.fetch("date")
    assert_equal({ "start_date" => "2026-12-07", "end_date" => "2026-12-09" }, first.dig("resolved_phases", "class"))
    assert_equal override.stringify_keys, first.fetch("send_window_override")
    configuration = CohortEmailConfiguration.find_by!(cohort: @cohort)
    assert_equal [ url ], configuration.approved_resource_urls_for(audience: "students")
    %w[staff pending_students].each { |audience| assert_empty configuration.approved_resource_urls_for(audience: audience) }
    audit = SchoolAuditEvent.find_by!(action: "cohort_email.config_updated", subject_id: configuration.id)
    assert_equal @admin.id, audit.actor_id
    assert_equal [ "approved_resource_links", "class_schedule_override", "field_alias_bindings", "phase_bindings", "send_window_override", "sequence_overrides" ], audit.details.fetch("sections")
    assert_empty audit.changeset
    assert_equal "[FILTERED]", request.filtered_parameters.fetch("cohort_email_configuration")

    create_template("live", version: 2, body: "Revised library copy.")
    session.update!(active: false)
    phases["class"][:label] = "Teaching"
    update_draft(phase_bindings: phases, updated_at: first.fetch("updated_at"))
    assert_response :ok
    assert_equal "Teaching", response.parsed_body.dig("phase_bindings", "class", "label")
    assert_equal "class", response.parsed_body.dig("field_alias_bindings", "live_class_link")
    assert_equal live.id, response.parsed_body.dig("sequence_overrides", "entries", 1, "template_version_id")
    assert_includes issue_codes, "unresolved_session"
    assert_empty response.parsed_body["sessions"]

    update_draft(class_schedule_override: "Stale change", updated_at: first.fetch("updated_at"))
    assert_response :conflict
    assert_equal "stale_resource", response.parsed_body.fetch("code")

    show_draft(cohort: @second)
    assert_response :ok
    assert_empty response.parsed_body.dig("sequence_overrides", "entries")
    assert_empty response.parsed_body.fetch("phase_bindings")
    assert_empty response.parsed_body.fetch("approved_resource_links")
    assert_empty response.parsed_body.fetch("send_window_override")
    assert_nil response.parsed_body.fetch("class_schedule_override")
  end

  test "inherited phase aliases remain separate from saved overrides on a draft save" do
    setting = SchoolSetting.find_by!(school_id: @school.id)
    setting.update!(cohort_email_defaults: { field_alias_bindings: { live_start_date: "live" } })
    show_draft
    assert_response :ok
    assert_equal({ "live_start_date" => "live" }, response.parsed_body.fetch("inherited_phase_alias_bindings"))
    refute response.parsed_body.fetch("field_alias_bindings").key?("live_start_date")

    update_draft(phase_bindings: {
      live: { label: "Live", start_anchor: { kind: "cohort_start" } },
      later: { label: "Later", start_anchor: { kind: "cohort_end" } }
    })
    assert_response :ok
    configuration = CohortEmailConfiguration.find_by!(cohort: @cohort)
    refute configuration.field_alias_bindings.key?("live_start_date")

    setting.update!(cohort_email_defaults: { field_alias_bindings: { live_start_date: "later" } })
    show_draft
    assert_response :ok
    assert_equal "later", response.parsed_body.dig("inherited_phase_alias_bindings", "live_start_date")
    refute response.parsed_body.fetch("field_alias_bindings").key?("live_start_date")

    update_draft(field_alias_bindings: { live_start_date: nil })
    assert_response :ok
    assert_nil response.parsed_body.fetch("field_alias_bindings").fetch("live_start_date")
    assert_equal "later", response.parsed_body.dig("inherited_phase_alias_bindings", "live_start_date")
    assert_nil CohortEmails::TemplateResolver.new(@cohort, setting:, configuration: configuration.reload).aliases.fetch("live_start_date")
    OpenapiContract.validate_request!(request)
  end

  test "cohort operations replace or omit stable default entries and pin cohort versions before school versions" do
    initial = create_template("initial")
    removed = create_template("removed")
    stay = create_template("stay")
    school_version = create_template("updated")
    replacement = create_template("updated", cohort: @cohort)
    added = create_template("added")
    set_sequence_defaults(entry("first", initial), entry("remove", removed), entry("stay", stay),
      { key: "chosen", template_key: "updated" })

    show_draft
    assert_response :ok
    assert_equal [ initial.id, removed.id, stay.id, replacement.id ], selected_versions

    update_draft(sequence_overrides: sequence(entry("first", replacement), entry("added", added), omitted: [ "remove" ]))
    assert_response :ok
    assert_equal [ replacement.id, added.id, stay.id, replacement.id ], selected_versions
    assert_equal %w[first added stay chosen], response.parsed_body.dig("sequence_overrides", "entries").pluck("key")

    create_template("updated", version: 2, cohort: @cohort)
    replacement.archive!
    update_draft(class_schedule_override: "A new schedule")
    assert_response :ok
    assert_equal [ replacement.id, added.id, stay.id, replacement.id ], selected_versions

    show_draft(cohort: @second)
    assert_response :ok
    assert_equal [ initial.id, removed.id, stay.id, school_version.id ], selected_versions
  end

  test "class defaults take precedence over school defaults and explicit cohort entries win" do
    setting = SchoolSetting.find_by!(school_id: @school.id)
    school_template, class_template, cohort_template = %w[school-version class-version cohort-version].map { |key| create_template(key) }
    set_sequence_defaults(entry("stable", school_template))
    configuration = CohortEmailConfiguration.new(cohort: @cohort, school: @school)
    resolver = CohortEmails::TemplateResolver.new(@cohort, setting: setting.reload, configuration: configuration,
      class_defaults: { "sequence" => [ entry("stable", class_template).stringify_keys ] })
    assert_equal class_template.id, resolver.sequence.dig("entries", 0, "template_version_id")
    updated = resolver.pin_sequence(sequence(entry("stable", cohort_template)).deep_stringify_keys)
    assert_equal cohort_template.id, updated.dig("entries", 0, "template_version_id")
  end

  test "dates report cycles contradictory bounds and missing references" do
    update_draft(phase_bindings: {
      first: { label: "First", start_anchor: { kind: "offset", relative_to: "phase_start", phase_key: "other", days: 1 } },
      other: { label: "Other", start_anchor: { kind: "offset", relative_to: "phase_start", phase_key: "first", days: 0 } },
      reversed: { label: "Reversed", start_anchor: { kind: "date", date: "2026-12-14" },
        end_anchor: { kind: "offset", relative_to: "phase_start", phase_key: "reversed", days: -1 } },
      missing: { label: "Missing", start_anchor: { kind: "module_start", module_id: @second.curriculum.modules.first.id } }
    }, field_alias_bindings: { live_start_date: "missing-phase" })
    assert_response :ok
    assert_equal %w[contradictory_dates cyclic_anchor unresolved_alias unresolved_anchor], issue_codes.uniq.sort
    assert_equal "2026-12-13", response.parsed_body.dig("resolved_phases", "reversed", "end_date")
  end

  test "incomplete date and module anchors save and reload as setup errors" do
    %i[date module_start module_end].each do |kind|
      value_key = kind == :date ? :date : :module_id
      anchors = [ { kind: kind.to_s }, { kind: kind.to_s, value_key => nil } ]
      anchors.each do |anchor|
        update_draft(phase_bindings: { "live" => { label: "Live", start_anchor: anchor } })
        assert_response :ok
        saved = response.parsed_body
        show_draft
        assert_response :ok

        [ saved, response.parsed_body ].each do |draft|
          assert_equal anchor.stringify_keys, draft.dig("phase_bindings", "live", "start_anchor")
          assert_nil draft.dig("resolved_phases", "live", "start_date")
          assert_equal [ [ "phase_bindings.live.start_anchor", "unresolved_anchor" ] ],
            draft.fetch("validation_errors").map { |issue| issue.values_at("path", "code") }
        end
      end
    end
  end

  test "GET and PATCH inherit the school sequence on a row with default overrides" do
    template = create_template("welcome")
    set_sequence_defaults(entry("welcome", template))
    configuration = CohortEmailConfiguration.create!(cohort: @cohort, school: @school)
    assert_equal({}, configuration.reload.sequence_overrides)

    show_draft
    assert_response :ok
    expected = sequence(entry("welcome", template)).deep_stringify_keys
    assert_equal expected, response.parsed_body.fetch("sequence_overrides")

    update_draft(class_schedule_override: "New schedule", updated_at: response.parsed_body.fetch("updated_at"))
    assert_response :ok
    assert_equal expected, response.parsed_body.fetch("sequence_overrides")
    assert_equal expected, configuration.reload.sequence_overrides
    assert_equal "New schedule", configuration.class_schedule_override
  end

  test "resources block normalized join URLs across the school" do
    starts = Time.utc(2026, 12, 8, 16)
    live = @cohort.office_hours.create!(school_id: @school.id, title: "Class", event_kind: :live_class,
      starts_at: starts, ends_at: starts + 1.hour, meeting_url: "https://links.example.test/live")
    office = @second.office_hours.create!(school_id: @school.id, title: "Office hours",
      starts_at: starts, ends_at: starts + 1.hour, meeting_url: "https://links.example.test/office")
    foreign = @foreign.office_hours.create!(school_id: @other.id, title: "Other school",
      starts_at: starts, ends_at: starts + 1.hour, meeting_url: "https://links.example.test/foreign")
    student = create_user("meeting-student", @school => :student)
    enrollment = Enrollment.create!(cohort: @second, user: student)
    meeting_config = @second.create_private_meeting_config!(instructor: @admin, duration_minutes: 30)
    meeting_url = "https://LINKS.example.test/private/?original=1#room"
    travel_to(starts - 1.day) do
      slot = meeting_config.private_meeting_slots.create!(instructor: @admin, starts_at: starts, ends_at: starts + 30.minutes)
      PrivateMeetingBooking.create!(private_meeting_slot: slot, cohort: @second, enrollment: enrollment, instructor: @admin,
        student: student, starts_at: slot.starts_at, ends_at: slot.ends_at, week_number: 1,
        zoom_url: meeting_url)
    end
    link = { key: "notes", label: "Notes", allowed_audiences: [ "staff" ] }

    [ live.meeting_url.sub("https://links", "HTTPS://LiNkS"), "#{live.meeting_url}/",
      "#{live.meeting_url}?extra=1", "#{live.meeting_url}#extra", office.meeting_url, meeting_url,
      "https://links.example.test/private" ].each do |url|
      update_draft(approved_resource_links: [ link.merge(url: url) ])
      assert_response :unprocessable_entity, url
      assert_match "Use a session field", response.parsed_body.fetch("error")
    end

    update_draft(approved_resource_links: [ link.merge(url: foreign.meeting_url) ])
    assert_response :ok
    assert_equal foreign.meeting_url, response.parsed_body.fetch("approved_resource_links").sole.fetch("url")
  end

  test "malformed settings unsafe URLs and foreign template versions cannot be saved" do
    foreign = create_template("foreign", cohort: @foreign)
    other_cohort_version = create_template("other-cohort", cohort: @second)
    own_join = @cohort.office_hours.create!(school_id: @school.id, title: "Private class",
      starts_at: 1.day.from_now, ends_at: 25.hours.from_now, meeting_url: "https://example.test/private-slug")
    assert_no_difference "CohortEmailConfiguration.count" do
      [ foreign, other_cohort_version ].each do |template|
        update_draft(sequence_overrides: sequence(entry("foreign", template)))
        assert_response :unprocessable_entity
      end
      [ "http://example.test/reference", "https://meet.google.com/abc", own_join.meeting_url ].each do |url|
        update_draft(approved_resource_links: [ { key: "notes", label: "Notes", url: url, allowed_audiences: [ "staff" ] } ])
        assert_response :unprocessable_entity
      end
      update_draft(approved_resource_links: [ { key: "notes", label: "Notes", url: "https://example.test/notes", allowed_audiences: [] } ])
      assert_response :unprocessable_entity
      update_draft(send_window_override: { weekdays: [ "monday" ], start_minute: 18 * 60, end_minute: 9 * 60 })
      assert_response :unprocessable_entity
      update_draft(class_schedule_override: false)
      assert_response :unprocessable_entity
    end
  end

  test "only assigned staff can read and only same-school admins can save while email is enabled" do
    show_draft(user: @instructor)
    assert_response :ok
    update_draft(user: @instructor, class_schedule_override: "Cannot write")
    assert_response :forbidden
    show_draft(user: @instructor, cohort: @second)
    assert_response :not_found
    show_draft(user: @observer)
    assert_response :forbidden
    show_draft(cohort: @foreign)
    assert_response :not_found
    update_draft(cohort: @foreign, class_schedule_override: "Cannot write")
    assert_response :not_found
    show_draft(cohort: @foreign, school: @other)
    assert_response :forbidden
    update_draft(cohort: @foreign, school: @other, class_schedule_override: "Disabled")
    assert_response :forbidden
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    show_draft
    assert_response :forbidden
    assert_equal 0, CohortEmailConfiguration.count
  end

  test "rejects unauthenticated requests and refuses access before the migration is available" do
    path = "/api/v1/cohorts/#{@cohort.id}/email_configuration"
    get path
    assert_response :unauthorized
    patch path
    assert_response :unauthorized

    CohortEmailConfiguration.stub(:table_exists?, false) do
      show_draft
      assert_response :service_unavailable
      update_draft(class_schedule_override: "Not saved")
      assert_response :service_unavailable
    end
  end

  test "the database rejects duplicate and cross-school configurations" do
    configuration = CohortEmailConfiguration.create!(cohort: @cohort, school: @school)
    assert_raises(ActiveRecord::RecordNotUnique) do
      CohortEmailConfiguration.transaction(requires_new: true) do
        CohortEmailConfiguration.insert_all!([ { school_id: @school.id, cohort_id: @cohort.id } ])
      end
    end
    assert_raises(ActiveRecord::InvalidForeignKey) do
      CohortEmailConfiguration.transaction(requires_new: true) do
        configuration.update_columns(school_id: @other.id)
      end
    end
  end

  private

  def create_school(name, enabled:)
    school = School.create!(name: name, slug: name.parameterize, time_zone: "America/Chicago")
    SchoolCommunityPolicy.create!(school: school, version: "2026-12-04", privacy_url: "https://example.test/privacy",
      terms_url: "https://example.test/terms", deletion_url: "https://example.test/delete")
    SchoolSetting.create!(school_id: school.id, cohort_email_reply_to: "support@example.test", features: { "cohort_emails" => enabled })
    school
  end

  def create_user(name, memberships)
    user = User.create!(clerk_id: name, email: "#{name}@example.test", role: :admin)
    memberships.each { |school, role| school.school_memberships.create!(user: user, role: role, state: :active) }
    user
  end

  def create_cohort(school, name)
    curriculum = Curriculum.create!(school_id: school.id, name: "#{name} curriculum")
    curriculum.modules.create!(name: "First module", position: 0, day_offset: 0)
    Cohort.create!(school_id: school.id, curriculum: curriculum, name: name, start_date: Date.new(2026, 12, 7), status: :active)
  end

  def create_template(key, version: 1, cohort: nil, body: "Welcome to class.")
    CohortEmailTemplateVersion.create!(school: cohort ? School.find(cohort.school_id) : @school, cohort: cohort, template_key: key,
      name: key.humanize, version: version, subject: "Hello", body: body)
  end

  def entry(key, version)
    { key: key, template_key: version.template_key, template_version_id: version.id, variant_overrides: {} }
  end

  def sequence(*entries, mode: "inherit", omitted: [])
    { mode: mode, entries: entries, omitted_keys: omitted }
  end

  def set_sequence_defaults(*entries)
    SchoolSetting.find_by!(school_id: @school.id).update!(cohort_email_defaults: { "sequence" => entries })
  end

  def request_as(user, school)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      yield({ "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug })
    end
  end

  def show_draft(cohort: @cohort, school: @school, user: @admin)
    request_as(user, school) { |headers| get "/api/v1/cohorts/#{cohort.id}/email_configuration", headers: headers }
  end

  def update_draft(cohort: @cohort, school: @school, user: @admin, **params)
    request_as(user, school) do |headers|
      patch "/api/v1/cohorts/#{cohort.id}/email_configuration", params: { cohort_email_configuration: params }, headers: headers, as: :json
    end
  end

  def selected_versions = response.parsed_body.dig("sequence_overrides", "entries").pluck("template_version_id")
  def issue_codes = response.parsed_body.fetch("validation_errors").pluck("code")
end
