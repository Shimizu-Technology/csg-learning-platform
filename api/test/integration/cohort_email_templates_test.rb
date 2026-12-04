require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"

class CohortEmailTemplatesTest < ActionDispatch::IntegrationTest
  include QueryCounter

  PATH = "/api/v1/cohort_email_templates".freeze
  SETTINGS = "/api/v1/cohort_email_settings".freeze
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID RESEND_FROM_EMAIL EMAIL_SENDER_NAME].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run
    @school = create_school("North School", enabled: true)
    @other = create_school("West School", enabled: true)
    @disabled = create_school("South School", enabled: false)
    @admin = create_user("admin", @school => :admin, @other => :student, @disabled => :admin)
    @other_admin = create_user("other-admin", @other => :admin)
    @owner = create_user("owner", @school => :instructor)
    @instructor = create_user("instructor", @school => :instructor)
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school, @other, @disabled ].map(&:slug).join(",")
    @observer = create_user("observer", @school => :observer)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV.delete("EMAIL_SENDER_NAME")
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "draft feedback clears in a new version while the prior version and timing remain intact" do
    text = "Hello {first_name}. [TODO] Check {missing_field}."
    assert_no_difference [ "CohortEmailTemplateVersion.count", "SchoolMailDelivery.count" ] do
      save_template(body: text, validate_only: true)
      assert_response :ok
      assert_equal %w[draft_placeholder unknown_field], issues
    end

    save_template(body: text, rules: { trigger: { kind: "first_enrollment" } })
    assert_response :created
    first = response.parsed_body
    assert_equal 1, first["version"]
    assert first.dig("rules", "recipient_local_send_window")
    audit = SchoolAuditEvent.find_by!(action: "cohort_email.template_saved", subject_id: first.fetch("id"))
    assert_equal [ @admin.id, { "version" => 1 }, {} ], audit.values_at(:actor_id, :details, :changeset)
    assert_equal "[FILTERED]", request.filtered_parameters.fetch("cohort_email_template")
    assert_equal %w[draft_placeholder unknown_field], issues

    save_template(template_key: first["template_key"], base_version: first["version"], body: "Hello {first_name}. Open {live_class_link}.",
      rules: { recipient_local_send_window: false, trigger: { kind: "first_enrollment" } })
    assert_response :created
    second = response.parsed_body
    assert_equal [ first["template_key"], 2, [] ], second.values_at("template_key", "version", "validation_errors")
    refute second.dig("rules", "recipient_local_send_window")
    assert_equal text, CohortEmailTemplateVersion.find(first["id"]).body
    assert CohortEmailTemplateVersion.find(first["id"]).rules.fetch("recipient_local_send_window")

    list_templates
    assert_equal [ second["id"] ], template_ids
    assert_includes response.parsed_body.fetch("merge_field_catalog").pluck("key"), "completed_lessons_count"
    assert_includes response.parsed_body.fetch("merge_field_catalog").pluck("key"), "released_lessons_count"
    list_templates(query: { history: true })
    assert_equal [ second["id"], first["id"] ], template_ids
  end

  test "a second editor cannot save from an older version or omit the base version" do
    save_template(template_key: "welcome")
    assert_response :created
    list_templates
    first_editor_version = response.parsed_body.dig("templates", 0, "version")
    list_templates(user: @owner)
    second_editor_version = response.parsed_body.dig("templates", 0, "version")
    assert_equal [ 1, 1 ], [ first_editor_version, second_editor_version ]

    save_template(template_key: "welcome", base_version: first_editor_version, body: "Updated welcome")
    assert_response :created
    assert_equal 2, response.parsed_body.fetch("version")

    assert_no_difference [ "CohortEmailTemplateVersion.count", "SchoolAuditEvent.count" ] do
      save_template(user: @owner, template_key: "welcome", base_version: second_editor_version, body: "Older welcome")
      assert_response :conflict
      assert_equal "stale_resource", response.parsed_body["code"]
      assert_includes response.parsed_body["error"], "Refresh the latest version before saving."
      save_template(template_key: "welcome")
      assert_response :conflict
    end

    list_templates
    assert_equal [ 2, "Updated welcome" ], response.parsed_body.fetch("templates").first.values_at("version", "body")
  end

  test "live validation reports both incomplete phase settings and copy issues" do
    rules = {
      trigger: { kind: "phase_weekday", phase_key: "", week: 1, weekday: "monday" },
      progress_scope: { kind: "phase", phase_key: "" },
      validity: { kind: "phase_week_end", phase_key: "", week: 1 }
    }
    assert_no_difference "CohortEmailTemplateVersion.count" do
      save_template(validate_only: true, rules: rules, body: "Hello {missing_field}. [TODO]")
      assert_response :ok
      assert_includes issues, "unknown_field"
      assert_includes issues, "draft_placeholder"
      assert_includes issues, "invalid_structure"
      assert_equal 3, issues.count("invalid_structure")

      save_template(validate_only: true, rules: rules)
      assert_response :ok
      assert_equal [ "invalid_structure" ] * 3, issues

      save_template(validate_only: true, rules: { trigger: [], audience: [], fields: [], variants: [ false ] }, body: "{missing_field}")
      assert_response :ok
      assert_includes issues, "unknown_field"
      assert_equal 4, issues.count("invalid_structure")

      save_template(rules: rules)
      assert_response :unprocessable_entity
    end
  end

  test "only non-manual triggers require an explicit cutoff for catch-up" do
    save_template(validate_only: true, rules: { trigger: { kind: "first_enrollment" }, late_joiner_policy: "catch_up" })
    assert_response :ok
    assert_equal [ "late_joiner_cutoff_required" ], issues

    save_template(rules: { trigger: { kind: "manual" }, late_joiner_policy: "catch_up" })
    assert_response :created
    assert_empty issues
  end

  test "first-open access check-ins warn when the audience or an enabled variant targets learners who have not started" do
    trigger = { kind: "personal_start", event: "first_course_open", offset_days: 3 }
    audience = { students: true, staff: false, include_pending_students: false, progress_filter: "not_started" }
    save_template(validate_only: true, rules: { trigger: trigger, audience: audience })
    assert_response :ok
    assert_empty issues
    warning = response.parsed_body.fetch("warnings").sole
    assert_equal "first_open_access_help", warning.fetch("code")
    assert_includes warning.fetch("message"), "Learners who never open the course"

    variant = { key: "access", progress_filter: "not_started", enabled: true, category: "required_logistics",
      subject: "Need a hand?", body: "Open {sign_in_link}." }
    save_template(rules: { trigger: trigger, variants: [ variant ] })
    assert_response :created
    assert_empty issues
    assert_equal [ warning ], response.parsed_body.fetch("warnings")

    save_template(validate_only: true, rules: { trigger: trigger, variants: [ variant.merge(enabled: false) ] })
    assert_response :ok
    assert_empty response.parsed_body.fetch("warnings")
    save_template(validate_only: true, rules: { trigger: trigger.merge(event: "purchase_fulfillment"), audience: audience })
    assert_response :ok
    assert_empty response.parsed_body.fetch("warnings")
  end

  test "unclosed and multiline merge fields are reported without hiding other copy issues" do
    save_template(validate_only: true, subject: "Hello {first_name", body: "Hello {school_\nname}. {missing_field}")
    assert_response :ok
    errors = response.parsed_body.fetch("validation_errors").map { |issue| issue.values_at("path", "code") }
    assert_includes errors, [ "subject", "malformed_merge_field" ]
    assert_includes errors, [ "body", "malformed_merge_field" ]
    assert_includes errors, [ "body", "unknown_field" ]
  end

  test "role labels and aliases are school defaults while template references remain stable" do
    set_defaults(roles: { mentor: { label: "Mentor", title: "Course Mentor" } },
      field_alias_bindings: { instructor_name: "mentor", live_class_link: "live_phase" })
    assert_response :ok
    assert_equal "Mentor", response.parsed_body.dig("defaults", "roles", "mentor", "label")

    save_template(body: "{role.mentor.name} will meet you on {phase.live_phase.start_date}.",
      rules: { signer_role_key: "mentor" })
    assert_response :created
    id = response.parsed_body.fetch("id")
    assert_empty issues

    set_defaults(roles: { mentor: { label: "Learning coach" } })
    assert_response :ok
    list_templates
    assert_equal [ id ], template_ids
    assert_equal "mentor", response.parsed_body.dig("templates", 0, "rules", "signer_role_key")
    assert_equal "Learning coach", response.parsed_body.dig("school_defaults", "roles", "mentor", "label")
    assert_equal "mentor", response.parsed_body.dig("school_defaults", "field_alias_bindings", "instructor_name")
    assert_includes response.parsed_body.fetch("merge_field_catalog").pluck("label"), "Learning coach — name"

    set_defaults(field_alias_bindings: { instructor_name: nil })
    assert_response :ok
    assert_equal "lead_instructor", response.parsed_body.dig("defaults", "field_alias_bindings", "instructor_name")
    set_defaults(field_alias_bindings: { instructor_name: "foreign_role" })
    assert_response :unprocessable_entity

    list_templates(user: @other_admin, school: @other)
    assert_empty template_ids
    refute response.parsed_body.dig("school_defaults", "roles").key?("mentor")
  end

  test "library authorization and foreign lookups use the selected school" do
    save_template(user: @owner, template_key: "welcome")
    assert_response :created
    first_id = response.parsed_body.fetch("id")
    list_templates(user: @admin, school: @other)
    assert_response :forbidden
    list_templates(user: @instructor)
    assert_response :forbidden
    list_templates(user: @observer)
    assert_response :forbidden
    list_templates(school: @disabled)
    assert_response :forbidden
    assert_equal "cohort_email_unavailable", response.parsed_body["code"]
    set_defaults(school: @disabled, roles: { mentor: { label: "Mentor" } })
    assert_response :forbidden
    list_templates(user: @other_admin, school: @other)
    assert_response :ok
    assert_empty template_ids

    archive(first_id, user: @other_admin, school: @other)
    assert_response :not_found
    assert_nil CohortEmailTemplateVersion.find(first_id).archived_at

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    list_templates
    assert_response :forbidden
  end

  test "cohort versions use separate sequences and assigned instructor scope" do
    cohort = create_cohort(@school)
    other_cohort = create_cohort(@other)
    cohort.cohort_instructor_assignments.create!(user: @instructor)
    save_template(template_key: "welcome")
    assert_response :created
    save_template(template_key: "welcome", cohort_id: cohort.id)
    assert_response :created
    cohort_version = response.parsed_body
    assert_equal [ cohort.id, 1 ], cohort_version.values_at("cohort_id", "version")
    save_template(template_key: "welcome", base_version: 1)
    assert_response :created
    latest_school_version = response.parsed_body.fetch("id")
    save_template(user: @other_admin, school: @other, template_key: "welcome")
    assert_response :created
    other_school_version = response.parsed_body.fetch("id")

    assert_equal [ latest_school_version, cohort_version["id"], other_school_version ].sort,
      CohortEmailTemplateVersion.latest_active.where(template_key: "welcome").pluck(:id).sort

    list_templates(user: @instructor, query: { cohort_id: cohort.id })
    assert_response :ok
    assert_equal [ cohort_version["id"] ], template_ids
    list_templates(user: @instructor, query: { cohort_id: create_cohort(@school, "Unassigned").id })
    assert_response :not_found
    list_templates(query: { cohort_id: other_cohort.id })
    assert_response :not_found
    save_template(cohort_id: other_cohort.id)
    assert_response :not_found
    assert_equal 3, CohortEmailTemplateVersion.where(school: @school).count
  end

  test "archive hides a current item without resurfacing previous versions or deleting content" do
    save_template(template_key: "welcome")
    save_template(template_key: "welcome", base_version: 1)
    id = response.parsed_body.fetch("id")
    archive(id)
    assert_response :ok
    archived_at = response.parsed_body.fetch("archived_at")
    assert archived_at
    assert_no_difference "SchoolAuditEvent.where(action: 'cohort_email.template_archived').count" do
      archive(id)
      assert_response :ok
      assert_equal archived_at, response.parsed_body.fetch("archived_at")
    end
    list_templates
    assert_empty template_ids
    list_templates(query: { history: true })
    assert_equal 2, template_ids.size
    save_template(template_key: "welcome", base_version: 2)
    assert_equal 3, response.parsed_body.fetch("version")
  end

  test "archive rejects superseded versions and compares the newest version within its scope" do
    cohort = create_cohort(@school)
    save_template(template_key: "welcome", cohort_id: cohort.id)
    assert_response :created
    cohort_version = response.parsed_body.fetch("id")
    save_template(template_key: "welcome")
    assert_response :created
    first = response.parsed_body.fetch("id")
    save_template(template_key: "welcome", base_version: 1)
    assert_response :created
    latest = response.parsed_body.fetch("id")

    assert_no_difference "SchoolAuditEvent.where(action: 'cohort_email.template_archived').count" do
      archive(first)
      assert_response :conflict
      assert_equal "stale_resource", response.parsed_body.fetch("code")
      assert_includes response.parsed_body.fetch("error"), "Refresh the latest version before archiving."
      assert_nil CohortEmailTemplateVersion.find(first).archived_at
    end
    list_templates
    assert_equal [ latest ], template_ids

    archive(cohort_version)
    assert_response :ok
    archive(latest)
    assert_response :ok
    save_template(template_key: "welcome", base_version: 2)
    assert_response :created
    archive(latest)
    assert_response :conflict
  end

  test "disabled variants can save blank copy and enabled variants still require it" do
    variant = { key: "started", progress_filter: "started", category: "optional", enabled: false, subject: "", body: "" }
    save_template(rules: { variants: [ variant ] })
    assert_response :created
    assert_empty issues
    assert_equal [ false, "", "" ], response.parsed_body.dig("rules", "variants", 0).values_at("enabled", "subject", "body")

    save_template(rules: { variants: [ variant.merge(enabled: true) ] }, validate_only: true)
    assert_response :ok
    assert_equal [ "invalid_structure" ], issues
    save_template(rules: { variants: [ variant.merge(enabled: true) ] })
    assert_response :unprocessable_entity
  end

  test "blank copy and missing offsets produce live structural errors and cannot be saved" do
    blank_copy = { name: " ", subject: " ", body: " " }
    timing = { trigger: { kind: "personal_start", event: "purchase_fulfillment" } }
    save_template(**blank_copy, rules: timing, validate_only: true)
    assert_response :ok
    assert_equal %w[body name rules subject], response.parsed_body.fetch("validation_errors").pluck("path").sort
    save_template(**blank_copy)
    assert_response :unprocessable_entity
    save_template(rules: timing)
    assert_response :unprocessable_entity
    save_template(rules: { trigger: timing[:trigger].merge(offset_days: 0) })
    assert_response :created
    assert_equal 0, response.parsed_body.dig("rules", "trigger", "offset_days")
  end

  test "invalid structures and controls are refused and unsafe authored values remain review blockers" do
    assert_no_difference "CohortEmailTemplateVersion.count" do
      save_template(subject: "Header\r\nBcc: person@example.test")
      assert_response :unprocessable_entity
      save_template(rules: { recipient_local_send_window: "false" })
      assert_response :unprocessable_entity
      save_template(rules: { audience: [ "students" ] })
      assert_response :unprocessable_entity
    end

    save_template(body: "Review {completed_lessons_count}, then join https://meet.google.com/fixture.",
      rules: { audience: { students: true, staff: false, include_pending_students: true },
        signer_role_key: "unassigned_role",
        fields: { "first_name" => "See https://example.test/resource" },
        variants: [ { key: "started", progress_filter: "started", enabled: true, category: "optional",
          subject: "Hello {{ name }}", body: "Hello {another_missing_field}" } ] })
    assert_response :created
    assert_equal %w[raw_meeting_link draft_placeholder unknown_field unapproved_link unknown_sender_role pending_student_audience], issues
  end

  test "listing latest templates uses flat queries from one to ten items and versions" do
    save_template(template_key: "welcome")
    assert_response :created
    few = count_queries { list_templates }
    9.times do |n|
      2.times do |i|
        CohortEmailTemplateVersion.create!(school: @school, created_by: @admin, template_key: "test-#{n}",
          version: i + 1, name: "Example", subject: "Welcome", body: "Welcome")
      end
    end

    assert_equal few, count_queries { list_templates }
    assert_equal 10, template_ids.size
  end

  private

  def create_school(name, enabled:)
    school = School.create!(name: name, slug: name.parameterize, time_zone: "UTC")
    SchoolCommunityPolicy.create!(school: school, version: "2026-12-04",
      privacy_url: "https://example.test/privacy", terms_url: "https://example.test/terms", deletion_url: "https://example.test/delete")
    SchoolSetting.create!(school_id: school.id, cohort_email_reply_to: "support@example.test", features: { "cohort_emails" => enabled })
    school
  end

  def create_user(name, memberships)
    user = User.create!(clerk_id: "cohort_email_templates_#{name}", email: "#{name}@example.test", role: :admin)
    memberships.each { |school, role| school.school_memberships.create!(user: user, role: role, state: :active) }
    user
  end

  def create_cohort(school, name = "Sample cohort")
    curriculum = Curriculum.create!(school_id: school.id, name: "#{name} curriculum")
    Cohort.create!(school_id: school.id, curriculum: curriculum, name: name, start_date: Date.new(2026, 12, 4), status: :active)
  end

  def request_as(user, school)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      yield({ "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug })
    end
  end

  def list_templates(user: @admin, school: @school, query: {})
    request_as(user, school) { |headers| get PATH, params: query, headers: headers }
  end

  def save_template(user: @admin, school: @school, **attributes)
    params = { name: "Welcome", subject: "Welcome {first_name}", body: "Welcome to {school_name}." }.merge(attributes)
    request_as(user, school) { |headers| post PATH, params: { cohort_email_template: params }, headers: headers, as: :json }
  end

  def set_defaults(school: @school, **defaults)
    request_as(@admin, school) { |headers| patch SETTINGS, params: { defaults: defaults }, headers: headers, as: :json }
  end

  def archive(id, user: @admin, school: @school)
    request_as(user, school) { |headers| post "#{PATH}/#{id}/archive", headers: headers }
  end

  def issues = response.parsed_body.fetch("validation_errors").pluck("code")
  def template_ids = response.parsed_body.fetch("templates").pluck("id")
end
