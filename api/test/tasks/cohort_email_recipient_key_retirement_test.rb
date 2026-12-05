require "test_helper"
require "rake"

class CohortEmailRecipientKeyRetirementTest < ActiveSupport::TestCase
  TASK = "cohort_emails:recipient_keys:check_retirement"

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?(TASK)
    @school = School.create!(slug: "retirement-test", name: "Retirement Test", time_zone: "UTC")
    curriculum = Curriculum.create!(school_id: @school.id, name: "Retirement curriculum")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: curriculum, name: "Retirement cohort", start_date: Date.current)
  end

  test "a scrubbed delivery blocks removal until no exact generation prefix remains" do
    occurrence = CohortEmailOccurrence.create!(school: @school, cohort: @cohort, template_key: "welcome",
      occurrence_key: "welcome", source_kind: "manual", source_key: "request", activation_version: 1, state: "active")
    delivery = CohortEmailRecipientDelivery.create!(school: @school, occurrence: occurrence,
      recipient_key: opaque_key("old_1"), state: "cancelled")
    delivery.update_columns(scrubbed: true, created_at: nil, updated_at: nil)
    CohortEmailRecipientDelivery.create!(school: @school, occurrence: occurrence,
      recipient_key: opaque_key("oldX1"), state: "cancelled")
    CohortEmailRecipientDelivery.create!(school: @school, occurrence: occurrence,
      recipient_key: opaque_key("old_10"), state: "cancelled")

    assert_no_difference("CohortEmailRecipientDelivery.count") { assert_refused("old_1") }
    assert delivery.reload.scrubbed?
    delivery.delete
    assert_clear("old_1")
  end

  test "the trigger recipient and source keys independently block removal" do
    [ :recipient_key, :source_key ].each do |key_column|
      attributes = { recipient_key: opaque_key("new"), source_key: opaque_key("new") }
      trigger = CohortEmailTriggerEvent.insert!(attributes.merge(key_column => opaque_key("old"),
        school_id: @school.id, cohort_id: @cohort.id, kind: "first_enrollment", planned: true, scrubbed: true),
        record_timestamps: false)

      assert_no_difference("CohortEmailTriggerEvent.count") { assert_refused("old") }
      CohortEmailTriggerEvent.delete(trigger.rows.sole.sole)
      assert_clear("old")
    end
  end

  test "an invalid generation fails without echoing the argument" do
    error = nil
    stdout, stderr = capture_io do
      error = assert_raises(SystemExit) { invoke_task("invalid:argument") }
    end

    assert_equal 1, error.status
    assert_empty stdout
    assert_match(/Supply a recipient key generation/, stderr)
    refute_includes stderr, "invalid:argument"
  end

  private

  def opaque_key(generation)
    "#{generation}:#{"ab" * 32}"
  end

  def invoke_task(generation)
    task = Rake::Task[TASK]
    task.reenable
    task.invoke(generation)
  end

  def assert_refused(generation)
    error = nil
    stdout, stderr = capture_io do
      error = assert_raises(SystemExit) { invoke_task(generation) }
    end

    assert_equal 1, error.status
    assert_empty stdout
    assert_equal "Generation #{generation}, history tables with references: 1.\n", stderr
  end

  def assert_clear(generation)
    stdout, stderr = capture_io { invoke_task(generation) }

    assert_equal "Generation #{generation}, history tables with references: 0.\n", stdout
    assert_empty stderr
  end
end
