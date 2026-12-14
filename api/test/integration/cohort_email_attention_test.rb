require "test_helper"
require "minitest/mock"

class CohortEmailAttentionTest < ActionDispatch::IntegrationTest
  KEYS = %w[ACTIVE_SCHOOL_SLUGS RESEND_FROM_EMAIL PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original = ENV.to_h.slice(*KEYS)
    CsgSchoolBootstrap.new(apply: true).run
    @school = School.create!(name: "Synthetic Attention School", slug: "synthetic-attention", time_zone: "UTC")
    @other = School.create!(name: "Synthetic Other School", slug: "synthetic-other", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @other.slug ].join(",")
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true },
      cohort_email_reply_to: "support@example.test")
    SchoolSetting.create!(school_id: @other.id, features: { "cohort_emails" => true },
      cohort_email_reply_to: "support@example.test")
    @cohort = create_cohort(@school)
    @foreign = create_cohort(@other)
    @admin = user("admin", "admin")
    @recipient = user("learner", "student")
    @now = Time.utc(2027, 3, 15, 9)
    @revision = CohortEmailScheduleRevision.create!(school: @school, cohort: @cohort, revision: 1, activation_version: 0,
      approved_by: @admin, approved_at: @now - 1.day, approval_seq: 1, epoch_first_approval_seq: 1, draft_fingerprint: "synthetic")
    @occurrence = CohortEmailOccurrence.create!(school: @school, cohort: @cohort, schedule_revision: @revision,
      template_key: "welcome", occurrence_key: "entry:welcome", sequence_entry_key: "welcome", source_kind: "fixed_schedule",
      source_key: "welcome", activation_version: 0, state: "active", scheduled_at: @now, expires_at: @now + 10.hours,
      message_snapshot: { rules: { category: "required_logistics", trigger: { kind: "date_offset", anchor: "phase_start", phase_key: "live", offset_days: 0 } } })
    @delivery = delivery(@recipient)
  end

  teardown { KEYS.each { |key| ENV[key] = @original[key] } }

  test "pause shows only committed authorizations and resume preserves the queue" do
    @delivery.update!(state: "authorized", attempt_number: 1, first_attempted_at: @now,
      replay_deadline_at: @now + 1.hour, attempt_token: SecureRandom.uuid)
    queued = delivery(user("queued", "student"))
    queued.update!(queue_lease_token: SecureRandom.uuid, queue_lease_expires_at: @now + 1.minute)
    travel_to(@now) do
      call(:post, "email_schedule/pause")
      assert_response :ok
      assert_equal 1, response.parsed_body.fetch("in_flight_count")
      assert_equal @now, Time.iso8601(response.parsed_body.fetch("paused_at"))
      call(:post, "email_schedule/pause")
      assert_response :ok
      call(:post, "email_schedule/resume")
      assert_response :ok
      assert_nil response.parsed_body.fetch("paused_at")
      assert_equal 1, response.parsed_body.fetch("current_queued_count")
    end
    assert_equal "authorized", @delivery.reload.state
    assert_equal "planned", queued.reload.state
    assert_equal [ "cohort_email.paused", "cohort_email.resumed" ],
      SchoolAuditEvent.where(school_id: @school.id, actor_id: @admin.id, subject_type: "Cohort").where(action: %w[cohort_email.paused cohort_email.resumed]).order(:id).pluck(:action)
  end

  test "alert stages use the short validity deadline and do not duplicate or leak after demotion" do
    @delivery.update!(state: "held")
    alert = item("required_mail_held")
    assert_equal 1, notify_at(@now)
    assert_equal 0, notify_at(@now + 5.hours - 1.second)
    assert_equal 1, notify_at(@now + 5.hours)
    assert_equal 0, notify_at(@now + 5.hours)
    assert_equal 1, notify_at(@now + 10.hours)
    assert_equal 0, notify_at(@now + 10.hours)
    assert_equal [ @now, @now + 5.hours, @now + 10.hours ], alert.reload.values_at(
      :initial_notified_at, :pre_cutoff_notified_at, :at_cutoff_notified_at)
    notice = Notification.where(notifiable: alert).sole
    assert_equal "Cohort email reached its cutoff", notice.title
    assert_equal @now + 10.hours, notice.created_at
    assert_nil notice.destination
    assert_equal "/admin/cohorts/#{@cohort.id}?tab=communication#email-attention", notice.destination_path
    membership = @admin.school_memberships.sole
    assert Notification.visible_to(@admin, context: SchoolContext.from_membership(membership)).exists?(notice.id)
    membership.update!(role: "instructor")
    refute Notification.visible_to(@admin, context: SchoolContext.from_membership(membership)).exists?(notice.id)
    call(:get, "email_attention_items")
    assert_response :forbidden
  end

  test "terminal no eligible tick alerts immediately and consumes only the cutoff stage" do
    @delivery.update!(state: "expired", reason_code: "no_eligible_tick", settled_at: @now)
    alert = item("required_mail_at_cutoff")
    assert_equal 1, notify_at(@now)
    assert_equal [ nil, nil, @now ], alert.reload.values_at(:initial_notified_at, :pre_cutoff_notified_at, :at_cutoff_notified_at)
    assert_equal "Cohort email reached its cutoff", Notification.where(notifiable: alert).sole.title
    assert_equal 0, notify_at(@now + 6.hours)
    assert_equal 0, notify_at(@now + 10.hours)
  end

  test "simultaneous stages upsert once and persist both markers" do
    alert = item("required_mail_held")
    now = @now + 5.hours
    original = Notification.method(:upsert_all)
    writes = 0
    Notification.stub(:upsert_all, ->(rows, **options) { writes += 1; original.call(rows, **options) }) do
      assert_equal 2, notify_at(now)
    end
    assert_equal 1, writes
    assert_equal [ now, now, nil ], alert.reload.values_at(:initial_notified_at, :pre_cutoff_notified_at, :at_cutoff_notified_at)
    assert_equal "Cohort email is approaching its cutoff", Notification.where(notifiable: alert).sole.title
  end

  test "disable after history loads the cached setting prevents resolution and audit writes" do
    alert = item("required_mail_held")
    original = School.method(:find)
    disable_won = false
    School.stub(:find, ->(*ids) {
      if ids == [ @school.id ] && caller_locations.any? { |location| location.base_label == "with_school_membership_lock" }
        cached = SchoolSetting::RequestCache.scoped_settings.values.find { |setting| setting&.school_id == @school.id }
        assert_equal true, cached.features.fetch("cohort_emails")
        @setting.update!(features: { "cohort_emails" => false })
        disable_won = true
      end
      original.call(*ids)
    }) do
      assert_no_changes -> { alert.reload.attributes } do
        assert_no_changes -> { @delivery.reload.attributes } do
          assert_no_difference -> { SchoolAuditEvent.where(action: "cohort_email.attention_resolved").count } do
            call(:post, "email_attention_items/#{alert.id}/resolve", params: { resolution_code: "resolved_separately" })
            assert_response :forbidden
          end
        end
      end
    end
    assert disable_won
  end

  test "long validity alerts exactly 24 hours before cutoff" do
    @delivery.update!(state: "held", resolved_cutoff_at: @now + 48.hours)
    alert = item("required_mail_held")
    assert_equal 1, notify_at(@now)
    assert_equal 0, notify_at(@now + 24.hours - 1.second)
    assert_equal 1, notify_at(@now + 24.hours)
    assert_equal @now + 24.hours, alert.reload.pre_cutoff_notified_at
  end

  test "outside resolution retires queued work and other open issues for the same delivery" do
    @delivery.update!(state: "held", queue_lease_token: SecureRandom.uuid, queue_lease_expires_at: @now + 10.minutes)
    primary = item("required_mail_held")
    related = item("required_mail_at_cutoff")
    call(:post, "email_attention_items/#{primary.id}/resolve", params: { resolution_code: "resolved_separately" })
    assert_response :ok
    assert_equal [ "cancelled", "resolved_separately", nil ], @delivery.reload.values_at(:state, :reason_code, :queue_lease_token)
    assert_equal "resolved_separately", related.reload.resolution_code
  end

  test "preserves an issue with no admins and hides deletion-excluded issues from all school surfaces" do
    pending = item("reapproval_required")
    member = @admin.school_memberships.sole
    member.update!(state: "revoked")
    assert_equal 0, notify_at(@now)
    assert_nil pending.reload.initial_notified_at
    member.update!(state: "active")
    assert_equal 1, notify_at(@now)
    DataDeletionRequest.create!(user: @recipient, status: :pending)
    call(:get, "email_attention_items")
    assert_empty response.parsed_body.fetch("items")
    call(:post, "email_attention_items/#{pending.id}/resolve", params: { resolution_code: "resolved_separately" })
    assert_response :not_found
    assert_empty Notification.visible_to(@admin, context: SchoolContext.from_membership(member)).where(notifiable: pending)
    assert_equal 0, notify_at(@now + 5.hours)
    assert_equal "no_longer_applicable", pending.reload.resolution_code
  end

  test "outside resolution is idempotent and uncertain replacement requires current prior-outcome review" do
    @delivery.update!(state: "uncertain", ever_ambiguous: true, first_attempted_at: @now, replay_deadline_at: @now + 1.hour)
    problem = item("required_mail_uncertain")
    path = "email_attention_items/#{problem.id}/resolve"
    call(:get, "email_attention_items")
    version = response.parsed_body.fetch("items").sole.fetch("outcome_version")
    call(:post, path, params: { resolution_code: "replaced_with_one_off" })
    assert_response :conflict
    assert_raises(Minitest::Assertion) { OpenapiContract.validate_request!(request) }
    @delivery.update!(updated_at: @delivery.updated_at + 1.second)
    assert_no_changes -> { problem.reload.attributes } do
      assert_no_difference -> { SchoolAuditEvent.where(action: "cohort_email.attention_resolved").count } do
        call(:post, path, params: { resolution_code: "replaced_with_one_off", outcome_version: version, acknowledge_duplicate_risk: true })
        assert_response :conflict
        OpenapiContract.validate_request!(request)
      end
    end
    call(:get, "email_attention_items")
    options = { resolution_code: "replaced_with_one_off", outcome_version: response.parsed_body.fetch("items").sole.fetch("outcome_version") }
    call(:post, path, params: options)
    assert_response :unprocessable_entity
    assert_no_changes -> { @delivery.reload.attributes } do
      assert_no_difference("CohortEmailRecipientDelivery.count") do
        call(:post, path, params: options.merge(acknowledge_duplicate_risk: true))
        assert_response :ok
        OpenapiContract.validate_request!(request)
      end
    end
    assert_equal "replaced_with_one_off", problem.reload.resolution_code
    separate = item("required_mail_at_cutoff")
    2.times do
      call(:post, "email_attention_items/#{separate.id}/resolve", params: { resolution_code: "resolved_separately" })
      assert_response :ok
    end
    assert_equal 1, SchoolAuditEvent.where(action: "cohort_email.attention_resolved", subject_id: separate.id).count
  end

  test "school disable retires approval and queued work while preserving authorized and accepted history" do
    authorized = delivery(user("authorized", "student"), state: "authorized")
    accepted = delivery(user("accepted", "student"), state: "accepted")
    held = item("required_mail_held")
    ambiguous = attempted_delivery("disable-ambiguous", state: "held", ever_ambiguous: true)
    definite = attempted_delivery("disable-definite", state: "planned")
    hidden = attempted_delivery("disable-private", state: "held", ever_ambiguous: true)
    DataDeletionRequest.create!(user: hidden.recipient_user, status: :pending)
    as_user(@admin) do |headers|
      patch "/api/v1/cohort_email_settings", params: { enabled: false }, headers:, as: :json
    end
    assert_response :ok
    assert_equal 1, @setting.reload.cohort_email_activation_version
    assert_not_nil @revision.reload.superseded_at
    assert_equal "cancelled", @occurrence.reload.state
    assert_equal [ "cancelled", "school_disabled" ], @delivery.reload.values_at(:state, :reason_code)
    assert_retired_attempt(ambiguous, "uncertain", "school_disabled")
    assert_retired_attempt(definite, "cancelled", "school_disabled")
    assert_retired_attempt(hidden, "uncertain", "not_eligible_for_email")
    assert_equal [ ambiguous.id ], CohortEmailAttentionItem.open.where(reason_code: "required_mail_uncertain").pluck(:recipient_delivery_id)
    assert_history_reason("The school turned off cohort email.")
    assert_equal "authorized", authorized.reload.state
    assert_equal "accepted", accepted.reload.state
    assert_equal "no_longer_applicable", held.reload.resolution_code
    call(:get, "email_attention_items")
    assert_response :ok
    assert_equal false, response.parsed_body.fetch("actionable")
    ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
    as_user(@admin) do |headers|
      patch "/api/v1/cohort_email_settings", params: { enabled: true }, headers:, as: :json
    end
    assert_response :ok
    refute @revision.reload.current_activation?(@setting.reload.cohort_email_activation_version)
    assert_equal "cancelled", @delivery.reload.state
  end

  test "delivery-mode edit returns current unsent mail to review and fences ambiguous replay" do
    ambiguous = delivery(user("ambiguous", "student"), state: "retryable_uncertain", ever_ambiguous: true,
      first_attempted_at: @now - 5.minutes, replay_deadline_at: @now + 5.hours, replay_body: '{"synthetic":true}',
      attempt_approval_digest: "synthetic", attempt_required_logistics: true)
    definite = attempted_delivery("mode-definite", state: "held")
    held = attempted_delivery("mode-ambiguous", state: "held", ever_ambiguous: true)
    stale = delivery(user("stale", "student"), resolved_cutoff_at: @now - 1.second)
    evidence = ambiguous.values_at(:recipient_key, :first_attempted_at, :replay_deadline_at, :attempt_approval_digest)
    travel_to(@now) do
      as_user(@admin) { |headers| patch "/api/v1/cohorts/#{@cohort.id}", headers:, params: { course_delivery: "guided" }, as: :json }
    end
    assert_response :ok
    assert_equal "review_required", @occurrence.reload.state
    assert_equal "review_required", @delivery.reload.state
    assert_retired_attempt(held, "uncertain", "reapproval_after_ambiguous_attempt")
    assert_retired_attempt(definite, "failed", "reapproval_required")
    call(:get, "email_attention_items")
    assert_response :ok
    issue = response.parsed_body.fetch("items").find { |entry| entry["delivery_id"] == definite.id }
    assert_equal [ "required_mail_failed", false, true, true ], issue.values_at(
      "reason_code", "can_reapprove", "can_resolve_separately", "can_record_replacement")
    assert_history_reason("The schedule changed and automatic retries stopped.")
    assert_equal "uncertain", ambiguous.reload.state
    assert_nil ambiguous.replay_body
    assert_equal evidence, ambiguous.values_at(:recipient_key, :first_attempted_at, :replay_deadline_at, :attempt_approval_digest)
    assert_equal "planned", stale.reload.state
    assert_includes CohortEmailAttentionItem.open.where(cohort: @cohort).pluck(:reason_code), "required_mail_uncertain"
  end

  test "date observer changes only bound occurrences inside the caller transaction" do
    CohortEmailConfiguration.create!(school: @school, cohort: @cohort,
      phase_bindings: { live: { label: "Live", start_anchor: { kind: "module_start", module_id: 99 } } })
    key = @occurrence.occurrence_key
    travel_to(@now) do
      School.transaction do
        @school.lock!("FOR NO KEY UPDATE")
        @cohort.lock!("FOR NO KEY UPDATE")
        CohortEmails::EffectiveDateObserver.call(cohort: @cohort, changed_module_ids: [ 100 ])
        assert_equal "active", @occurrence.reload.state
        CohortEmails::EffectiveDateObserver.call(cohort: @cohort, changed_module_ids: [ 99 ])
        assert_equal [ "review_required", key ], @occurrence.reload.values_at(:state, :occurrence_key)
        assert_equal "review_required", @delivery.reload.state
        assert CohortEmailAttentionItem.open.exists?(cohort: @cohort, reason_code: "reapproval_required")
        raise ActiveRecord::Rollback
      end
    end
    assert_equal "active", @occurrence.reload.state
    assert_empty CohortEmailAttentionItem.where(cohort: @cohort)
  end

  test "date observer follows downstream offsets and inherited aliases with explicit overrides" do
    @setting.update!(cohort_email_defaults: { field_alias_bindings: { live_start_date: "downstream", live_class_link: "downstream" } })
    CohortEmailConfiguration.create!(school: @school, cohort: @cohort, field_alias_bindings: { live_class_link: "independent" },
      phase_bindings: {
        live: { label: "Live", end_anchor: { kind: "module_end", module_id: 99 } },
        intermediate: { label: "Intermediate", start_anchor: { kind: "offset", relative_to: "phase_end", phase_key: "live", days: 1 } },
        downstream: { label: "Downstream", start_anchor: { kind: "offset", relative_to: "phase_start", phase_key: "intermediate", days: 1 },
          end_anchor: { kind: "date", date: "2027-04-01" } },
        independent: { label: "Independent", start_anchor: { kind: "module_start", module_id: 100 } }
      })
    alias_occurrence = occurrence_with_field("alias", "live_start_date")
    overridden = occurrence_with_field("override", "live_class_link")
    end_only = occurrence_with_field("end-only", "phase.downstream.end_date")
    unaffected = attempted_delivery("date-end-only", state: "held", ever_ambiguous: true, occurrence: end_only)
    held = attempted_delivery("date-ambiguous", state: "held", ever_ambiguous: true, occurrence: alias_occurrence)
    definite = attempted_delivery("date-definite", state: "planned", occurrence: alias_occurrence)
    revision_history = @revision.attributes

    travel_to(@now) do
      School.transaction do
        @school.lock!("FOR NO KEY UPDATE")
        @cohort.lock!("FOR NO KEY UPDATE")
        CohortEmails::EffectiveDateObserver.call(cohort: @cohort, changed_module_ids: [ 99 ])
      end
    end
    assert_equal "review_required", alias_occurrence.reload.state
    assert_equal "active", overridden.reload.state
    assert_equal "active", end_only.reload.state
    assert_equal [ "held", "synthetic" ], unaffected.reload.values_at(:state, :replay_body)
    assert_empty CohortEmailAttentionItem.where(occurrence_id: end_only.id)
    assert_equal revision_history, @revision.reload.attributes
    assert_retired_attempt(held, "uncertain", "reapproval_after_ambiguous_attempt")
    assert_retired_attempt(definite, "failed", "reapproval_required")
  end

  test "archive cancels queued work and destroy refuses retained email history" do
    authorized = attempted_delivery("archive-authorized", state: "authorized")
    history = authorized.attributes
    held = attempted_delivery("archive-held", state: "held", ever_ambiguous: true)
    definite = attempted_delivery("archive-definite", state: "planned")
    as_user(@admin) { |headers| patch "/api/v1/cohorts/#{@cohort.id}", headers:, params: { status: "archived" }, as: :json }
    assert_response :ok
    assert_equal [ "cancelled", "cohort_archived" ], @delivery.reload.values_at(:state, :reason_code)
    assert_equal history.except("reason_code", "updated_at"), authorized.reload.attributes.except("reason_code", "updated_at")
    assert_equal "cohort_archived", authorized.reason_code
    assert_retired_attempt(held, "uncertain", "cohort_archived")
    assert_retired_attempt(definite, "cancelled", "cohort_archived")
    assert_history_reason("The cohort was archived.")
    as_user(@admin) { |headers| delete "/api/v1/cohorts/#{@cohort.id}", headers: }
    assert_response :conflict
  end

  test "all actions refuse unauthenticated, observer, foreign, throttled and unavailable requests" do
    observer = user("observer", "observer")
    item_id = item("required_mail_held").id
    {
      "email_schedule/pause" => :post, "email_schedule/resume" => :post, "email_attention_items" => :get,
      "email_attention_items/#{item_id}/resolve" => :post
    }.each do |path, method|
      call(method, path, actor: nil)
      assert_response :unauthorized
      call(method, path, actor: observer)
      assert_response :forbidden
      call(method, path, cohort: @foreign)
      assert_response :not_found
      CohortEmailDispatchControl.stub(:table_exists?, false) do
        call(method, path)
        assert_response :service_unavailable
      end
      policy = ApiRateLimits::AUTHENTICATED.fetch(:all)
      ApiRateLimits::STORE.write("rate-limit:authenticated-api:all:#{@admin.id}", policy.fetch(:to), expires_in: policy.fetch(:within))
      call(method, path)
      assert_response :too_many_requests
      ApiRateLimits::STORE.clear
    end
  end

  test "dispatch action validates failed control writes without committing" do
    invalid = CohortEmailDispatchControl.new
    invalid.errors.add(:base, "Synthetic validation error")
    invalid.stub(:update!, ->(*) { raise ActiveRecord::RecordInvalid, invalid }) do
      relation = CohortEmailDispatchControl.where(school_id: @school.id, cohort_id: @cohort.id)
      relation.stub(:lock, relation) do
        relation.stub(:first_or_initialize, invalid) do
          CohortEmailDispatchControl.stub(:where, relation) do
            %w[resume pause].each do |action|
              invalid.paused_at = action == "resume" ? @now : nil
              call(:post, "email_schedule/#{action}")
              assert_response :unprocessable_entity
            end
          end
        end
      end
    end
  end

  test "privacy-only occurrence stays hidden while the cohort schedule still needs review" do
    DataDeletionRequest.create!(user: @recipient, status: :pending)
    travel_to(@now) do
      as_user(@admin) { |headers| patch "/api/v1/cohorts/#{@cohort.id}", headers:, params: { course_delivery: "guided" }, as: :json }
      assert_response :ok
      assert_equal "skipped", @delivery.reload.state
      assert_empty CohortEmailAttentionItem.open.where(occurrence_id: @occurrence.id)
      assert_equal 1, notify_at(@now)
      call(:get, "email_attention_items")
      review = response.parsed_body.fetch("items").sole
      assert review.fetch("can_reapprove")
      refute review.fetch("can_resolve_separately")
      assert_no_difference -> { SchoolAuditEvent.where(action: "cohort_email.attention_resolved").count } do
        call(:post, "email_attention_items/#{review.fetch('id')}/resolve", params: { resolution_code: "resolved_separately" })
        assert_response :conflict
      end
      assert_nil CohortEmailAttentionItem.find(review.fetch("id")).resolved_at
    end
  end

  test "failed audit rolls back a written pause" do
    control = CohortEmailDispatchControl.create!(school: @school, cohort: @cohort)
    invalid = SchoolAuditEvent.new
    invalid.errors.add(:base, "Synthetic audit failure")
    audit_called = false

    travel_to(@now) do
      SchoolAuditLedger.stub(:record!, ->(**attributes) {
        assert_equal "cohort_email.paused", attributes.fetch(:action)
        assert_equal [ @now, @admin.id ], control.reload.values_at(:paused_at, :paused_by_id)
        audit_called = true
        raise ActiveRecord::RecordInvalid, invalid
      }) do
        assert_no_changes -> { control.reload.attributes } do
          call(:post, "email_schedule/pause")
          assert_response :unprocessable_entity
        end
      end
    end

    assert audit_called
    refute SchoolAuditEvent.exists?(school_id: @school.id, action: "cohort_email.paused")
  end

  test "attention_items returns the current authoritative school_time_zone after a mid-session school timezone change" do
    item("required_mail_at_cutoff")
    call(:get, "email_attention_items")
    assert_response :ok
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "UTC", response.parsed_body.fetch("school_time_zone")

    @school.update!(time_zone: "America/Los_Angeles")
    @other.update!(time_zone: "Asia/Tokyo")

    call(:get, "email_attention_items")
    assert_response :ok
    assert_equal "America/Los_Angeles", response.parsed_body.fetch("school_time_zone")

    call(:get, "email_attention_items", cohort: @foreign)
    assert_response :not_found
  end

  private

  def create_cohort(school)
    curriculum = Curriculum.create!(school_id: school.id, name: "Synthetic curriculum")
    Cohort.create!(school_id: school.id, curriculum:, name: "Synthetic cohort", start_date: Date.new(2027, 3, 15), status: :active)
  end

  def user(key, role)
    User.create!(clerk_id: "attention-#{key}", email: "#{key}@example.test", role: role == "observer" ? "student" : role).tap do |account|
      @school.school_memberships.create!(user: account, role:, state: "active")
    end
  end

  def delivery(user, **attributes)
    CohortEmailRecipientDelivery.create!({
      school: @school, occurrence: @occurrence, recipient_user: user, recipient_key: SecureRandom.hex(16),
      state: "planned", resolved_cutoff_at: @now + 10.hours,
      dispatch_timing: { first_eligible_utc_at: @now.iso8601 }
    }.merge(attributes))
  end

  def occurrence_with_field(key, field)
    template = CohortEmailTemplateVersion.create!(school: @school, template_key: key, version: 1, name: key,
      subject: "Reminder", body: "Reminder: {#{field}}")
    @occurrence.dup.tap do |occurrence|
      occurrence.assign_attributes(template_key: key, occurrence_key: key, template_version: template,
        message_snapshot: { rules: template.rules })
      occurrence.save!
    end
  end

  def attempted_delivery(key, **attributes)
    delivery(user(key, "student"), first_attempted_at: @now - 5.minutes, attempt_number: 1,
      replay_deadline_at: @now + 1.hour, replay_body: "synthetic", attempt_approval_digest: "synthetic",
      attempt_required_logistics: true, attempt_token: SecureRandom.uuid, attempt_lease_expires_at: @now + 1.minute,
      queue_lease_token: SecureRandom.uuid,
      queue_lease_expires_at: @now + 1.minute, **attributes)
  end

  def assert_retired_attempt(delivery, state, reason)
    assert_equal [ state, reason ], delivery.reload.values_at(:state, :reason_code)
    assert_equal [ nil ] * 6, delivery.values_at(:replay_body, :next_eligible_at, :queue_lease_token, :queue_lease_expires_at,
      :attempt_token, :attempt_lease_expires_at)
    assert_equal [ @now - 5.minutes, 1, @now + 1.hour, "synthetic" ], delivery.values_at(
      :first_attempted_at, :attempt_number, :replay_deadline_at, :attempt_approval_digest)
  end

  def assert_history_reason(reason)
    call(:get, "email_deliveries")
    assert_response :ok
    assert_includes response.parsed_body.fetch("deliveries").pluck("reason_label"), reason
  end

  def item(code)
    CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, reason_code: code, occurrence_id: @occurrence.id,
      recipient_delivery_id: @delivery.id, dedupe_key: "#{code}:delivery:#{@delivery.id}")
  end

  def notify_at(now)
    CohortEmails::AttentionManager.new(@school, clock: -> { now }).call
  end

  def as_user(actor)
    headers = { "X-School-Slug" => @school.slug }
    return yield(headers) unless actor

    headers["Authorization"] = "Bearer test_token"
    ClerkAuth.stub(:verify, { "sub" => actor.clerk_id, "email" => actor.email }) { yield headers }
  end

  def call(method, suffix, actor: @admin, cohort: @cohort, params: {})
    path = "/api/v1/cohorts/#{cohort.id}/#{suffix}"
    as_user(actor) do |headers|
      method == :get ? get(path, headers:) : post(path, headers:, params:, as: :json)
    end
  end
end
