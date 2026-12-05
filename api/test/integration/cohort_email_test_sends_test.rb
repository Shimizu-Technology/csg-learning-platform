require "test_helper"
require "minitest/mock"
require "mail"

class CohortEmailTestSendsTest < ActionDispatch::IntegrationTest
  ISSUER = "https://test.clerk.invalid".freeze
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PUBLIC_FRONTEND_URL RESEND_FROM_EMAIL EMAIL_SENDER_NAME PLATFORM_OWNER_USER_ID SCHOOL_SEND_BUDGETS RESEND_API_KEY].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run
    @school = create_school("north-test")
    @other_school = create_school("west-test")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @other_school.slug ].join(",")
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV.delete("EMAIL_SENDER_NAME")
    ENV.delete("SCHOOL_SEND_BUDGETS")
    @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true },
      cohort_email_reply_to: "school-replies@example.test")
    @cohort = create_cohort(@school)
    @admin = person("test-admin")
    @template = CohortEmailTemplateVersion.create!(school: @school, template_key: "welcome", name: "Welcome", version: 1,
      subject: "Welcome {first_name} & class", body: "Hello {first_name}\n{completed_lessons_count} of {released_lessons_count}")
    Mail::TestMailer.deliveries.clear
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
    Mail::TestMailer.deliveries.clear
  end

  test "only the verified admin gets the labeled pinned test even when the cohort is inactive and paused" do
    @cohort.update!(status: :archived)
    CohortEmailDispatchControl.create!(school: @school, cohort: @cohort, paused_at: Time.current, paused_by: @admin)
    CohortEmailConfiguration.create!(school: @school, cohort: @cohort, sequence_overrides: {
      "mode" => "custom", "entries" => [ { "key" => "first", "template_key" => "welcome", "template_version_id" => @template.id, "variant_overrides" => {} } ], "omitted_keys" => []
    })
    check_status
    assert_response :ok
    assert_equal({ "recipient_email" => @admin.email, "admin_remaining" => 3, "school_remaining" => 20, "retry_after" => 0 }, payload)
    assert_equal "private, no-store", response.headers["Cache-Control"]

    assert_no_difference [ "SchoolAuditEvent.count", "SchoolDeliveryAlert.count", "SchoolMailDelivery.count", "Notification.count", "CohortEmailConfiguration.count" ] do
      attempt_send(params: { entry_key: "first" })
      assert_response :ok
      OpenapiContract.validate_request!(request)
    end
    email = Mail::TestMailer.deliveries.sole
    assert_equal [ @admin.email ], email.to
    assert_nil email.cc
    assert_nil email.bcc
    assert_equal [ SchoolBranding::SCHOOL_FROM_MAILBOX ], email.from
    assert_equal SchoolBranding.for_school(@school).sender_display_name, email[:from].display_names.sole
    assert_equal [ "school-replies@example.test" ], email.reply_to
    assert_equal "[Test] Welcome Sample Learner & class", email.subject
    assert_includes email.body.decoded, "Test email</strong> — sample learner data"
    assert_includes email.body.decoded, "Hello Sample Learner<br>"
    assert_includes email.body.decoded, "2 of 5"
    assert_equal 2, payload.fetch("admin_remaining")
    assert_equal 19, payload.fetch("school_remaining")
    assert_equal 1, SendBudget.usage(@school.id).fetch("email")
  end

  {
    "trailing-both" => [ "{sender_name}\n{sender_title}", "%{name}<br>\nDirector", false ],
    "trailing-name" => [ "{sender_name}", "%{name}", false ],
    "trailing-title" => [ "{sender_title}", "Director", false ],
    "mid-body-name" => [ "{sender_name}\nSee you soon.", "%{name}<br>\nSee you soon.", true ],
    "mid-body-both" => [ "{sender_name}\n{sender_title}\n\nSee you soon.", "%{name}<br>\nDirector<br>\n<br>\nSee you soon.", true ],
    "automatic" => [ "See you soon.", "See you soon.", true ]
  }.each do |key, (copy, rendered_copy, automatic_signature)|
    test "test mail renders the #{key} sender signature" do
      @setting.update!(cohort_email_defaults: { "roles" => { "program_lead" => { "label" => "Program lead", "title" => "Director" } } })
      CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, staff_user: @admin, role_key: "program_lead")
      CohortEmailTemplateVersion.create!(school: @school, template_key: "signoff", name: "Sign-off", version: 1,
        subject: "Welcome", body: "Hello {first_name}\n\n#{copy}", rules: { "signer_role_key" => "program_lead" })
      attempt_send(params: { template_key: "signoff" })
      assert_response :ok

      html = Mail::TestMailer.deliveries.sole.body.decoded
      expected = "<div>Hello Sample Learner<br>\n<br>\n#{rendered_copy % { name: @admin.full_name }}</div>"
      expected += "<p>#{@admin.full_name}<br>Director</p>" if automatic_signature
      expected += "<p>This is essential class information. You receive it even if optional email is off.</p>"
      assert_equal expected, html.delete_prefix("<p><strong>Test email</strong> — sample learner data</p>")
    end
  end

  test "recipient overrides are ignored and the fourth attempt is refused across a ten minute boundary" do
    travel_to Time.utc(2026, 12, 8, 12, 9, 59) do
      3.times do
        attempt_send(params: { template_key: "welcome", recipient_user_id: 0, to: "ignored@example.test" })
        assert_response :ok
      end
    end
    travel_to Time.utc(2026, 12, 8, 12, 10) do
      # No in-process cache, controller instance, or web session owns the quota.
      ApiRateLimits::STORE.clear
      reset!
      attempt_send
      assert_response :too_many_requests
      assert_equal "test_quota_exhausted", payload.fetch("code")
      assert_equal "600", response.headers["Retry-After"]
      assert_equal [ @admin.email ], Mail::TestMailer.deliveries.flat_map(&:to).uniq
      assert_equal 3, SendBudget.usage(@school.id).fetch("email")
    end
    travel_to Time.utc(2026, 12, 8, 12, 20) do
      attempt_send
      assert_response :ok
    end
  end

  test "school quota is shared across admins and resets at the next UTC day" do
    travel_to Time.utc(2026, 12, 8, 23, 59) do
      20.times do |index|
        attempt_send(user: person("daily-admin-#{index}"))
        assert_response :ok
      end
      check_status
      assert_response :ok
      assert_equal 0, payload.fetch("school_remaining")
      assert_equal 3, payload.fetch("admin_remaining")
      attempt_send
      assert_response :too_many_requests
      assert_equal "60", response.headers["Retry-After"]
      assert_equal 20, Mail::TestMailer.deliveries.size
      assert_equal 20, SendBudget.usage(@school.id).fetch("email")
    end
    travel_to Time.utc(2026, 12, 9) do
      attempt_send
      assert_response :ok
    end
  end

  test "reserves the last email budget slot and refuses overshoot without creating a hold or alert" do
    ENV["SCHOOL_SEND_BUDGETS"] = { @school.slug => { email: 1 } }.to_json
    assert_no_difference [ "SchoolSendHold.count", "SchoolDeliveryAlert.count" ] do
      attempt_send
      assert_response :ok
      attempt_send
      assert_response :unprocessable_entity
      assert_equal "school_email_budget_exhausted", payload.fetch("code")
    end
    assert_equal 1, SendBudget.usage(@school.id).fetch("email")
    assert_equal 1, Mail::TestMailer.deliveries.size
  end

  test "respects an existing hold without raising an alert or charging the email budget" do
    SchoolSendHold.create!(school: @school, reason: "push_budget")
    assert_no_difference [ "SchoolSendHold.count", "SchoolDeliveryAlert.count" ] do
      attempt_send
      assert_response :unprocessable_entity
      assert_equal "school_send_held", payload.fetch("code")
    end
    assert_equal 0, SendBudget.usage(@school.id).fetch("email")
    assert_empty Mail::TestMailer.deliveries
  end

  test "respects existing school suppression without spending quota or budget" do
    SchoolMailDelivery.record_acceptance(@school.id, @admin.email, "test-original-send")
    ResendMailEvent.create!(webhook_id: "test-complaint", provider_id: "test-original-send", kind: "email.complained",
      recipient_digest: SchoolMailDelivery.recipient_digest(@admin.email), suppress: true)
    assert_no_difference [ "DeliveryCounter.count", "SchoolMailDelivery.count", "SchoolDeliveryAlert.count" ] do
      attempt_send
      assert_response :unprocessable_entity
      assert_equal "test_email_suppressed", payload.fetch("code")
    end
    assert_equal 0, SendBudget.usage(@school.id).fetch("email")
    assert_empty Mail::TestMailer.deliveries
  end

  %i[pending processing completed].each do |status|
    test "deletion status #{status} gives a private refusal and spends no quota or budget" do
      @other_school.school_memberships.create!(user: @admin, role: :student, state: :active)
      DataDeletionRequest.create!(user: @admin, status: status, retention_note: "Test fixture")
      assert_no_difference [ "DeliveryCounter.count", "SchoolAuditEvent.count", "SchoolAccessAudit.count",
        "SchoolDeliveryAlert.count", "SchoolMailDelivery.count", "Notification.count" ] do
        [ :get, :post ].each do |method|
          make_request(method)
          assert_response :unprocessable_entity
          assert_equal({ "error" => "Not eligible for email", "code" => "not_eligible_for_email" }, payload)
          assert_equal "private, no-store", response.headers["Cache-Control"]
        end
      end
      assert_equal 2, ApiRateLimits::STORE.read("rate-limit:authenticated-api:all:#{@admin.id}")
      assert_empty Mail::TestMailer.deliveries
    end
  end

  test "unverified and mismatched primary addresses are refused" do
    [ { email: @admin.email, email_verified: false }, { email: "other@example.test", email_verified: true } ].each do |profile|
      assert_no_difference "DeliveryCounter.count" do
        attempt_send(profile: profile)
        assert_response :unprocessable_entity
        assert_equal "test_email_unverified", payload.fetch("code")
      end
    end
    assert_empty Mail::TestMailer.deliveries
  end

  test "applies the general rate limit between authentication and eligibility checks" do
    DataDeletionRequest.create!(user: @admin, status: :pending, retention_note: "Test fixture")
    key = "rate-limit:authenticated-api:all:#{@admin.id}"
    ApiRateLimits::STORE.write(key, ApiRateLimits::AUTHENTICATED.fetch(:all).fetch(:to))
    [ :get, :post ].each do |method|
      public_send(method, path(@cohort))
      assert_response :unauthorized
      make_request(method)
      assert_response :too_many_requests
      assert_equal "Too many requests", payload.fetch("error")
    end
    assert_empty Mail::TestMailer.deliveries
  end

  test "instructor observer and foreign school users cannot send or read a test" do
    instructor = person("instructor", role: :instructor)
    CohortInstructorAssignment.create!(cohort: @cohort, user: instructor)
    observer = person("observer", role: :observer)
    ObserverAcknowledgement.create!(user: observer, school: @school, version: ObserverAcknowledgement::VERSION,
      accepted_at: Time.current)
    outsider = person("foreign-admin", school: @other_school)
    [ :get, :post ].each do |method|
      [ instructor, observer, outsider ].each do |user|
        make_request(method, user: user)
        assert_response :forbidden
      end
      make_request(method, cohort: create_cohort(@other_school))
      assert_response :not_found
    end
    assert_empty Mail::TestMailer.deliveries
  end

  test "platform owner still needs the school gate and legacy unscoped requests are refused" do
    ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
    @setting.update!(features: { "cohort_emails" => false })
    [ :get, :post ].each do |method|
      make_request(method)
      assert_response :forbidden
      assert_equal "cohort_email_unavailable", payload.fetch("code")
    end
    @setting.update!(features: { "cohort_emails" => true })
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    attempt_send(school: nil)
    assert_response :forbidden
    assert_empty Mail::TestMailer.deliveries
  end

  test "missing or unrenderable templates spend no quota or budget" do
    CohortEmailTemplateVersion.create!(school: @school, template_key: "broken", name: "Broken", version: 1,
      subject: "Welcome", body: "Hello {not_a_supported_field}")
    assert_no_difference "DeliveryCounter.count" do
      attempt_send(params: { template_key: "missing" })
      assert_response :unprocessable_entity
      assert_equal "invalid_preview_template", payload.fetch("code")

      attempt_send(params: { template_key: "broken" })
      assert_response :unprocessable_entity
      assert_equal "unresolved_preview_field", payload.fetch("code")
    end
    assert_equal 0, SendBudget.usage(@school.id).fetch("email")
    assert_empty Mail::TestMailer.deliveries
  end

  test "staff templates allow staff resources and reject student-only resources" do
    url = "https://docs.example.test/guide"
    link = { "key" => "guide", "label" => "Guide", "url" => url, "allowed_audiences" => %w[staff] }
    configuration = CohortEmailConfiguration.create!(school: @school, cohort: @cohort, approved_resource_links: [ link ])
    CohortEmailTemplateVersion.create!(school: @school, template_key: "staff-guide", name: "Staff guide", version: 1,
      subject: "Guide", body: "{resource.guide.link}",
      rules: { "audience" => { "staff" => true, "students" => false, "include_pending_students" => false } })

    attempt_send(params: { template_key: "staff-guide" })
    assert_response :ok
    assert_includes Mail::TestMailer.deliveries.sole.body.decoded, %(href="#{url}")

    configuration.update!(approved_resource_links: [ link.merge("allowed_audiences" => %w[students]) ])
    assert_no_difference "DeliveryCounter.sum(:count)" do
      attempt_send(params: { template_key: "staff-guide" })
      assert_response :unprocessable_entity
      assert_equal "unresolved_preview_field", payload.fetch("code")
      assert_equal "resource.guide.link", payload.fetch("field")
    end
    assert_equal 1, Mail::TestMailer.deliveries.size
  end

  test "mixed audience templates require resource approval for every selected audience" do
    link = { "key" => "guide", "label" => "Guide", "url" => "https://docs.example.test/guide",
      "allowed_audiences" => %w[students staff] }
    configuration = CohortEmailConfiguration.create!(school: @school, cohort: @cohort, approved_resource_links: [ link ])
    CohortEmailTemplateVersion.create!(school: @school, template_key: "shared-guide", name: "Shared guide", version: 1,
      subject: "Guide", body: "{resource.guide.link}",
      rules: { "audience" => { "staff" => true, "students" => true, "include_pending_students" => true } })

    assert_no_difference "DeliveryCounter.count" do
      attempt_send(params: { template_key: "shared-guide" })
      assert_response :unprocessable_entity
      assert_equal "resource.guide.link", payload.fetch("field")
    end

    configuration.update!(approved_resource_links: [ link.merge("allowed_audiences" => %w[students staff pending_students]) ])
    attempt_send(params: { template_key: "shared-guide" })
    assert_response :ok
    assert_equal 1, Mail::TestMailer.deliveries.size
  end

  test "a missing provider key outside local environments spends no quota or budget" do
    ENV.delete("RESEND_API_KEY")
    Rails.env.stub(:local?, false) do
      assert_no_difference "DeliveryCounter.count" do
        attempt_send
        assert_response :service_unavailable
        assert_equal "test_delivery_unavailable", payload.fetch("code")
      end
    end
    assert_equal 0, SendBudget.usage(@school.id).fetch("email")
    assert_empty Mail::TestMailer.deliveries
  end

  test "reports missing storage or an ambiguous transport failure" do
    CohortEmailTemplateVersion.stub(:table_exists?, false) do
      [ :get, :post ].each do |method|
        make_request(method)
        assert_response :service_unavailable
        assert_equal "school_settings_unavailable", payload.fetch("code")
      end
    end
    CohortEmails::TestDelivery.stub(:call, ->(**) { raise CohortEmails::TestDelivery::Failed }) do
      assert_no_difference [ "SchoolMailDelivery.count", "SchoolDeliveryAlert.count" ] do
        attempt_send
        assert_response :service_unavailable
        assert_equal "test_delivery_failed", payload.fetch("code")
      end
    end
    assert_equal 1, SendBudget.usage(@school.id).fetch("email")
  end

  private

  def create_school(slug)
    School.create!(name: slug.humanize, slug: slug, time_zone: "America/Chicago").tap do |school|
      SchoolCommunityPolicy.create!(school: school, version: "2026-12-04", privacy_url: "https://example.test/privacy",
        terms_url: "https://example.test/terms", deletion_url: "https://example.test/delete")
    end
  end

  def create_cohort(school)
    curriculum = Curriculum.create!(school_id: school.id, name: "Test curriculum")
    Cohort.create!(school_id: school.id, curriculum: curriculum, name: "Test cohort", start_date: Date.new(2026, 12, 7), status: :active)
  end

  def person(name, school: @school, role: :admin)
    User.create!(clerk_id: name, email: "#{name}@example.test", role: role == :observer ? :student : role,
      first_name: "Test", last_name: name).tap do |user|
      user.clerk_identities.create!(issuer: ISSUER, clerk_user_id: name)
      school.school_memberships.create!(user: user, role: role, state: :active)
    end
  end

  def check_status(**options) = make_request(:get, **options)
  def attempt_send(**options) = make_request(:post, **options)

  def make_request(method, user: @admin, school: @school, cohort: @cohort, params: { template_key: "welcome" },
    profile: { email: user.email, email_verified: true })
    headers = { "Authorization" => "Bearer test_token" }
    headers["X-School-Slug"] = school.slug if school
    fetch = ->(issuer:, clerk_user_id:) { profile if issuer == ISSUER && clerk_user_id == user.clerk_id }
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "_clerk_issuer" => ISSUER }) do
      profile_service = Object.new
      profile_service.define_singleton_method(:fetch, fetch)
      ClerkUserProfileService.stub(:new, profile_service) do
        public_send(method, path(cohort), params: method == :post ? params : nil, headers: headers, as: :json)
      end
    end
  end

  def path(cohort) = "/api/v1/cohorts/#{cohort.id}/email_test_send"
  def payload = response.parsed_body
end
