require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"

# Class templates supply cohort email versions and defaults. Each new or copied
# cohort gets its own unapproved draft and maps its own signers.
class ClassTemplateEmailDefaultsTest < ActionDispatch::IntegrationTest
  include QueryCounter

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS RESEND_FROM_EMAIL EMAIL_SENDER_NAME].freeze
  EMAIL_TABLES = /(?<![a-z_])cohort_email_[a-z_]+/

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @previous_verifier = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sequence-school", name: "Sequence School", time_zone: "America/Chicago")
    @other = School.create!(slug: "other-sequence-school", name: "Other Sequence School", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ School.csg.slug, @school.slug, @other.slug ].join(",")
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV.delete("EMAIL_SENDER_NAME")
    [ @school, @other ].each do |school|
      SchoolCommunityPolicy.create!(school: school, version: "2026-12-04", privacy_url: "https://example.test/privacy",
        terms_url: "https://example.test/terms", deletion_url: "https://example.test/delete")
    end
    @setting = SchoolSetting.create!(school_id: @school.id, cohort_email_reply_to: "help@example.test",
      features: { "class_templates" => true, "cohort_emails" => true })
    SchoolSetting.create!(school_id: @other.id, cohort_email_reply_to: "help@example.test",
      features: { "class_templates" => true, "cohort_emails" => true })
    @admin = person("sequence-admin", :admin, first_name: "Avery")
    @instructor = person("sequence-teacher", :instructor, first_name: "Robin")
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Bootcamp", status: :active)
    @prework_module = @curriculum.modules.create!(name: "Prework", position: 0, day_offset: 0, schedule_days: "weekdays", total_days: 5)
    @live_module = @curriculum.modules.create!(name: "Live", position: 1, day_offset: 7, schedule_days: "weekdays", total_days: 5)

    @prework = version("prework-welcome", phase: "prework", offset: 0)
    @kickoff = version("live-kickoff", phase: "live", offset: -1, signer: "lead_instructor",
      variants: [ { "key" => "not-started", "progress_filter" => "not_started", "enabled" => true, "category" => "required_logistics",
        "subject" => "Catch up", "body" => "Start the prework before the live class." } ])
    @checkin = version("purchase-checkin", trigger: { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 })
    @live_bindings = {
      "prework" => { "label" => "Prework", "start_anchor" => { "kind" => "cohort_start" },
        "end_anchor" => { "kind" => "module_end", "module_id" => @prework_module.id }, "progress_module_ids" => [ @prework_module.id ] },
      "live" => { "label" => "Live class", "start_anchor" => { "kind" => "module_start", "module_id" => @live_module.id },
        "end_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "live", "days" => 20 } }
    }
    @roles = { "lead_instructor" => { "label" => "Lead instructor", "title" => "Bootcamp lead" },
      "mentor" => { "label" => "Mentor", "title" => "Career mentor" } }
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
    ClerkAuth.define_singleton_method(:verify, @previous_verifier)
  end

  test "a template selects ordered versions, phase defaults and sender titles that a new cohort shows as its own draft" do
    get "/api/v1/class_templates", headers: auth
    assert_response :ok
    options = response.parsed_body.dig("email", "templates").index_by { |option| option.fetch("id") }
    assert_equal({ "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 }, options.dig(@checkin.id, "trigger"))
    assert_equal "lead_instructor", options.dig(@kickoff.id, "signer_role_key")
    assert_equal [ "not-started" ], options.dig(@kickoff.id, "variants").pluck("key")
    assert_equal "Program lead", response.parsed_body.dig("email", "roles", "program_lead", "label")

    template = create_template(live_defaults(sequence: [ entry("kickoff", @kickoff, "not-started" => false), entry("prework", @prework) ]))
    OpenapiContract.validate_request!(request)
    email = template.dig("defaults", "cohort_email")
    assert_equal [ [ "kickoff", "live-kickoff", @kickoff.id, { "not-started" => false } ], [ "prework", "prework-welcome", @prework.id, {} ] ],
      email.fetch("sequence").map { |row| row.values_at("key", "template_key", "template_version_id", "variant_overrides") }
    assert_equal @live_bindings, email.fetch("phase_bindings")
    assert_equal @roles, email.fetch("roles")

    # A newer library version does not replace the version the template selected.
    newer = version("prework-welcome", number: 2, phase: "prework", offset: 1)
    cohort = nil
    assert_no_email_writes do
      cohort = create_cohort(template, name: "Spring live")
    end
    assert_equal({ "emails" => 2 }, response.parsed_body.dig("clone", "class_setup", "email"))
    assert_equal email, cohort.class_setup_snapshot.dig("applied_defaults", "cohort_email")
    assert_no_email_rows(cohort)

    show_draft(cohort)
    assert_response :ok
    draft = response.parsed_body
    assert_nil draft.fetch("updated_at")
    assert_equal "inherit", draft.dig("sequence_overrides", "mode")
    assert_equal [ [ "kickoff", @kickoff.id ], [ "prework", @prework.id ] ],
      draft.dig("sequence_overrides", "entries").map { |row| row.values_at("key", "template_version_id") }
    assert_equal({ "not-started" => false }, draft.dig("sequence_overrides", "entries", 0, "variant_overrides"))
    assert_equal @live_bindings, draft.fetch("phase_bindings")
    assert_equal "Bootcamp lead", draft.dig("roles", "lead_instructor", "title")
    assert_equal cohort.start_date.iso8601, draft.dig("resolved_phases", "prework", "start_date")
    assert_operator draft.dig("resolved_phases", "prework", "end_date"), :>, cohort.start_date.iso8601

    # Staff are chosen for each cohort; the template only names the roles and titles.
    signers = read_signers(cohort)
    lead = signers.fetch("roles").find { |role| role.fetch("role_key") == "lead_instructor" }
    assert_equal [ "Bootcamp lead", nil, "unmapped_signer" ], [ lead.fetch("default_title"), lead.fetch("staff_user_id"), lead.dig("issue", "code") ]
    assert_equal "Career mentor", signers.fetch("roles").find { |role| role.fetch("role_key") == "mentor" }.fetch("default_title")

    timeline = read_timeline(cohort)
    assert_nil timeline["last_approval"]
    assert_includes timeline.fetch("validation_errors").pluck("code"), "unmapped_signer"
    assert_equal [ "kickoff", "prework" ], timeline.fetch("entries").pluck("key")

    # The cohort can replace, omit and add entries, and override the defaults.
    update_draft(cohort, sequence_overrides: { mode: "inherit", entries: [ entry("kickoff", @kickoff), entry("checkin", @checkin) ], omitted_keys: [ "prework" ] },
      phase_bindings: @live_bindings.merge("live" => @live_bindings.fetch("live").merge("label" => "Evening class")), updated_at: nil)
    assert_response :ok
    assert_equal [ [ "kickoff", @kickoff.id ], [ "checkin", @checkin.id ] ],
      response.parsed_body.dig("sequence_overrides", "entries").map { |row| row.values_at("key", "template_version_id") }
    assert_equal "Evening class", response.parsed_body.dig("phase_bindings", "live", "label")
    assert_no_difference "ClassTemplate.count" do
      update_draft(cohort, sequence_overrides: { mode: "custom", entries: [ entry("prework", newer) ], omitted_keys: [] },
        updated_at: response.parsed_body.fetch("updated_at"))
    end
    assert_response :ok
    assert_equal [ newer.id ], response.parsed_body.dig("sequence_overrides", "entries").pluck("template_version_id")
    assert_equal email, ClassTemplate.find(template.fetch("id")).defaults.fetch("cohort_email")
    assert_equal 0, CohortEmailScheduleRevision.where(cohort_id: cohort.id).count
  end

  test "template email defaults reject versions, phases and roles a template cannot carry" do
    foreign = CohortEmailTemplateVersion.create!(school: @other, template_key: "foreign", version: 1, name: "Foreign", subject: "Hi", body: "Hello")
    probe = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Probe", start_date: Date.new(2027, 3, 1), status: :active)
    cohort_copy = CohortEmailTemplateVersion.create!(school: @school, cohort: probe, template_key: "cohort-only", version: 1,
      name: "Cohort only", subject: "Hi", body: "Hello")
    superseded = @prework
    version("prework-welcome", number: 2, phase: "prework", offset: 1)
    other_module = Curriculum.create!(school_id: @school.id, name: "Other", status: :active).modules.create!(name: "Elsewhere", position: 0, day_offset: 0)
    {
      "a version from another school" => { sequence: [ entry("foreign", foreign) ] },
      "a cohort-only version" => { sequence: [ entry("cohort-only", cohort_copy) ] },
      "a superseded version" => { sequence: [ entry("prework", superseded) ] },
      "an unknown variant" => { sequence: [ entry("kickoff", @kickoff, "missing" => true) ] },
      "duplicate keys" => { sequence: [ entry("kickoff", @kickoff), entry("kickoff", @checkin) ] },
      "a mismatched template key" => { sequence: [ entry("kickoff", @kickoff).merge(template_key: "other") ] },
      "a cohort session" => { phase_bindings: { "live" => { "label" => "Live", "start_anchor" => { "kind" => "cohort_start" }, "session_office_hour_id" => 5 } } },
      "a calendar date" => { phase_bindings: { "live" => { "label" => "Live", "start_anchor" => { "kind" => "date", "date" => "2027-03-01" } } } },
      "a calendar date without a date" => { phase_bindings: { "live" => { "label" => "Live", "start_anchor" => { "kind" => "date" } } } },
      "a calendar date with nil" => { phase_bindings: { "live" => { "label" => "Live", "start_anchor" => { "kind" => "date", "date" => nil } } } },
      "a module from another curriculum" => { phase_bindings: { "live" => { "label" => "Live", "start_anchor" => { "kind" => "module_start", "module_id" => other_module.id } } } },
      "progress in another curriculum" => { phase_bindings: { "live" => { "label" => "Live", "start_anchor" => { "kind" => "cohort_start" }, "progress_module_ids" => [ other_module.id ] } } },
      "an invalid role" => { roles: { "Bad Key" => { "label" => "Bad" } } },
      "an unsupported field" => { send_window_override: {} }
    }.each do |label, email|
      assert_no_difference "ClassTemplate.count", label do
        post "/api/v1/class_templates", params: { name: "Rejected", curriculum_id: @curriculum.id,
          defaults: base_defaults.merge(cohort_email: { sequence: [], phase_bindings: {}, roles: {} }.merge(email)) }, headers: auth, as: :json
        assert_response :unprocessable_entity, label
      end
    end

    # A version the previous template version selected stays selectable on a resave.
    version("live-kickoff", number: 2, phase: "live", offset: -2)
    first = create_template(live_defaults(sequence: [ entry("prework", ClassTemplateEmailDefaults.library(@school.id).latest_active.find_by!(template_key: "prework-welcome")) ]))
    newer_kickoff = ClassTemplateEmailDefaults.library(@school.id).latest_active.find_by!(template_key: "live-kickoff")
    patch "/api/v1/class_templates/#{first.fetch('id')}", params: { name: "Bootcamp template", curriculum_id: @curriculum.id,
      defaults: live_defaults(sequence: [ entry("prework", superseded) ]) }, headers: auth, as: :json
    assert_response :unprocessable_entity
    kept = first.dig("defaults", "cohort_email", "sequence")
    version("prework-welcome", number: 3, phase: "prework", offset: 2)
    patch "/api/v1/class_templates/#{first.fetch('id')}", params: { name: "Bootcamp template", curriculum_id: @curriculum.id,
      defaults: live_defaults(sequence: kept + [ entry("kickoff", newer_kickoff) ]) }, headers: auth, as: :json
    assert_response :created
    assert_equal [ kept.sole.fetch("template_version_id"), newer_kickoff.id ],
      response.parsed_body.dig("template", "defaults", "cohort_email", "sequence").pluck("template_version_id")

    # Owner-only class template guards stay in place.
    post "/api/v1/class_templates", params: { name: "Instructor", curriculum_id: @curriculum.id, defaults: live_defaults },
      headers: auth(user: @instructor), as: :json
    assert_response :forbidden

    # Modules excluded from the template cannot be bound in email phase anchors or progress selections,
    # while null anchors and assigned modules stay valid.
    excluded_modules_defaults = base_defaults.merge(
      modules: [
        { module_id: @prework_module.id, name: @prework_module.name, assigned: true, release_pattern: @prework_module.schedule_days, start: nil, day_offset: 0 },
        { module_id: @live_module.id, name: @live_module.name, assigned: false, release_pattern: @live_module.schedule_days, start: nil, day_offset: 7 }
      ]
    )
    {
      "an excluded module anchor" => {
        "live" => { "label" => "Live", "start_anchor" => { "kind" => "module_start", "module_id" => @live_module.id }, "end_anchor" => nil }
      },
      "an excluded progress module" => {
        "live" => { "label" => "Live", "start_anchor" => { "kind" => "cohort_start" }, "progress_module_ids" => [ @prework_module.id, @live_module.id ] }
      }
    }.each do |label, bindings|
      assert_no_difference "ClassTemplate.count", label do
        post "/api/v1/class_templates", params: {
          name: "Rejected excluded module", curriculum_id: @curriculum.id,
          defaults: excluded_modules_defaults.merge(cohort_email: { sequence: [], phase_bindings: bindings, roles: {} })
        }, headers: auth, as: :json
        assert_response :unprocessable_entity, label
      end
    end
    valid_assigned = create_template(excluded_modules_defaults.merge(
      cohort_email: {
        sequence: [],
        phase_bindings: {
          "prework" => { "label" => "Prework", "start_anchor" => { "kind" => "module_start", "module_id" => @prework_module.id }, "end_anchor" => nil, "progress_module_ids" => [ @prework_module.id ] },
          "live" => { "label" => "Live", "start_anchor" => nil, "end_anchor" => nil }
        },
        roles: {}
      }
    ))
    assert_nil valid_assigned.dig("defaults", "cohort_email", "phase_bindings", "live", "start_anchor")
  end

  test "template edits leave an approved schedule in force and apply to the next draft" do
    travel_to Time.utc(2027, 1, 4, 15) do
      template = create_template(live_defaults(sequence: [ entry("kickoff", @kickoff), entry("prework", @prework) ]))
      cohort = create_cohort(template, name: "Approved cohort")
      map_signer(cohort, "lead_instructor", @instructor)
      review = read_timeline(cohort)
      assert_empty review.fetch("validation_errors"), review.fetch("validation_errors").inspect
      approve(cohort, review)
      assert_response :ok
      revision = CohortEmailScheduleRevision.active.find_by!(cohort_id: cohort.id)
      assert_equal "Bootcamp lead", revision.schedule_snapshot.fetch("entries").find { |row| row["sequence_entry_key"] == "kickoff" }
        .fetch("signer_inputs").sole.dig("signature", "title")

      patch "/api/v1/class_templates/#{template.fetch('id')}", params: { name: "Bootcamp template", curriculum_id: @curriculum.id,
        defaults: live_defaults(sequence: [ entry("prework", @prework) ], roles: { "lead_instructor" => { "label" => "Lead instructor", "title" => "Changed title" } }) },
        headers: auth, as: :json
      assert_response :created
      revised = response.parsed_body.fetch("template")

      after = read_timeline(cohort)
      assert after.dig("last_approval", "active")
      assert_not after.fetch("needs_reapproval")
      assert_equal [ "kickoff", "prework" ], after.fetch("entries").pluck("key")
      assert_equal revision.id, CohortEmailScheduleRevision.active.find_by!(cohort_id: cohort.id).id
      assert_equal "Bootcamp lead", read_signers(cohort).fetch("roles").find { |role| role.fetch("role_key") == "lead_instructor" }.fetch("default_title")

      later = create_cohort(revised, name: "Next cohort", request_id: "next-cohort-request")
      assert_no_email_rows(later)
      show_draft(later)
      assert_equal [ "prework" ], response.parsed_body.dig("sequence_overrides", "entries").pluck("key")
      assert_equal "Changed title", response.parsed_body.dig("roles", "lead_instructor", "title")
      assert_nil read_timeline(later)["last_approval"]
    end
  end

  test "live phases and self-paced purchase start show their own timeline inputs" do
    live = create_cohort(create_template(live_defaults(sequence: [ entry("kickoff", @kickoff), entry("prework", @prework) ])), name: "Live cohort")
    self_paced_defaults = base_defaults.merge(course_delivery: "self_paced",
      cohort_email: { sequence: [ entry("checkin", @checkin) ], phase_bindings: {}, roles: {} })
    self_paced = create_cohort(create_template(self_paced_defaults), name: "Self-paced cohort", request_id: "self-paced-request")
    assert self_paced.self_paced?

    live_timeline = read_timeline(live)
    phases = live_timeline.fetch("phases").index_by { |phase| phase.fetch("key") }
    assert_equal live.start_date.iso8601, phases.dig("prework", "start_date")
    kickoff = live_timeline.fetch("entries").find { |row| row.fetch("key") == "kickoff" }
    assert_equal [ "date_offset", "phase_start", "live" ], kickoff.fetch("trigger").values_at("kind", "anchor", "phase_key")
    assert_equal (Date.iso8601(phases.dig("live", "start_date")) - 1).iso8601, kickoff.fetch("date")

    self_paced_timeline = read_timeline(self_paced)
    assert_empty self_paced_timeline.fetch("phases")
    checkin = self_paced_timeline.fetch("entries").sole
    assert_equal({ "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 }, checkin.fetch("trigger").slice("kind", "event", "offset_days"))
    assert_nil checkin.fetch("date")
    assert_not_includes self_paced_timeline.fetch("validation_errors").pluck("code"), "missing_anchor"
  end

  test "a copied cohort starts from the template email defaults with no approval or send history" do
    travel_to Time.utc(2027, 1, 4, 15) do
      template = create_template(live_defaults(sequence: [ entry("kickoff", @kickoff), entry("prework", @prework) ]))
      source = create_cohort(template, name: "Running cohort")
      source.update!(status: :active)
      map_signer(source, "lead_instructor", @instructor)
      update_draft(source, sequence_overrides: { mode: "custom", entries: [ entry("checkin", @checkin) ], omitted_keys: [] }, updated_at: nil)
      assert_response :ok
      approve(source, read_timeline(source))
      assert_response :ok

      copy = nil
      assert_no_email_writes do
        post "/api/v1/cohorts/#{source.id}/clone", params: { name: "Copied cohort", client_request_id: "copy-request-1",
          start_date: "2027-06-07", staff_ids: [ @instructor.id ], staff_confirmed: true }, headers: auth, as: :json
        assert_response :created
        copy = Cohort.find(response.parsed_body.dig("clone", "id"))
      end
      assert_equal template.dig("defaults", "cohort_email"), copy.class_setup_snapshot.dig("applied_defaults", "cohort_email")
      assert_no_email_rows(copy)

      show_draft(copy)
      assert_equal [ "kickoff", "prework" ], response.parsed_body.dig("sequence_overrides", "entries").pluck("key")
      timeline = read_timeline(copy)
      assert_nil timeline["last_approval"]
      assert_includes timeline.fetch("validation_errors").pluck("code"), "unmapped_signer"
      get "/api/v1/cohorts/#{copy.id}/email_deliveries", headers: auth
      assert_response :ok
      assert_empty response.parsed_body.fetch("deliveries")
    end
  end

  test "a private curriculum copy retargets the cohort setup while the template stays on its curriculum" do
    template = create_template(live_defaults(sequence: [ entry("kickoff", @kickoff), entry("prework", @prework) ]))
    moving = create_cohort(template, name: "Moving cohort")
    staying = create_cohort(template, name: "Staying cohort", request_id: "staying-request")
    before = moving.class_setup_snapshot
    show_draft(moving)
    phases_before = response.parsed_body.fetch("resolved_phases")

    post "/api/v1/cohorts/#{moving.id}/curriculum_copy", params: { source_curriculum_id: @curriculum.id }, headers: auth, as: :json
    assert_response :success, response.body
    moving.reload
    copy_modules = moving.curriculum.modules.index_by(&:name)
    map = { @prework_module.id => copy_modules.fetch("Prework").id, @live_module.id => copy_modules.fetch("Live").id }
    assert_not_equal @curriculum.id, moving.curriculum_id

    snapshot = moving.class_setup_snapshot
    bindings = snapshot.dig("applied_defaults", "cohort_email", "phase_bindings")
    assert_equal map.fetch(@prework_module.id), bindings.dig("prework", "end_anchor", "module_id")
    assert_equal [ map.fetch(@prework_module.id) ], bindings.dig("prework", "progress_module_ids")
    assert_equal map.fetch(@live_module.id), bindings.dig("live", "start_anchor", "module_id")
    assert_equal map.values.sort, snapshot.dig("applied_defaults", "modules").pluck("module_id").sort
    assert_equal map.values.map(&:to_s).sort, snapshot.dig("applied_defaults", "module_start_dates").keys.sort
    assert_equal [ "module:#{map.fetch(@live_module.id)}:start" ], snapshot.dig("applied_defaults", "phases").filter_map { |row| row.dig("start", "anchor") }
    assert_equal before.dig("applied_defaults", "cohort_email", "sequence"), snapshot.dig("applied_defaults", "cohort_email", "sequence")

    show_draft(moving)
    assert_response :ok
    assert_equal map.values.sort, response.parsed_body.fetch("modules").pluck("id").sort
    assert_not_includes response.parsed_body.fetch("validation_errors").pluck("code"), "unresolved_module"
    assert_equal phases_before, response.parsed_body.fetch("resolved_phases")

    stored = ClassTemplate.find(template.fetch("id"))
    assert_equal @curriculum.id, stored.curriculum_id
    assert_equal @live_bindings, stored.defaults.dig("cohort_email", "phase_bindings")
    assert_equal before, staying.reload.class_setup_snapshot
  end

  test "a template with no emails selected adds no cohort email line to the new cohort's setup summary" do
    template = create_template(live_defaults(sequence: []))
    assert_equal [], template.dig("defaults", "cohort_email", "sequence")
    assert_no_email_writes do
      create_cohort(template, name: "No email cohort")
    end
    assert_nil response.parsed_body.dig("clone", "class_setup", "email")
  end

  test "with cohort email off in every school, template setup and cohort creation and copying match main" do
    template = create_template(live_defaults(sequence: [ entry("kickoff", @kickoff) ]))
    plain = create_template(base_defaults)
    SchoolSetting.where(school_id: [ @school.id, @other.id ]).find_each do |setting|
      setting.update!(features: setting.features.merge("cohort_emails" => false))
    end

    queries = capture_queries do
      get "/api/v1/class_templates", headers: auth
      assert_response :ok
      assert_not response.parsed_body.key?("email")

      post "/api/v1/class_templates", params: { name: "Off template", curriculum_id: @curriculum.id, defaults: live_defaults }, headers: auth, as: :json
      assert_response :created
      assert_not response.parsed_body.dig("template", "defaults").key?("cohort_email")

      # A resave keeps the stored email defaults without reading the library.
      patch "/api/v1/class_templates/#{template.fetch('id')}", params: { name: "Bootcamp template", curriculum_id: @curriculum.id,
        defaults: live_defaults(sequence: []) }, headers: auth, as: :json
      assert_response :created
      assert_equal template.dig("defaults", "cohort_email"), response.parsed_body.dig("template", "defaults", "cohort_email")

      @plain_cohort = create_cohort(plain, name: "Plain cohort", request_id: "plain-request")
      @template_cohort = create_cohort(template, name: "Template cohort", request_id: "template-request")
      assert_not response.parsed_body.dig("clone", "class_setup").key?("email")
      @template_cohort.update!(status: :active)
      post "/api/v1/cohorts/#{@template_cohort.id}/clone", params: { name: "Off copy", client_request_id: "off-copy-request",
        start_date: (LearningCalendar.today(school_id: @school.id) + 60).iso8601, staff_ids: [], staff_confirmed: true }, headers: auth, as: :json
      assert_response :created
      @off_copy = Cohort.find(response.parsed_body.dig("clone", "id"))
    end

    assert_empty queries.grep(EMAIL_TABLES), queries.grep(EMAIL_TABLES).join("\n")
    assert_not @plain_cohort.class_setup_snapshot.fetch("applied_defaults").key?("cohort_email")
    [ @plain_cohort, @template_cohort, @off_copy ].each { |cohort| assert_no_email_rows(cohort) }
    show_draft(@template_cohort)
    assert_equal "cohort_email_unavailable", response.parsed_body.fetch("code")
  end

  test "switch-off copies never persist email options from plain or email-bearing class templates" do
    templates = [ create_template(base_defaults), create_template(live_defaults) ]
    sources = templates.each_with_index.map do |template, index|
      create_cohort(template, name: "Source #{index}", request_id: "off-source-#{index}").tap { |cohort| cohort.update!(status: :active) }
    end
    @setting.update!(features: @setting.features.merge("cohort_emails" => false))

    queries = capture_queries do
      sources.each_with_index do |source, index|
        post "/api/v1/cohorts/#{source.id}/clone", params: {
          name: "Off copy #{index}", client_request_id: "off-draft-#{index}",
          start_date: (LearningCalendar.today(school_id: @school.id) + 60).iso8601,
          staff_ids: [], staff_confirmed: true
        }, headers: auth, as: :json
        assert_response :created
        assert_not response.parsed_body.dig("clone", "class_setup").key?("email")
        copy = Cohort.find(response.parsed_body.dig("clone", "id"))
        assert_not copy.class_setup_snapshot.fetch("applied_defaults").key?("cohort_email")
        assert_no_email_rows(copy)
      end
    end

    assert_empty queries.grep(/\b(?:INSERT INTO|UPDATE|DELETE FROM) "cohort_email_/), queries.join("\n")
  end

  test "converting a live template with an unresolved phase to self-paced does not block a personal-start-only draft" do
    travel_to Time.utc(2027, 1, 4, 15) do
      unresolved_live = { "live" => { "label" => "Live class", "start_anchor" => nil, "end_anchor" => nil } }
      live_template = create_template(base_defaults.merge(
        cohort_email: { sequence: [ entry("kickoff", @kickoff) ], phase_bindings: unresolved_live, roles: {} }
      ))

      # Convert Live -> Self-paced with a personal-start-only sequence while retaining live phase data on the template.
      patch "/api/v1/class_templates/#{live_template.fetch('id')}", params: {
        name: "Bootcamp template", curriculum_id: @curriculum.id,
        defaults: base_defaults.merge(
          course_delivery: "self_paced",
          cohort_email: { sequence: [ entry("checkin", @checkin) ], phase_bindings: unresolved_live, roles: {} }
        )
      }, headers: auth, as: :json
      assert_response :created
      converted = response.parsed_body.fetch("template")
      assert_equal unresolved_live, converted.dig("defaults", "cohort_email", "phase_bindings")

      cohort = create_cohort(converted, name: "Converted self-paced")
      assert cohort.self_paced?

      show_draft(cohort)
      assert_response :ok
      assert_equal unresolved_live, response.parsed_body.fetch("phase_bindings")
      assert_empty response.parsed_body.fetch("validation_errors")

      review = read_timeline(cohort)
      assert_empty review.fetch("validation_errors")
      assert review.fetch("can_approve")

      approve(cohort, review)
      assert_response :ok
    end
  end

  test "self-paced draft keeps reusable phases while validating only referenced and dependent phases" do
    milestone_email = CohortEmailTemplateVersion.create!(
      school: @school, template_key: "milestone-note", version: 1, name: "Milestone note",
      subject: "Milestone on {phase.milestone.start_date}", body: "Hello {first_name}",
      rules: {
        "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 1 },
        "signer_role_key" => "school", "variants" => []
      }
    )
    mixed_bindings = {
      "unused_live" => { "label" => "Unused live", "start_anchor" => nil, "end_anchor" => nil },
      "anchor_phase" => { "label" => "Anchor", "start_anchor" => { "kind" => "cohort_start" }, "end_anchor" => nil },
      "milestone" => {
        "label" => "Milestone",
        "start_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "anchor_phase", "days" => 7 },
        "end_anchor" => nil
      }
    }
    template = create_template(base_defaults.merge(
      course_delivery: "self_paced",
      cohort_email: { sequence: [ entry("milestone", milestone_email) ], phase_bindings: mixed_bindings, roles: {} }
    ))

    cohort = create_cohort(template, name: "Self-paced with milestone")
    show_draft(cohort)
    assert_response :ok
    draft = response.parsed_body
    assert_equal %w[anchor_phase milestone unused_live], draft.fetch("phase_bindings").keys.sort
    assert_equal (cohort.start_date + 7).iso8601, draft.dig("resolved_phases", "milestone", "start_date")
    assert_empty draft.fetch("validation_errors")

    # If the intentionally referenced phase itself is unresolved, validation still catches it.
    broken_bindings = mixed_bindings.merge("milestone" => { "label" => "Milestone", "start_anchor" => nil, "end_anchor" => nil })
    broken_template = create_template(base_defaults.merge(
      course_delivery: "self_paced",
      cohort_email: { sequence: [ entry("milestone", milestone_email) ], phase_bindings: broken_bindings, roles: {} }
    ))
    broken_cohort = create_cohort(broken_template, name: "Broken milestone self-paced", request_id: "broken-milestone-req")
    show_draft(broken_cohort)
    assert_response :ok
    assert_equal %w[anchor_phase milestone unused_live], response.parsed_body.fetch("phase_bindings").keys.sort
    errors = response.parsed_body.fetch("validation_errors")
    assert_includes errors.pluck("path"), "phase_bindings.milestone.start_anchor"
    assert_not_includes errors.pluck("path"), "phase_bindings.unused_live.start_anchor"
  end

  test "self-paced draft ignores unused inherited phase aliases while keeping explicit and used alias checks" do
    travel_to Time.utc(2027, 1, 4, 15) do
      @setting.update!(cohort_email_defaults: @setting.cohort_email_defaults.merge(
        "field_alias_bindings" => { "live_start_date" => "live", "live_class_link" => "live" }
      ))
      unresolved_live = { "live" => { "label" => "Live class", "start_anchor" => nil, "end_anchor" => nil } }

      # Case 1: inherited unused aliases with unresolved Live phase in template snapshot.
      template = create_template(base_defaults.merge(
        course_delivery: "self_paced",
        cohort_email: { sequence: [ entry("checkin", @checkin) ], phase_bindings: unresolved_live, roles: {} }
      ))
      cohort = create_cohort(template, name: "Self-paced inherited aliases", request_id: "sp-inherited-alias-1")
      show_draft(cohort)
      assert_response :ok
      assert_empty response.parsed_body.fetch("validation_errors")
      review = read_timeline(cohort)
      assert_empty review.fetch("validation_errors")
      assert review.fetch("can_approve")
      approve(cohort, review)
      assert_response :ok

      # Case 2: inherited unused aliases when the template has no live phase at all.
      empty_phases_template = create_template(base_defaults.merge(
        course_delivery: "self_paced",
        cohort_email: { sequence: [ entry("checkin", @checkin) ], phase_bindings: {}, roles: {} }
      ))
      cohort_no_live = create_cohort(empty_phases_template, name: "Self-paced no live phase", request_id: "sp-inherited-alias-2")
      show_draft(cohort_no_live)
      assert_response :ok
      assert_empty response.parsed_body.fetch("validation_errors")
      review_no_live = read_timeline(cohort_no_live)
      assert review_no_live.fetch("can_approve")
      approve(cohort_no_live, review_no_live)
      assert_response :ok

      # Explicit cohort alias pointing to a missing phase still reports unresolved_alias.
      update_draft(cohort_no_live, field_alias_bindings: { live_start_date: "missing_phase" })
      assert_response :ok
      assert_includes response.parsed_body.fetch("validation_errors").pluck("code"), "unresolved_alias"

      # Unrelated school-only self-paced cohort still reports unresolved_alias.
      school_only = Cohort.create!(school_id: @school.id, name: "School-only self-paced", curriculum: @curriculum,
        start_date: Date.new(2027, 2, 1), status: :upcoming, course_delivery: :self_paced)
      show_draft(school_only)
      assert_response :ok
      assert_includes response.parsed_body.fetch("validation_errors").pluck("code"), "unresolved_alias"

      # Live class-template cohort still reports missing_anchor / unresolved_alias normally.
      live_template = create_template(base_defaults.merge(
        course_delivery: "program",
        cohort_email: { sequence: [ entry("checkin", @checkin) ], phase_bindings: unresolved_live, roles: {} }
      ))
      live_cohort = create_cohort(live_template, name: "Live unresolved phase", request_id: "live-unresolved-alias")
      show_draft(live_cohort)
      assert_response :ok
      assert_includes response.parsed_body.fetch("validation_errors").pluck("code"), "missing_anchor"
    end
  end

  test "personal-start email with phase date and fallback keeps resolved date, uses fallback when unavailable, and validates enabled variant aliases" do
    travel_to Time.utc(2027, 1, 4, 15) do
      @setting.update!(cohort_email_defaults: @setting.cohort_email_defaults.merge(
        "field_alias_bindings" => { "live_start_date" => "live" }
      ))
      fallback_email = CohortEmailTemplateVersion.create!(
        school: @school, template_key: "milestone-fallback", version: 1, name: "Milestone fallback",
        subject: "Milestone {phase.milestone.start_date}",
        body: "Hello {first_name}. Starts {phase.milestone.start_date}. Ends {phase.milestone.end_date}.",
        rules: {
          "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 1 },
          "signer_role_key" => "school",
          "fields" => {
            "phase.milestone.start_date" => "the scheduled date",
            "phase.milestone.end_date" => "the closing date"
          },
          "variants" => [
            {
              "key" => "not-started", "progress_filter" => "not_started", "enabled" => false,
              "category" => "optional", "subject" => "Live {live_start_date}",
              "body" => "Hi {first_name}, live begins {live_start_date}."
            }
          ]
        }
      )
      bindings = {
        "live" => { "label" => "Live class", "start_anchor" => nil, "end_anchor" => nil },
        "anchor_phase" => { "label" => "Anchor", "start_anchor" => { "kind" => "cohort_start" }, "end_anchor" => nil },
        "milestone" => {
          "label" => "Milestone",
          "start_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "anchor_phase", "days" => 5 },
          "end_anchor" => nil
        }
      }
      template = create_template(base_defaults.merge(
        course_delivery: "self_paced",
        cohort_email: { sequence: [ entry("milestone", fallback_email) ], phase_bindings: bindings, roles: {} }
      ))
      cohort = create_cohort(template, name: "Fallback self-paced", request_id: "sp-fallback-req")
      expected_date = (cohort.start_date + 5).strftime("%B %-d, %Y")

      review = read_timeline(cohort)
      assert_empty review.fetch("validation_errors")
      assert review.fetch("can_approve")

      # Preview uses the actual resolved start_date (not fallback) and uses fallback for unavailable end_date.
      membership = @school.school_memberships.find_by!(user: @admin)
      context = SchoolContext.new(user_id: @admin.id, school_id: @school.id, school_slug: @school.slug,
        membership_id: membership.id, state: membership.state, role: membership.role)
      rendered = CohortEmails::Preview.new(cohort, school: @school, context: context, setting: @setting,
        template_key: nil, entry_key: "milestone").synthetic
      assert_includes rendered.fetch(:body), "Starts #{expected_date}."
      assert_not_includes rendered.fetch(:body), "the scheduled date"
      assert_includes rendered.fetch(:body), "Ends the closing date."

      # Approval succeeds and matches ApprovedInputs snapshot.
      approve(cohort, review)
      assert_response :ok
      revision = CohortEmailScheduleRevision.where(cohort: cohort).order(revision: :desc).first!
      snapshot = revision.schedule_snapshot.fetch("entries").sole
      inputs = CohortEmails::ApprovedInputs.new(cohort, school: @school, setting: @setting,
        configuration: CohortEmailConfiguration.find_by!(cohort: cohort), context: context, now: Time.current)
      fields = inputs.field_names(fallback_email, snapshot.fetch("rules"))
      assert inputs.matches_snapshot?(snapshot, fallback_email, snapshot.fetch("signer_inputs"), fields, source_kind: "event_trigger")

      # Enabling a variant referencing {live_start_date} and {live_class_link} with explicit safe fallbacks succeeds
      # even when the live phase has missing anchors or inherited aliases point to a missing phase.
      fallback_with_variant_default = CohortEmailTemplateVersion.create!(
        school: @school, template_key: "milestone-fallback-v2", version: 1, name: "Milestone fallback variant",
        subject: "Milestone {phase.milestone.start_date}",
        body: "Hello {first_name}. Live: {live_start_date} ({live_class_link}).",
        rules: {
          "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 1 },
          "signer_role_key" => "school",
          "fields" => {
            "phase.milestone.start_date" => "the scheduled date",
            "live_start_date" => "the live date",
            "live_class_link" => "the class dashboard"
          },
          "variants" => [
            {
              "key" => "not-started", "progress_filter" => "not_started", "enabled" => true,
              "category" => "optional", "subject" => "Live {live_start_date}",
              "body" => "Hi {first_name}, live begins {live_start_date}."
            }
          ]
        }
      )
      update_draft(cohort, sequence_overrides: {
        mode: "custom",
        entries: [ entry("milestone", fallback_with_variant_default, { "not-started" => true }) ],
        omitted_keys: []
      })
      assert_response :ok
      assert_empty response.parsed_body.fetch("validation_errors")
      assert_equal %w[anchor_phase live milestone], response.parsed_body.fetch("phase_bindings").keys.sort

      fallback_review = read_timeline(cohort)
      assert_empty fallback_review.fetch("validation_errors")
      assert fallback_review.fetch("can_approve")
      fallback_rendered = CohortEmails::Preview.new(cohort, school: @school, context: context, setting: @setting,
        template_key: nil, entry_key: "milestone").synthetic
      assert_includes fallback_rendered.fetch(:subject), "Milestone #{expected_date}"
      assert_includes fallback_rendered.fetch(:body), "Live: the live date (the class dashboard)."

      # Removing the live phase entirely still allows approval via unresolved inherited aliases when fallbacks are set.
      update_draft(cohort, phase_bindings: bindings.except("live"))
      assert_response :ok
      assert_empty response.parsed_body.fetch("validation_errors")

      # Contrasting case 1: required {live_start_date} without fallback fails on unresolved inherited alias / missing phase.
      required_live_email = CohortEmailTemplateVersion.create!(
        school: @school, template_key: "milestone-required-live", version: 1, name: "Required live date",
        subject: "Live {live_start_date}",
        body: "Hello {first_name}, live begins {live_start_date}.",
        rules: {
          "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 1 },
          "signer_role_key" => "school",
          "variants" => []
        }
      )
      update_draft(cohort,
        phase_bindings: bindings,
        sequence_overrides: { mode: "custom", entries: [ entry("milestone", required_live_email) ], omitted_keys: [] })
      assert_response :ok
      assert_includes response.parsed_body.fetch("validation_errors").pluck("path"), "phase_bindings.live.start_anchor"

      # Contrasting case 2: an explicit (non-inherited) alias pointing to a missing phase still fails strictly even with fallbacks.
      update_draft(cohort,
        field_alias_bindings: { "live_start_date" => "missing_phase" },
        sequence_overrides: { mode: "custom", entries: [ entry("milestone", fallback_with_variant_default, { "not-started" => true }) ], omitted_keys: [] })
      assert_response :ok
      assert_includes response.parsed_body.fetch("validation_errors").pluck("path"), "field_alias_bindings.live_start_date"
    end
  end

  test "self-paced class template scopes phase validation to consumed selections and fails on consumed cycles, chronology, session or progress" do
    travel_to Time.utc(2027, 1, 4, 15) do
      start_only_email = CohortEmailTemplateVersion.create!(
        school: @school, template_key: "milestone-start-only", version: 1, name: "Milestone start only",
        subject: "Starts {phase.milestone.start_date}",
        body: "Hello {first_name}, milestone begins {phase.milestone.start_date}.",
        rules: {
          "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "milestone", "offset_days" => 0 },
          "signer_role_key" => "school",
          "variants" => []
        }
      )
      unassigned_module = @curriculum.modules.create!(name: "Optional Extra", position: 2, day_offset: 14, schedule_days: "weekdays", total_days: 5)
      template_bindings = {
        "anchor_phase" => {
          "label" => "Anchor",
          "start_anchor" => { "kind" => "cohort_start" },
          "end_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "missing_phase", "days" => 2 }
        },
        "milestone" => {
          "label" => "Milestone",
          "start_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "anchor_phase", "days" => 5 },
          "end_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "missing_phase", "days" => 10 }
        }
      }
      template = create_template(base_defaults.merge(
        course_delivery: "self_paced",
        cohort_email: { sequence: [ entry("milestone", start_only_email) ], phase_bindings: template_bindings, roles: {} }
      ))
      cohort = create_cohort(template, name: "Scoped self-paced", request_id: "sp-scoped-req")
      inactive_session = cohort.office_hours.create!(
        school_id: @school.id, title: "Archived live", event_kind: :live_class,
        meeting_url: "https://meet.example.test/archived-live",
        starts_at: Time.utc(2027, 2, 10, 18), ends_at: Time.utc(2027, 2, 10, 19),
        timezone: @school.time_zone, recurrence: :once, active: false
      )

      # Required start succeeds despite unused stale end offset, inactive session, and unassigned progress modules.
      noisy_bindings = template_bindings.merge(
        "milestone" => template_bindings.fetch("milestone").merge(
          "session_office_hour_id" => inactive_session.id,
          "progress_module_ids" => [ unassigned_module.id ]
        )
      )
      update_draft(cohort, phase_bindings: noisy_bindings)
      assert_response :ok, response.body
      assert_empty response.parsed_body.fetch("validation_errors")

      review = read_timeline(cohort)
      assert_empty review.fetch("validation_errors")
      assert review.fetch("can_approve")
      approve(cohort, review)
      assert_response :ok

      # Also succeeds when unused end_anchor resolves earlier than start_anchor, and preview/snapshot agree on start_date.
      unused_contradictory = noisy_bindings.merge(
        "milestone" => noisy_bindings.fetch("milestone").merge(
          "end_anchor" => { "kind" => "cohort_start" }
        )
      )
      update_draft(cohort, phase_bindings: unused_contradictory)
      assert_response :ok, response.body
      assert_empty response.parsed_body.fetch("validation_errors")
      review_contradictory_unused = read_timeline(cohort)
      assert_empty review_contradictory_unused.fetch("validation_errors")
      assert_not review_contradictory_unused.fetch("needs_reapproval")
      assert review_contradictory_unused.dig("last_approval", "active")

      membership = @school.school_memberships.find_by!(user: @admin)
      context = SchoolContext.new(user_id: @admin.id, school_id: @school.id, school_slug: @school.slug,
        membership_id: membership.id, state: membership.state, role: membership.role)
      expected_start = (cohort.start_date + 5).strftime("%B %-d, %Y")
      rendered = CohortEmails::Preview.new(cohort, school: @school, context: context, setting: @setting,
        template_key: nil, entry_key: "milestone").synthetic
      assert_includes rendered.fetch(:body), "milestone begins #{expected_start}."

      # A different library template can use both dates, even when the draft only needs the start.
      both_boundaries_email = CohortEmailTemplateVersion.create!(
        school: @school, template_key: "milestone-both-dates", version: 1, name: "Milestone both dates",
        subject: "Milestone {phase.milestone.start_date} to {phase.milestone.end_date}",
        body: "Hello {first_name}",
        rules: {
          "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "milestone", "offset_days" => 0 },
          "fields" => { "phase.milestone.end_date" => "the published end date" },
          "signer_role_key" => "school", "variants" => []
        }
      )
      library_preview = CohortEmails::Preview.new(cohort, school: @school, context: context, setting: @setting,
        template_key: both_boundaries_email.template_key, entry_key: nil)
      error = assert_raises(CohortEmails::Preview::Unavailable) { library_preview.synthetic }
      assert_equal "phase.milestone.start_date", error.field

      revision = CohortEmailScheduleRevision.where(cohort: cohort).order(revision: :desc).first!
      snapshot = revision.schedule_snapshot.fetch("entries").sole
      inputs = CohortEmails::ApprovedInputs.new(cohort, school: @school, setting: @setting,
        configuration: CohortEmailConfiguration.find_by!(cohort: cohort), context: context, now: Time.current)
      fields = inputs.field_names(start_only_email, snapshot.fetch("rules"))
      assert inputs.matches_snapshot?(snapshot, start_only_email, snapshot.fetch("signer_inputs"), fields, source_kind: "fixed_schedule")

      # Contrasting case 1: cycle on a consumed boundary fails with cyclic_anchor.
      cyclic_bindings = template_bindings.merge(
        "anchor_phase" => {
          "label" => "Anchor",
          "start_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "milestone", "days" => 1 },
          "end_anchor" => nil
        }
      )
      update_draft(cohort, phase_bindings: cyclic_bindings)
      assert_response :ok
      assert_includes response.parsed_body.fetch("validation_errors").pluck("code"), "cyclic_anchor"

      # Contrasting case 2: contradictory active chronology when BOTH start and end are consumed fails with contradictory_dates.
      update_draft(cohort,
        phase_bindings: unused_contradictory,
        sequence_overrides: { mode: "custom", entries: [ entry("milestone", both_boundaries_email) ], omitted_keys: [] })
      assert_response :ok
      assert_includes response.parsed_body.fetch("validation_errors").pluck("code"), "contradictory_dates"

      # Contrasting case 3: consumed inactive session fails with unresolved_session.
      session_email = CohortEmailTemplateVersion.create!(
        school: @school, template_key: "milestone-session", version: 1, name: "Milestone session",
        subject: "Join session",
        body: "Hello {first_name}, join at {phase.milestone.session_link}",
        rules: {
          "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "milestone", "offset_days" => 0 },
          "signer_role_key" => "school", "variants" => []
        }
      )
      update_draft(cohort,
        phase_bindings: noisy_bindings,
        sequence_overrides: { mode: "custom", entries: [ entry("milestone", session_email) ], omitted_keys: [] })
      assert_response :ok
      assert_includes response.parsed_body.fetch("validation_errors").pluck("code"), "unresolved_session"

      # Contrasting case 4: consumed unassigned progress modules fail with unresolved_progress.
      progress_email = CohortEmailTemplateVersion.create!(
        school: @school, template_key: "milestone-progress", version: 1, name: "Milestone progress",
        subject: "Progress check",
        body: "Hello {first_name}",
        rules: {
          "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "milestone", "offset_days" => 0 },
          "progress_scope" => { "kind" => "phase", "phase_key" => "milestone" },
          "signer_role_key" => "school", "variants" => []
        }
      )
      update_draft(cohort,
        phase_bindings: noisy_bindings,
        sequence_overrides: { mode: "custom", entries: [ entry("milestone", progress_email) ], omitted_keys: [] })
      assert_response :ok
      assert_includes response.parsed_body.fetch("validation_errors").pluck("code"), "unresolved_progress"
    end
  end

  test "CSG reserved school_settings id=1 with school_id NULL enables class template email for active CSG only" do
    csg = School.csg
    csg_setting = SchoolSetting.find_by(id: 1) || SchoolSetting.create!(id: 1)
    csg_setting.update_columns(
      school_id: nil,
      cohort_email_reply_to: "help@example.test",
      features: (csg_setting.features || {}).merge("class_templates" => true, "cohort_emails" => true)
    )
    SchoolCommunityPolicy.find_or_create_by!(school: csg, version: "2026-12-04") do |policy|
      policy.privacy_url = "https://example.test/privacy"
      policy.terms_url = "https://example.test/terms"
      policy.deletion_url = "https://example.test/delete"
    end
    csg_admin = User.create!(clerk_id: "csg-template-admin", email: "csg-template-admin@example.test",
      role: :admin, first_name: "Casey", last_name: "Example")
    csg.school_memberships.create!(user: csg_admin, role: :admin, state: :active)

    csg_headers = { "Authorization" => "Bearer #{csg_admin.clerk_id}", "X-School-Slug" => csg.slug }
    get "/api/v1/class_templates", headers: csg_headers
    assert_response :ok
    assert response.parsed_body.key?("email"), "Expected /class_templates to include email for active CSG with reserved id=1 school_id=NULL"

    # Two-school boundary: another active school with no own school_settings row must not inherit CSG's reserved id=1 row.
    unconfigured_school = School.create!(slug: "no-setting-school", name: "No Setting School", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ csg.slug, @school.slug, @other.slug, unconfigured_school.slug ].join(",")
    assert_not ClassTemplateEmailDefaults.enabled?(unconfigured_school.id)

    # Disabling cohort_emails on CSG's reserved row omits email again.
    csg_setting.update_columns(features: csg_setting.features.merge("cohort_emails" => false))
    get "/api/v1/class_templates", headers: csg_headers
    assert_response :ok
    assert_not response.parsed_body.key?("email")
  end

  test "first sequence save and first version adoption retain class snapshot phases without recreating them" do
    travel_to Time.utc(2027, 1, 4, 15) do
      milestone_email = CohortEmailTemplateVersion.create!(
        school: @school, template_key: "milestone-added", version: 1, name: "Milestone added",
        subject: "Milestone {phase.milestone.start_date}", body: "Hello {first_name}",
        rules: {
          "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "milestone", "offset_days" => 0 },
          "signer_role_key" => "school", "variants" => []
        }
      )
      bindings = {
        "live" => { "label" => "Live class", "start_anchor" => nil, "end_anchor" => nil },
        "milestone" => { "label" => "Milestone", "start_anchor" => { "kind" => "cohort_start" }, "end_anchor" => nil }
      }
      template = create_template(base_defaults.merge(
        course_delivery: "self_paced",
        cohort_email: { sequence: [ entry("checkin", @checkin) ], phase_bindings: bindings, roles: {} }
      ))

      # 1) First sequence save adds an email newly requiring milestone without sending phase_bindings.
      cohort_save = create_cohort(template, name: "First save add phase email", request_id: "sp-first-save")
      update_draft(cohort_save, sequence_overrides: {
        mode: "custom",
        entries: [ entry("checkin", @checkin), entry("milestone", milestone_email) ],
        omitted_keys: []
      })
      assert_response :ok, response.body
      assert_equal %w[live milestone], response.parsed_body.fetch("phase_bindings").keys.sort
      assert_equal cohort_save.start_date.iso8601, response.parsed_body.dig("resolved_phases", "milestone", "start_date")
      assert_empty response.parsed_body.fetch("validation_errors")
      review_save = read_timeline(cohort_save)
      assert review_save.fetch("can_approve")
      approve(cohort_save, review_save)
      assert_response :ok

      # 2) First write via version adoption adopts checkin_v2 which newly requires milestone.
      cohort_adopt = create_cohort(template, name: "First write adopt phase email", request_id: "sp-first-adopt")
      checkin_v2 = CohortEmailTemplateVersion.create!(
        school: @school, template_key: @checkin.template_key, version: 2, name: "Check-in v2",
        subject: "Check-in before {phase.milestone.start_date}", body: "Hello {first_name}",
        rules: {
          "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 },
          "signer_role_key" => "school", "variants" => []
        }
      )
      before_adopt = read_timeline(cohort_adopt)
      assert_equal checkin_v2.id, before_adopt.fetch("entries").sole.dig("newer_template", "id")
      patch "/api/v1/cohorts/#{cohort_adopt.id}/email_schedule/template", params: {
        activation_version: before_adopt.fetch("activation_version"),
        draft_fingerprint: before_adopt.fetch("draft_fingerprint"),
        entry_key: "checkin",
        template_version_id: checkin_v2.id
      }, headers: auth, as: :json
      assert_response :ok, response.body
      after_adopt = response.parsed_body
      assert_empty after_adopt.fetch("validation_errors")
      assert after_adopt.fetch("can_approve")
      assert_equal %w[live milestone], CohortEmailConfiguration.find_by!(cohort: cohort_adopt).phase_bindings.keys.sort
      approve(cohort_adopt, after_adopt)
      assert_response :ok
    end
  end

  test "mixed self-paced cohort omitting its sole live email keeps form phase bindings and approves" do
    travel_to Time.utc(2027, 1, 4, 15) do
      unresolved_live = { "live" => { "label" => "Live class", "start_anchor" => nil, "end_anchor" => nil } }
      template = create_template(base_defaults.merge(
        course_delivery: "self_paced",
        cohort_email: { sequence: [ entry("checkin", @checkin), entry("kickoff", @kickoff) ], phase_bindings: unresolved_live, roles: {} }
      ))
      cohort = create_cohort(template, name: "Mixed self-paced omit live", request_id: "sp-omit-live")

      # Initially blocked because kickoff uses unresolved live phase.
      initial_review = read_timeline(cohort)
      assert_not initial_review.fetch("can_approve")
      assert_includes initial_review.fetch("validation_errors").pluck("path"), "phase_bindings.live.start_anchor"

      # Omit kickoff while saving the form's phase_bindings (including an intentional cohort phase edit).
      form_bindings = unresolved_live.merge(
        "custom_note" => { "label" => "Custom cohort phase", "start_anchor" => { "kind" => "cohort_start" }, "end_anchor" => nil }
      )
      update_draft(cohort,
        phase_bindings: form_bindings,
        sequence_overrides: { mode: "custom", entries: [ entry("checkin", @checkin) ], omitted_keys: [ "kickoff" ] })
      assert_response :ok, response.body
      assert_equal form_bindings, response.parsed_body.fetch("phase_bindings")
      assert_empty response.parsed_body.fetch("validation_errors")

      review = read_timeline(cohort)
      assert_empty review.fetch("validation_errors")
      assert review.fetch("can_approve")
      approve(cohort, review)
      assert_response :ok
      assert_equal form_bindings, CohortEmailConfiguration.find_by!(cohort: cohort).phase_bindings
    end
  end

  test "changing curriculum while cohort email is off preserves non-module phases and clears stale module references" do
    mixed_bindings = @live_bindings.merge(
      "orientation" => {
        "label" => "Orientation",
        "start_anchor" => { "kind" => "cohort_start" },
        "end_anchor" => { "kind" => "offset", "relative_to" => "cohort_start", "days" => 3 }
      }
    )
    template = create_template(base_defaults.merge(
      cohort_email: { sequence: [ entry("kickoff", @kickoff), entry("prework", @prework) ], phase_bindings: mixed_bindings, roles: @roles }
    ))
    other_curriculum = Curriculum.create!(school_id: @school.id, name: "Web Dev", status: :active)
    other_module = other_curriculum.modules.create!(name: "Intro", position: 0, day_offset: 0, schedule_days: "weekdays", total_days: 5)
    @setting.update!(features: @setting.features.merge("cohort_emails" => false))

    other_defaults = base_defaults.merge(
      modules: [ { module_id: other_module.id, name: other_module.name, assigned: true, release_pattern: other_module.schedule_days, start: nil, day_offset: 0 } ],
      phases: []
    )
    updated = nil
    queries = capture_queries do
      patch "/api/v1/class_templates/#{template.fetch('id')}", params: {
        name: "Bootcamp template", curriculum_id: other_curriculum.id, defaults: other_defaults
      }, headers: auth, as: :json
      assert_response :created, response.body
      updated = response.parsed_body.fetch("template")
    end

    assert_empty queries.grep(EMAIL_TABLES), queries.grep(EMAIL_TABLES).join("\n")
    bindings = updated.dig("defaults", "cohort_email", "phase_bindings")
    assert_equal mixed_bindings.fetch("orientation"), bindings.fetch("orientation")
    assert_equal({ "kind" => "cohort_start" }, bindings.dig("prework", "start_anchor"))
    assert_nil bindings.dig("prework", "end_anchor")
    assert_equal [], bindings.dig("prework", "progress_module_ids")
    assert_nil bindings.dig("live", "start_anchor")
    assert_equal mixed_bindings.dig("live", "end_anchor"), bindings.dig("live", "end_anchor")
    assert_equal template.dig("defaults", "cohort_email", "sequence"), updated.dig("defaults", "cohort_email", "sequence")
    assert_equal @roles, updated.dig("defaults", "cohort_email", "roles")

    # After re-enabling cohort email, the template remains inspectable and savable with clean repair state.
    @setting.update!(features: @setting.features.merge("cohort_emails" => true))
    get "/api/v1/class_templates", headers: auth
    assert_response :ok
    listed = response.parsed_body.fetch("templates").find { |row| row.fetch("id") == updated.fetch("id") }
    assert_equal bindings, listed.dig("defaults", "cohort_email", "phase_bindings")

    patch "/api/v1/class_templates/#{updated.fetch('id')}", params: {
      name: "Bootcamp template", curriculum_id: other_curriculum.id,
      defaults: other_defaults.merge(cohort_email: updated.dig("defaults", "cohort_email"))
    }, headers: auth, as: :json
    assert_response :created, response.body

    cohort = create_cohort(response.parsed_body.fetch("template"), name: "Moved curriculum cohort")
    show_draft(cohort)
    assert_response :ok
    assert_equal cohort.start_date.iso8601, response.parsed_body.dig("resolved_phases", "orientation", "start_date")
    assert_equal (cohort.start_date + 3).iso8601, response.parsed_body.dig("resolved_phases", "orientation", "end_date")
    assert_equal cohort.start_date.iso8601, response.parsed_body.dig("resolved_phases", "prework", "start_date")
    assert_nil response.parsed_body.dig("resolved_phases", "prework", "end_date")
    assert_not_includes response.parsed_body.fetch("validation_errors").pluck("path"), "phase_bindings.prework.end_anchor"
    assert_includes response.parsed_body.fetch("validation_errors").pluck("code"), "missing_anchor"

    # A live template with a personal-start email whose only module boundary was an unused end_anchor
    # clears that boundary to nil and stays approvable without a spurious unresolved_anchor.
    personal_live_template = create_template(base_defaults.merge(
      cohort_email: {
        sequence: [ entry("checkin", @checkin) ],
        phase_bindings: {
          "prework" => {
            "label" => "Prework",
            "start_anchor" => { "kind" => "cohort_start" },
            "end_anchor" => { "kind" => "module_end", "module_id" => @prework_module.id }
          }
        },
        roles: {}
      }
    ))
    @setting.update!(features: @setting.features.merge("cohort_emails" => false))
    patch "/api/v1/class_templates/#{personal_live_template.fetch('id')}", params: {
      name: "Personal live template", curriculum_id: other_curriculum.id, defaults: other_defaults
    }, headers: auth, as: :json
    assert_response :created, response.body
    moved_personal = response.parsed_body.fetch("template")
    assert_nil moved_personal.dig("defaults", "cohort_email", "phase_bindings", "prework", "end_anchor")
    @setting.update!(features: @setting.features.merge("cohort_emails" => true))

    travel_to Time.utc(2027, 1, 4, 15) do
      personal_cohort = create_cohort(moved_personal, name: "Moved personal live cohort", request_id: "moved-personal-live")
      review = read_timeline(personal_cohort)
      assert_empty review.fetch("validation_errors")
      assert review.fetch("can_approve")
      approve(personal_cohort, review)
      assert_response :ok
    end
  end

  test "copying a template-derived cohort without email defaults stays empty while ordinary copies inherit school defaults" do
    @setting.update!(cohort_email_defaults: @setting.cohort_email_defaults.merge(
      "sequence" => [ { "key" => "school-checkin", "template_key" => @checkin.template_key, "variant_overrides" => {} } ]
    ))
    plain_template = create_template(base_defaults)
    assert_not plain_template.dig("defaults").key?("cohort_email")

    template_source = create_cohort(plain_template, name: "Template source without email", request_id: "template-no-email-src")
    template_source.update!(status: :active)
    ordinary_source = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Ordinary running cohort",
      start_date: LearningCalendar.today(school_id: @school.id) + 10, status: :active
    )

    copy_start = (LearningCalendar.today(school_id: @school.id) + 60).iso8601
    post "/api/v1/cohorts/#{template_source.id}/clone", params: {
      name: "Copied template cohort", client_request_id: "copy-template-no-email",
      start_date: copy_start, staff_ids: [], staff_confirmed: true
    }, headers: auth, as: :json
    assert_response :created, response.body
    assert_nil response.parsed_body.dig("clone", "class_setup", "email")
    template_copy = Cohort.find(response.parsed_body.dig("clone", "id"))
    assert_equal({ "sequence" => [] }, template_copy.class_setup_snapshot.dig("applied_defaults", "cohort_email"))
    show_draft(template_copy)
    assert_response :ok
    assert_empty response.parsed_body.dig("sequence_overrides", "entries")

    post "/api/v1/cohorts/#{ordinary_source.id}/clone", params: {
      name: "Copied ordinary cohort", client_request_id: "copy-ordinary-school-email",
      start_date: copy_start, staff_ids: [], staff_confirmed: true
    }, headers: auth, as: :json
    assert_response :created, response.body
    ordinary_copy = Cohort.find(response.parsed_body.dig("clone", "id"))
    assert_not ordinary_copy.class_setup_snapshot.fetch("applied_defaults").key?("cohort_email")
    show_draft(ordinary_copy)
    assert_response :ok
    assert_equal [ "school-checkin" ], response.parsed_body.dig("sequence_overrides", "entries").pluck("key")
  end

  test "class templates stay readable and savable when cohort email template storage is unavailable" do
    existing = create_template(live_defaults(sequence: [ entry("kickoff", @kickoff) ]))

    CohortEmailTemplateVersion.stub(:table_exists?, false) do
      queries = capture_queries do
        get "/api/v1/class_templates", headers: auth
        assert_response :ok
        assert_not response.parsed_body.key?("email")
        assert_includes response.parsed_body.fetch("templates").pluck("id"), existing.fetch("id")

        post "/api/v1/class_templates", params: { name: "Ordinary template", curriculum_id: @curriculum.id, defaults: base_defaults },
          headers: auth, as: :json
        assert_response :created
        assert_not response.parsed_body.dig("template", "defaults").key?("cohort_email")

        patch "/api/v1/class_templates/#{existing.fetch('id')}", params: { name: "Bootcamp template", curriculum_id: @curriculum.id,
          defaults: base_defaults }, headers: auth, as: :json
        assert_response :created
        assert_equal existing.dig("defaults", "cohort_email"), response.parsed_body.dig("template", "defaults", "cohort_email")
      end

      assert_empty queries.grep(EMAIL_TABLES), queries.grep(EMAIL_TABLES).join("\n")
    end
  end

  test "superseded version pinning allows same-entry resave and reorder but rejects cross-key reuse" do
    template = create_template(live_defaults(sequence: [ entry("prework", @prework), entry("kickoff", @kickoff) ]))

    prework_v2 = version("prework-welcome", number: 2, phase: "prework", offset: 1)
    kickoff_v2 = version("live-kickoff", number: 2, phase: "live", offset: -2)

    # Same-entry superseded resave and reorder succeed.
    patch "/api/v1/class_templates/#{template.fetch('id')}", params: {
      name: "Bootcamp template", curriculum_id: @curriculum.id,
      defaults: live_defaults(sequence: [ entry("kickoff", @kickoff), entry("prework", @prework) ])
    }, headers: auth, as: :json
    assert_response :created, response.body
    reordered = response.parsed_body.fetch("template")
    assert_equal [ [ "kickoff", @kickoff.id ], [ "prework", @prework.id ] ],
      reordered.dig("defaults", "cohort_email", "sequence").map { |row| row.values_at("key", "template_version_id") }

    # Cross-key superseded reuse is rejected: renamed key, duplicated onto a new key alongside the pinned key,
    # and swapped superseded versions across existing keys.
    {
      "renamed entry key" => [ entry("prework-renamed", @prework), entry("kickoff", @kickoff) ],
      "new entry key alongside pinned entry" => [ entry("prework", @prework), entry("prework-copy", @prework) ],
      "swapped superseded entries" => [ entry("prework", @kickoff), entry("kickoff", @prework) ]
    }.each do |label, sequence|
      assert_no_difference "ClassTemplate.count", label do
        patch "/api/v1/class_templates/#{reordered.fetch('id')}", params: {
          name: "Bootcamp template", curriculum_id: @curriculum.id,
          defaults: live_defaults(sequence: sequence)
        }, headers: auth, as: :json
        assert_response :unprocessable_entity, label
      end
    end

    # Removing a superseded entry succeeds, and re-adding that superseded version later is rejected.
    patch "/api/v1/class_templates/#{reordered.fetch('id')}", params: {
      name: "Bootcamp template", curriculum_id: @curriculum.id,
      defaults: live_defaults(sequence: [ entry("kickoff", @kickoff) ])
    }, headers: auth, as: :json
    assert_response :created, response.body
    removed = response.parsed_body.fetch("template")
    assert_equal [ [ "kickoff", @kickoff.id ] ],
      removed.dig("defaults", "cohort_email", "sequence").map { |row| row.values_at("key", "template_version_id") }

    assert_no_difference "ClassTemplate.count" do
      patch "/api/v1/class_templates/#{removed.fetch('id')}", params: {
        name: "Bootcamp template", curriculum_id: @curriculum.id,
        defaults: live_defaults(sequence: [ entry("kickoff", @kickoff), entry("prework", @prework) ])
      }, headers: auth, as: :json
      assert_response :unprocessable_entity
    end

    # Active current versions remain selectable on existing, new, and multiple entry keys, while archived versions stay blocked.
    archived_only = version("archived-note", phase: "prework", offset: 2)
    archived_only.archive!
    assert_no_difference "ClassTemplate.count" do
      patch "/api/v1/class_templates/#{removed.fetch('id')}", params: {
        name: "Bootcamp template", curriculum_id: @curriculum.id,
        defaults: live_defaults(sequence: [ entry("kickoff", @kickoff), entry("archived", archived_only) ])
      }, headers: auth, as: :json
      assert_response :unprocessable_entity
    end

    patch "/api/v1/class_templates/#{removed.fetch('id')}", params: {
      name: "Bootcamp template", curriculum_id: @curriculum.id,
      defaults: live_defaults(sequence: [ entry("kickoff", kickoff_v2), entry("prework", prework_v2), entry("prework-followup", prework_v2) ])
    }, headers: auth, as: :json
    assert_response :created, response.body
    upgraded = response.parsed_body.fetch("template")
    assert_equal [ [ "kickoff", kickoff_v2.id ], [ "prework", prework_v2.id ], [ "prework-followup", prework_v2.id ] ],
      upgraded.dig("defaults", "cohort_email", "sequence").map { |row| row.values_at("key", "template_version_id") }

    # Existing tenant and school-library boundaries still block foreign-school and cohort-only versions even on matching keys.
    foreign = CohortEmailTemplateVersion.create!(school: @other, template_key: "foreign-pin", version: 1,
      name: "Foreign pin", subject: "Hi", body: "Hello")
    probe = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Boundary probe",
      start_date: Date.new(2027, 3, 1), status: :active)
    cohort_copy = CohortEmailTemplateVersion.create!(school: @school, cohort: probe, template_key: "cohort-pin", version: 1,
      name: "Cohort pin", subject: "Hi", body: "Hello")
    {
      "foreign school version on matching key" => entry("foreign", foreign),
      "cohort-only version on matching key" => entry("cohort-only", cohort_copy)
    }.each do |label, row|
      previous_payload = { "sequence" => [ row.deep_stringify_keys ], "phase_bindings" => {}, "roles" => {} }
      assert_raises(ClassTemplateDefaults::Invalid, label) do
        ClassTemplateEmailDefaults.new(
          { "sequence" => [ row.deep_stringify_keys ], "phase_bindings" => {}, "roles" => {} },
          school_id: @school.id,
          module_ids: [ @prework_module.id, @live_module.id ],
          previous: previous_payload
        ).call
      end
    end
  end

  private

  def base_defaults
    {
      course_delivery: "program", require_end_date: false, end: nil, date_inputs: [],
      modules: [ @prework_module, @live_module ].map do |mod|
        { module_id: mod.id, name: mod.name, assigned: true, release_pattern: mod.schedule_days, start: nil, day_offset: mod.day_offset }
      end,
      phases: [ { key: "live", label: "Live", start: { anchor: "module:#{@live_module.id}:start", offset_days: 0 }, end: nil, module_ids: [ @live_module.id ] } ],
      roles: [ { key: "teacher", label: "Lead instructor", required: false } ],
      chat: [], sessions: [], meetings: nil, attendance: {}, reminders: {}
    }
  end

  def live_defaults(sequence: [ entry("kickoff", @kickoff), entry("prework", @prework) ], roles: @roles)
    base_defaults.merge(cohort_email: { sequence: sequence, phase_bindings: @live_bindings, roles: roles })
  end

  def entry(key, version, variants = {})
    { key: key, template_key: version.template_key, template_version_id: version.id, variant_overrides: variants }
  end

  def version(key, number: 1, phase: nil, offset: 0, trigger: nil, signer: "school", variants: [])
    trigger ||= { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => phase, "offset_days" => offset }
    CohortEmailTemplateVersion.create!(school: @school, template_key: key, version: number, name: key.humanize,
      subject: "About #{key}", body: "Hello {first_name}", rules: { "trigger" => trigger, "signer_role_key" => signer, "variants" => variants })
  end

  def person(key, role, first_name:)
    user = User.create!(clerk_id: "#{key}-clerk", email: "#{key}@example.test", role: :admin, first_name: first_name, last_name: "Example")
    @school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def create_template(defaults)
    post "/api/v1/class_templates", params: { name: "Bootcamp template", curriculum_id: @curriculum.id, defaults: defaults },
      headers: auth, as: :json
    assert_response :created, response.body
    response.parsed_body.fetch("template")
  end

  def create_cohort(template, name:, request_id: "#{name.parameterize}-request")
    post "/api/v1/class_templates/#{template.fetch('id')}/cohorts", params: {
      name: name, client_request_id: request_id, start_date: (LearningCalendar.today(school_id: @school.id) + 30).iso8601,
      staff: { teacher: @instructor.id }.slice(*template.dig("defaults", "roles").pluck("key").map(&:to_sym)), staff_confirmed: true
    }, headers: auth, as: :json
    assert_response :created, response.body
    Cohort.find(response.parsed_body.dig("clone", "id"))
  end

  def show_draft(cohort)
    get "/api/v1/cohorts/#{cohort.id}/email_configuration", headers: auth
  end

  def update_draft(cohort, **params)
    patch "/api/v1/cohorts/#{cohort.id}/email_configuration", params: { cohort_email_configuration: params }, headers: auth, as: :json
  end

  def read_signers(cohort)
    get "/api/v1/cohorts/#{cohort.id}/email_role_assignments", headers: auth
    assert_response :ok
    response.parsed_body
  end

  def map_signer(cohort, role_key, user)
    revision = read_signers(cohort).fetch("revision")
    patch "/api/v1/cohorts/#{cohort.id}/email_role_assignments", params: { revision: revision,
      assignments: { role_key => { staff_user_id: user.id } } }, headers: auth, as: :json
    assert_response :ok, response.body
  end

  def read_timeline(cohort)
    get "/api/v1/cohorts/#{cohort.id}/email_timeline", headers: auth
    assert_response :ok, response.body
    response.parsed_body
  end

  def approve(cohort, review)
    post "/api/v1/cohorts/#{cohort.id}/email_schedule/approve", headers: auth,
      params: review.slice("activation_version", "draft_fingerprint"), as: :json
  end

  def assert_no_email_writes(&block)
    queries = capture_queries(&block)
    writes = queries.select { |sql| sql.match?(EMAIL_TABLES) && sql.match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) }
    assert_empty writes, writes.join("\n")
  end

  def assert_no_email_rows(cohort)
    [ CohortEmailConfiguration, CohortEmailScheduleRevision, CohortEmailOccurrence, CohortEmailRoleAssignment, CohortEmailAttentionItem ].each do |model|
      assert_equal 0, model.where(cohort_id: cohort.id).count, model.name
    end
  end

  def auth(user: @admin)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => @school.slug }
  end
end
