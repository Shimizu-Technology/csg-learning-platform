require "test_helper"

class CohortEmailDeliveryStorageTest < ActiveSupport::TestCase
  setup do
    @cohort = create_cohort("delivery-storage")
    @occurrence = create_occurrence(@cohort)
    @recipient = User.create!(email: "delivery-recipient@example.test", clerk_id: "delivery-recipient")
    @now = Time.current.change(usec: 0)
  end

  test "one planned row becomes delivery history without changing identity or frozen timing" do
    timing = { "send_zone" => "UTC", "local_target_time" => "09:00" }
    delivery = plan_delivery(dispatch_timing: timing, next_eligible_at: @now, resolved_cutoff_at: @now + 1.hour)
    assert_equal [ "planned", 0, false, false ], delivery.values_at(:state, :attempt_number, :ever_ambiguous, :scrubbed)
    delivery.update!(state: "accepted", provider_id: "provider-accepted", variant_key: "default", settled_at: @now)
    @occurrence.update!(scheduled_at: @now + 1.day)

    reused = plan_delivery(dispatch_timing: { "send_zone" => "America/Chicago" })
    assert_equal delivery.id, reused.id
    assert_equal @occurrence, reused.occurrence
    assert_equal @recipient, reused.recipient_user
    assert_equal [ timing, @now, @now + 1.hour, "accepted", "provider-accepted" ],
      reused.values_at(:dispatch_timing, :next_eligible_at, :resolved_cutoff_at, :state, :provider_id)
    different_occurrence = create_occurrence(@cohort, key: "entry:reminder")
    refute_equal delivery.id, plan_delivery(occurrence: different_occurrence).id
    other_template = create_occurrence(@cohort, template: "check_in")
    refute_equal delivery.id, plan_delivery(occurrence: other_template).id
    assert_raises(ActiveRecord::ReadonlyAttributeError) { delivery.update!(recipient_key: "v2:#{"f" * 64}") }
  end

  test "planning a recorded trigger after the explicit cutoff persists expiry immediately" do
    cutoff = Time.utc(2027, 3, 16)
    travel_to cutoff + 1.hour do
      occurrence = CohortEmailOccurrence.create!(school_id: @cohort.school_id, cohort: @cohort, template_key: "welcome",
        sequence_entry_key: "welcome", occurrence_key: "entry:welcome:trigger:1", source_kind: "event_trigger",
        source_key: "1", activation_version: 1, state: "planned", message_snapshot: {
          "school_time_zone" => "UTC", "cutoff_date" => "2027-03-15", "send_window" => {},
          "rules" => { "trigger" => { "kind" => "first_enrollment" } }
        })
      event = CohortEmailTriggerEvent.create!(school_id: @cohort.school_id, cohort: @cohort, recipient_user: @recipient,
        recipient_key: "v1:#{"a" * 64}", source_key: "v1:#{"b" * 64}", kind: "first_enrollment",
        occurred_at: Time.current, capture_seq: 1)
      key_ring = CohortEmails::RecipientKey.new({ current: "v1", keys: { v1: "ab" * 32 } }.to_json)

      planned = CohortEmailRecipientDelivery.plan_for_recipient!(occurrence:, recipient_user: @recipient, learner: true, event:, key_ring:)

      assert_equal [ "expired", "cutoff_expired", nil, cutoff ],
        planned.reload.values_at(:state, :reason_code, :next_eligible_at, :resolved_cutoff_at)
    end
  end

  test "planning after the derived first eligible day persists expiry immediately" do
    cutoff = Time.utc(2027, 3, 16)
    travel_to cutoff + 1.hour do
      @occurrence.update!(anchor_date: Date.new(2027, 3, 15), message_snapshot: {
        "school_time_zone" => "UTC", "send_window" => {}, "rules" => { "validity" => { "kind" => "first_eligible_day" } }
      })
      key_ring = CohortEmails::RecipientKey.new({ current: "v1", keys: { v1: "ab" * 32 } }.to_json)

      planned = CohortEmailRecipientDelivery.plan_for_recipient!(occurrence: @occurrence, recipient_user: @recipient, learner: true, key_ring:)

      assert_equal [ "expired", "cutoff_expired", nil, cutoff ],
        planned.reload.values_at(:state, :reason_code, :next_eligible_at, :resolved_cutoff_at)
    end
  end

  test "planning from the explicit cutoff expires even while the live clock is before it" do
    cutoff = Time.utc(2027, 3, 16)
    travel_to cutoff - 1.hour do
      @occurrence.update!(anchor_date: Date.new(2027, 3, 15), message_snapshot: {
        "school_time_zone" => "UTC", "cutoff_date" => "2027-03-15", "send_window" => {}
      })
      key_ring = CohortEmails::RecipientKey.new({ current: "v1", keys: { v1: "ab" * 32 } }.to_json)

      planned = CohortEmailRecipientDelivery.plan_for_recipient!(occurrence: @occurrence, recipient_user: @recipient,
        learner: true, from: cutoff, key_ring:)

      assert_equal [ "expired", "cutoff_expired", nil, cutoff ],
        planned.reload.values_at(:state, :reason_code, :next_eligible_at, :resolved_cutoff_at)
    end
  end

  test "delivery checks require valid state nonnegative attempts deadlines and active timestamps" do
    invalid = {
      "state" => { state: "unexpected" },
      "attempt_number" => { attempt_number: -1 },
      "first_attempt_deadline" => { first_attempted_at: @now },
      "replay_has_deadline" => { replay_body: "{}" },
      "terminal_no_replay" => { state: "uncertain", replay_body: "{}", replay_deadline_at: @now },
      "non_scrubbed_timestamps" => { created_at: nil }
    }
    delivery = plan_delivery
    invalid.each do |check, attributes|
      assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_deliveries_#{check}") do
        delivery.update_columns(attributes)
      end
    end
    assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_deliveries_non_scrubbed_timestamps") do
      delivery.update_columns(updated_at: nil)
    end
    delivery.update!(state: "authorized", first_attempted_at: @now, replay_deadline_at: @now + 23.hours, replay_body: "{}")
    delivery.update!(state: "uncertain", replay_body: nil)
  end

  test "scrub rejects every field outside the allowlist and preserves opaque uniqueness" do
    delivery = plan_delivery
    mail = create_school_mail_delivery
    scrubbed_fields = {
      recipient_user_id: @recipient.id, variant_key: "default", reason_code: "provider_rejected", provider_id: "test-provider",
      school_mail_delivery_id: mail.id, dispatch_timing: { "send_zone" => "UTC" }, next_eligible_at: @now, resolved_cutoff_at: @now,
      queue_lease_token: "queue-token", queue_lease_expires_at: @now, attempt_token: "attempt-token", attempt_lease_expires_at: @now,
      attempt_number: 1, ever_ambiguous: true, first_attempted_at: @now, replay_deadline_at: @now, replay_body: "{}",
      settled_at: @now, created_at: @now, updated_at: @now
    }
    delivery.update!(scrubbed_fields.merge(state: "authorized"))
    assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_deliveries_scrubbed_clean") do
      delivery.update_columns(scrubbed: true)
    end

    cleared = scrubbed_fields.transform_values { nil }.merge(attempt_number: 0, ever_ambiguous: false, dispatch_timing: {})
    delivery.update_columns(cleared.merge(scrubbed: true, state: "uncertain"))
    scrubbed_fields.each do |field, value|
      attributes = { field => value }
      # Satisfy the replay checks so their failures cannot mask a broken scrub check.
      attributes.merge!(state: "authorized", replay_deadline_at: @now) if field == :replay_body
      attributes[:replay_deadline_at] = @now if field == :first_attempted_at
      assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_deliveries_scrubbed_clean") do
        delivery.update_columns(attributes)
      end
    end
    assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_deliveries_scrubbed_clean") do
      delivery.update_columns(state: "planned")
    end
    { attempt_approval_digest: "a" * 64, attempt_required_logistics: false }.each do |field, value|
      assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_deliveries_scrubbed_attempt_binding") do
        delivery.update_columns(field => value)
      end
    end
    delivery.update_columns(state: "accepted")
    assert_nil delivery.reload.attempt_approval_digest
    assert_nil delivery.attempt_required_logistics
    assert_equal [ true, "accepted", *cleared.values ], delivery.reload.values_at(:scrubbed, :state, *cleared.keys)

    assert_db_error(ActiveRecord::RecordNotUnique, "idx_cohort_email_deliveries_occ_recipient") do
      CohortEmailRecipientDelivery.insert!({ school_id: @cohort.school_id, occurrence_id: @occurrence.id,
        recipient_key: delivery.recipient_key, state: "planned" })
    end
  end

  test "delivery requires a same-school occurrence, restricts history parents and nullifies deleted mail attribution" do
    other = create_cohort("other-delivery-storage")
    delivery = plan_delivery
    mail = create_school_mail_delivery
    delivery.update!(school_mail_delivery: mail, provider_id: mail.provider_id)
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_deliveries_occurrence_school") do
      CohortEmailRecipientDelivery.where(id: delivery.id).update_all(occurrence_id: create_occurrence(other).id)
    end
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_deliveries_occurrence_school") { @occurrence.delete }
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_deliveries_recipient_user") { @recipient.delete }
    mail.delete
    assert_nil delivery.reload.school_mail_delivery_id
    assert_equal "test-provider", delivery.provider_id
  end

  test "repeat checks find one open item and notification stages persist independently" do
    delivery = plan_delivery
    attributes = { cohort: @cohort, dedupe_key: "required_mail_held:delivery:#{delivery.id}",
      reason_code: "required_mail_held", recipient_delivery_id: delivery.id }
    first = CohortEmailAttentionItem.create_or_find_open!(**attributes)
    first.update!(initial_notified_at: @now)
    assert_nil first.pre_cutoff_notified_at
    assert_nil first.at_cutoff_notified_at
    first.update!(pre_cutoff_notified_at: @now + 1.hour)
    assert_nil first.at_cutoff_notified_at
    first.update!(at_cutoff_notified_at: @now + 2.hours)
    repeated = CohortEmailAttentionItem.create_or_find_open!(**attributes)
    assert_equal first.id, repeated.id
    assert_equal [ @now, @now + 1.hour, @now + 2.hours ],
      repeated.values_at(:initial_notified_at, :pre_cutoff_notified_at, :at_cutoff_notified_at)
    assert_equal delivery, repeated.recipient_delivery

    first.update!(resolved_at: @now + 2.hours, resolution_code: "resolved_separately")
    fresh = CohortEmailAttentionItem.create_or_find_open!(**attributes)
    refute_equal first.id, fresh.id
    assert_equal [ fresh.id ], CohortEmailAttentionItem.open.where(cohort: @cohort).pluck(:id)
    assert_equal [ nil, nil, nil ], fresh.values_at(:initial_notified_at, :pre_cutoff_notified_at, :at_cutoff_notified_at)
  end

  test "opening an attention item preserves the caller's cohort saved changes" do
    @cohort.update!(name: "Updated cohort")
    changes = @cohort.saved_changes
    assert_equal [ "Delivery storage cohort", "Updated cohort" ], changes.fetch("name")

    CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "reapproval_required",
      reason_code: "reapproval_required")

    assert_equal changes, @cohort.saved_changes
  end

  test "attention items reject an occurrence in a different cohort in the same school" do
    assert_rejects_other_cohort_reference(:occurrence, create_occurrence(create_same_school_cohort))
  end

  test "attention items reject a delivery in a different cohort in the same school" do
    delivery = plan_delivery(occurrence: create_occurrence(create_same_school_cohort))
    assert_rejects_other_cohort_reference(:recipient_delivery, delivery)
  end

  test "attention references are same-school and history targets and resolver are restricted" do
    other = create_cohort("other-attention-storage")
    other_occurrence = create_occurrence(other)
    revision = create_revision(@cohort)
    delivery = plan_delivery
    item = CohortEmailAttentionItem.create!(school_id: @cohort.school_id, cohort: @cohort, reason_code: "required_mail_failed",
      dedupe_key: "required_mail_failed:delivery:#{delivery.id}", schedule_revision: revision, occurrence: @occurrence,
      recipient_delivery: delivery, resolved_by: @recipient, resolved_at: @now)

    {
      "cohort_school" => [ :cohort_id, other.id ],
      "revision_school" => [ :schedule_revision_id, create_revision(other).id ],
      "occurrence_school" => [ :occurrence_id, other_occurrence.id ],
      "delivery_school" => [ :recipient_delivery_id, plan_delivery(occurrence: other_occurrence).id ]
    }.each do |link, (column, id)|
      assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_attention_#{link}") do
        CohortEmailAttentionItem.where(id: item.id).update_all(column => id)
      end
    end
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_attention_revision_school") { revision.delete }
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_attention_delivery_school") { delivery.delete }

    item.update_columns(recipient_delivery_id: nil)
    CohortEmailRecipientDelivery.find(delivery.id).delete
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_attention_occurrence_school") { @occurrence.delete }
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_attention_resolved_by") { @recipient.delete }
  end

  test "cohort-only attention cascades with an empty cohort" do
    cohort_id = Cohort.insert!({ school_id: @cohort.school_id, curriculum_id: @cohort.curriculum_id,
      name: "Empty cohort", start_date: Date.current }).rows.sole.sole
    item = CohortEmailAttentionItem.create!(school_id: @cohort.school_id, cohort_id: cohort_id, reason_code: "reapproval_required",
      dedupe_key: "reapproval_required:cohort:#{cohort_id}")

    assert_equal 1, Cohort.where(id: cohort_id).delete_all
    refute CohortEmailAttentionItem.exists?(item.id)
  end

  private

  def create_same_school_cohort
    Cohort.create!(school_id: @cohort.school_id, curriculum: @cohort.curriculum,
      name: "Other cohort in the school", start_date: Date.current)
  end

  def assert_rejects_other_cohort_reference(association, reference)
    attributes = { cohort: @cohort, dedupe_key: "required_mail_failed", reason_code: "required_mail_failed" }
    assert_no_difference("CohortEmailAttentionItem.count") do
      from_helper = assert_raises(ActiveRecord::RecordInvalid) do
        CohortEmailAttentionItem.create_or_find_open!(**attributes, "#{association}_id": reference.id)
      end
      from_create = assert_raises(ActiveRecord::RecordInvalid) do
        CohortEmailAttentionItem.create!(**attributes, school_id: @cohort.school_id, association => reference)
      end

      [ from_helper, from_create ].each do |error|
        assert_includes error.record.errors[association], "must belong to the attention item's cohort"
      end
    end
  end

  def plan_delivery(occurrence: @occurrence, **attributes)
    key_ring = CohortEmails::RecipientKey.new({ current: "v1", keys: { v1: "ab" * 32 } }.to_json)
    CohortEmailRecipientDelivery.create_or_find_planned!(occurrence: occurrence, recipient_user: @recipient, key_ring: key_ring, **attributes)
  end

  def create_cohort(slug)
    school = School.create!(slug: slug, name: slug, time_zone: "UTC")
    curriculum = Curriculum.create!(school_id: school.id, name: "Delivery storage curriculum")
    Cohort.create!(school_id: school.id, curriculum: curriculum, name: "Delivery storage cohort", start_date: Date.current)
  end

  def create_occurrence(cohort, key: "entry:welcome", template: "welcome")
    CohortEmailOccurrence.create!(school_id: cohort.school_id, cohort: cohort, template_key: template,
      occurrence_key: key, source_kind: "manual", source_key: "request", activation_version: 1, state: "planned")
  end

  def create_revision(cohort)
    CohortEmailScheduleRevision.create!(school_id: cohort.school_id, cohort: cohort, revision: 1,
      draft_fingerprint: "a" * 64, activation_version: 1, approved_at: @now, approval_seq: 1, epoch_first_approval_seq: 1)
  end

  def create_school_mail_delivery
    SchoolMailDelivery.create!(school_id: @cohort.school_id, provider_id: "test-provider", recipient_digest: "a" * 64)
  end

  def assert_db_error(error, constraint, &block)
    failure = assert_raises(error) { ActiveRecord::Base.transaction(requires_new: true, &block) }
    assert_equal constraint, failure.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end
end
