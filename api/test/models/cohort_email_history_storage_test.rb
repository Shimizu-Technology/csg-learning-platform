require "test_helper"

class CohortEmailHistoryStorageTest < ActiveSupport::TestCase
  setup do
    @cohort = create_cohort("email-history")
    @other_cohort = create_cohort("other-email-history")
    @actor = User.create!(email: "email-history@example.test", clerk_id: "email-history")
    @now = Time.current
  end

  test "only one revision can be active and retired revisions keep their identity and snapshot" do
    first = CohortEmailScheduleRevision.create!(revision_attributes.merge(schedule_snapshot: { "entries" => [ { "sequence_entry_key" => "welcome", "first_approved_seq" => 1 } ] }))
    assert_db_error(ActiveRecord::RecordNotUnique, "idx_cohort_email_sched_rev_one_active") do
      CohortEmailScheduleRevision.insert!(revision_attributes.merge(revision: 2, approval_seq: 2))
    end

    first.update!(superseded_at: @now)
    second = CohortEmailScheduleRevision.create!(revision_attributes.merge(revision: 2, approval_seq: 2))
    assert_equal [ second.id ], CohortEmailScheduleRevision.active.where(cohort_id: @cohort.id).pluck(:id)
    assert_equal({ "entries" => [ { "sequence_entry_key" => "welcome", "first_approved_seq" => 1 } ] }, first.reload.schedule_snapshot)
    assert_equal first.epoch_first_approval_seq, second.epoch_first_approval_seq
    assert_db_error(ActiveRecord::RecordNotUnique, "idx_cohort_email_sched_rev_cohort_rev") do
      CohortEmailScheduleRevision.insert!(revision_attributes.merge(superseded_at: @now))
    end
  end

  test "approval must match the current activation and have no supersession" do
    revision = CohortEmailScheduleRevision.create!(revision_attributes.merge(activation_version: 2))
    assert revision.current_activation?(2)
    refute revision.current_activation?(3)

    revision.update!(superseded_at: @now)
    refute revision.current_activation?(2)
  end

  test "revision checks reject nonpositive numbers and order values" do
    %i[revision approval_seq epoch_first_approval_seq].each do |column|
      assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_sched_rev_#{column}") do
        CohortEmailScheduleRevision.insert!(revision_attributes.merge(column => 0))
      end
    end
  end

  test "saving a newer draft leaves the reviewed snapshot identifiable" do
    template = create_template(@cohort)
    snapshot = { "entries" => [ { "sequence_entry_key" => "welcome", "template_version_id" => template.id } ] }
    approved = CohortEmailScheduleRevision.create!(revision_attributes.merge(schedule_snapshot: snapshot))
    draft = CohortEmailConfiguration.create!(school_id: @cohort.school_id, cohort: @cohort)
    draft.update!(sequence_overrides: {
      "mode" => "custom",
      "entries" => [ { "key" => "reminder", "template_key" => template.template_key, "template_version_id" => template.id, "variant_overrides" => {} } ],
      "omitted_keys" => []
    })

    assert_equal [ "reminder" ], draft.reload.sequence_overrides.fetch("entries").pluck("key")
    assert_equal [ approved.id, snapshot ], CohortEmailScheduleRevision.active.where(cohort_id: @cohort.id).pluck(:id, :schedule_snapshot).sole
  end

  test "all history tables reject a cohort from another school" do
    [
      [ CohortEmailScheduleRevision, revision_attributes, "fk_cohort_email_sched_rev_cohort_school" ],
      [ CohortEmailTriggerEvent, trigger_attributes, "fk_cohort_email_triggers_cohort_school" ],
      [ CohortEmailOccurrence, occurrence_attributes, "fk_cohort_email_occurrences_cohort_school" ]
    ].each do |model, attributes, constraint|
      assert_db_error(ActiveRecord::InvalidForeignKey, constraint) do
        model.insert!(attributes.merge(cohort_id: @other_cohort.id))
      end
    end
  end

  test "all history tables restrict deletion of cohorts and referenced users" do
    # A bare cohort isolates these constraints from the workspace FK created by the model's callback.
    cohort_id = Cohort.insert!({ school_id: @cohort.school_id, curriculum_id: @cohort.curriculum_id,
      name: "Bare cohort", start_date: Date.current }).first.fetch("id")
    [
      [ CohortEmailScheduleRevision, revision_attributes.merge(approved_by_id: @actor.id), "fk_cohort_email_sched_rev", "approved_by" ],
      [ CohortEmailTriggerEvent, trigger_attributes, "fk_cohort_email_triggers", "recipient_user" ],
      [ CohortEmailOccurrence, occurrence_attributes.merge(created_by_id: @actor.id), "fk_cohort_email_occurrences", "created_by" ]
    ].each do |model, attributes, prefix, user_link|
      row = model.create!(attributes.merge(cohort_id: cohort_id))
      assert_db_error(ActiveRecord::InvalidForeignKey, "#{prefix}_cohort_school") { Cohort.where(id: cohort_id).delete_all }
      assert_db_error(ActiveRecord::InvalidForeignKey, "#{prefix}_#{user_link}") { User.where(id: @actor.id).delete_all }
      row.delete
    end
  end

  test "one-time events dedupe by opaque key and user while each certificate has its own identity" do
    enrollment = CohortEmailTriggerEvent.create!(trigger_attributes)
    assert_equal [ enrollment.id ], CohortEmailTriggerEvent.pending.where(cohort_id: @cohort.id).pluck(:id)

    assert_db_error(ActiveRecord::RecordNotUnique, "idx_cohort_email_triggers_one_time_user") do
      CohortEmailTriggerEvent.insert!(trigger_attributes.merge(recipient_key: "v2:#{"a" * 64}"))
    end

    enrollment.update!(recipient_user_id: nil, occurred_at: nil, capture_seq: nil, created_at: nil, scrubbed: true, planned: true)
    assert_empty CohortEmailTriggerEvent.pending.where(cohort_id: @cohort.id)
    assert_db_error(ActiveRecord::RecordNotUnique, "idx_cohort_email_triggers_one_time") do
      CohortEmailTriggerEvent.insert!(trigger_attributes.merge(source_key: "v1:#{"c" * 64}"))
    end

    certificate = trigger_attributes.merge(kind: "certificate_issued")
    CohortEmailTriggerEvent.create!(certificate)
    CohortEmailTriggerEvent.create!(certificate.merge(source_key: "v1:#{"c" * 64}"))
    assert_db_error(ActiveRecord::RecordNotUnique, "idx_cohort_email_triggers_certificate") do
      CohortEmailTriggerEvent.insert!(certificate)
    end
  end

  test "trigger checks require capture data and scrub all personal fields and cursors" do
    assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_triggers_kind") do
      CohortEmailTriggerEvent.insert!(trigger_attributes.merge(kind: "other"))
    end
    { occurred_at: nil, capture_seq: nil, created_at: nil }.each do |column, value|
      assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_triggers_active_fields") do
        CohortEmailTriggerEvent.insert!(trigger_attributes.merge(column => value), record_timestamps: false)
      end
    end
    assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_triggers_active_fields") do
      CohortEmailTriggerEvent.insert!(trigger_attributes.merge(capture_seq: 0))
    end

    event = CohortEmailTriggerEvent.create!(trigger_attributes.merge(planned_revision: 1, planned_through_entry_key: "welcome"))
    assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_triggers_scrubbed_clean") do
      CohortEmailTriggerEvent.where(id: event.id).update_all(scrubbed: true)
    end
    event.update!(scrubbed: true, planned: true, recipient_user_id: nil, occurred_at: nil, capture_seq: nil,
      created_at: nil, planned_revision: nil, planned_through_entry_key: nil)
    { recipient_user_id: @actor.id, occurred_at: @now, capture_seq: 1, created_at: @now,
      planned: false, planned_revision: 1, planned_through_entry_key: "welcome" }.each do |column, value|
      assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_triggers_scrubbed_clean") do
        CohortEmailTriggerEvent.where(id: event.id).update_all(column => value)
      end
    end
    assert_equal trigger_attributes.values_at(:recipient_key, :source_key), event.reload.values_at(:recipient_key, :source_key)
  end

  test "occurrences require same-school revision and template links and protect the linked rows" do
    revision = CohortEmailScheduleRevision.create!(revision_attributes)
    template = create_template(@cohort)
    other_revision = CohortEmailScheduleRevision.create!(revision_attributes(@other_cohort))
    other_template = create_template(@other_cohort)
    occurrence = CohortEmailOccurrence.create!(occurrence_attributes.merge(schedule_revision: revision, template_version: template))
    assert_equal revision, occurrence.schedule_revision
    assert_equal template, occurrence.template_version
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_occurrences_revision_school") do
      occurrence.update_columns(schedule_revision_id: other_revision.id)
    end
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_occurrences_template_school") do
      occurrence.update_columns(template_version_id: other_template.id)
    end
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_occurrences_revision_school") { revision.delete }
    assert_db_error(ActiveRecord::InvalidForeignKey, "fk_cohort_email_occurrences_template_school") { template.delete }
  end

  test "occurrence identity distinguishes entries and trigger events and survives rescheduling" do
    first = CohortEmailOccurrence.create_or_find_intent!(**occurrence_attributes)
    revised = CohortEmailOccurrence.create_or_find_intent!(**occurrence_attributes.merge(activation_version: 2, scheduled_at: @now))
    another_entry = CohortEmailOccurrence.create_or_find_intent!(**occurrence_attributes.merge(sequence_entry_key: "reminder", occurrence_key: "entry:reminder"))
    triggered = occurrence_attributes.merge(source_kind: "event_trigger", source_key: "17", occurrence_key: "entry:welcome:trigger:17")
    first_trigger = CohortEmailOccurrence.create_or_find_intent!(**triggered)
    second_trigger = CohortEmailOccurrence.create_or_find_intent!(**triggered.merge(source_key: "18", occurrence_key: "entry:welcome:trigger:18"))

    assert_equal first.id, revised.id
    assert_equal 1, revised.activation_version
    assert_nil revised.scheduled_at
    assert_equal 4, [ first.id, another_entry.id, first_trigger.id, second_trigger.id ].uniq.size
    assert_equal 0, first.initial_fanout_last_enrollment_id
    assert_nil first.initial_fanout_completed_at
    assert_nil first.staff_fanout_completed_at

    first.update!(scheduled_at: @now, state: "completed")
    assert_equal first.id, CohortEmailOccurrence.create_or_find_intent!(**occurrence_attributes).id
    assert_db_error(ActiveRecord::RecordNotUnique, "idx_cohort_email_occurrences_identity") do
      CohortEmailOccurrence.insert!(occurrence_attributes)
    end
    assert_raises(ActiveRecord::ReadonlyAttributeError) { first.update!(sequence_entry_key: "reminder") }
    assert_raises(ActiveRecord::ReadonlyAttributeError) { first.update!(occurrence_key: "entry:reminder") }
  end

  test "occurrence checks reject unknown kinds and states and configured entries require a stable key" do
    %i[source_kind state].each do |column|
      assert_db_error(ActiveRecord::StatementInvalid, "chk_cohort_email_occurrences_#{column}") do
        CohortEmailOccurrence.insert!(occurrence_attributes.merge(column => "other"))
      end
    end
    assert_raises(ActiveRecord::RecordInvalid) do
      CohortEmailOccurrence.create!(occurrence_attributes.merge(sequence_entry_key: nil))
    end
  end

  private

  def create_cohort(slug)
    school = School.create!(slug: slug, name: slug, time_zone: "UTC")
    curriculum = Curriculum.create!(school_id: school.id, name: "History curriculum")
    Cohort.create!(school_id: school.id, curriculum: curriculum, name: "History cohort", start_date: Date.current)
  end

  def create_template(cohort)
    CohortEmailTemplateVersion.create!(school_id: cohort.school_id, template_key: "welcome", version: 1,
      name: "Welcome", subject: "Welcome", body: "Welcome to class")
  end

  def revision_attributes(cohort = @cohort)
    { school_id: cohort.school_id, cohort_id: cohort.id, revision: 1, draft_fingerprint: "a" * 64,
      activation_version: 1, approved_at: @now, approval_seq: 1, epoch_first_approval_seq: 1 }
  end

  def trigger_attributes
    { school_id: @cohort.school_id, cohort_id: @cohort.id, recipient_user_id: @actor.id,
      recipient_key: "v1:#{"a" * 64}", kind: "first_enrollment", source_key: "v1:#{"b" * 64}",
      occurred_at: @now, capture_seq: 1, created_at: @now }
  end

  def occurrence_attributes
    { school_id: @cohort.school_id, cohort_id: @cohort.id, template_key: "welcome", sequence_entry_key: "welcome",
      occurrence_key: "entry:welcome", source_kind: "fixed_schedule", source_key: "welcome", activation_version: 1, state: "planned" }
  end

  def assert_db_error(type, constraint, &block)
    error = assert_raises(type) { ApplicationRecord.transaction(requires_new: true, &block) }
    assert_equal constraint, error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end
end
