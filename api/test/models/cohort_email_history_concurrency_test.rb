require "test_helper"
require "minitest/mock"
require_relative "../support/row_lock_race_helpers"

class CohortEmailHistoryConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  setup do
    @threads = []
    @school = School.create!(slug: "email-history-race", name: "History Race School", time_zone: "UTC")
    @curriculum = Curriculum.create!(school_id: @school.id, name: "History race curriculum")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "History race cohort", start_date: Date.current)
  end

  teardown do
    finish_test_threads(@threads)
    if @cohort
      CohortEmailOccurrence.where(cohort_id: @cohort.id).delete_all
      CohortEmailScheduleRevision.where(cohort_id: @cohort.id).delete_all
      CohortEmailTriggerEvent.where(cohort_id: @cohort.id).delete_all
      @cohort.destroy!
    end
    delete_test_users(@recipient) if @recipient
    @curriculum&.destroy!
    if @school
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      @school.destroy!
    end
  end

  test "concurrent inserts cannot commit two active revisions for a cohort" do
    contender = nil
    first = CohortEmailScheduleRevision.transaction do
      revision = CohortEmailScheduleRevision.create!(revision_attributes(number: 1))
      contender = in_thread do
        CohortEmailScheduleRevision.create!(revision_attributes(number: 2))
      rescue ActiveRecord::RecordNotUnique => error
        error
      end
      wait_until_blocked_or_done(contender)
      assert contender.alive?, "the second insert must wait for the first revision to commit"
      revision
    end

    assert_instance_of ActiveRecord::RecordNotUnique, Timeout.timeout(30) { contender.value }
    assert_equal [ first.id ], CohortEmailScheduleRevision.active.where(cohort_id: @cohort.id).pluck(:id)
  end

  test "history committed after the deletion check prevents dependent cleanup" do
    workspace = Workspace.find_or_create_for_cohort!(@cohort)
    revision_id = nil
    check_before_concurrent_insert = lambda do
      revision_id = on_second_connection { CohortEmailScheduleRevision.create!(revision_attributes(number: 1)).id }
      false
    end

    Cohort.transaction do
      @cohort.stub(:deletion_history?, check_before_concurrent_insert) do
        assert_equal false, @cohort.destroy
      end
      assert @cohort.errors.of_kind?(:base, :retained_history)
      assert_equal workspace.id, @cohort.workspace.id
      assert_not_empty @cohort.channels
      assert Cohort.exists?(@cohort.id)
      assert CohortEmailScheduleRevision.exists?(revision_id)
    end
  end

  test "concurrent confirmations return the same occurrence and leave the losing transaction usable" do
    contender = nil
    first = @cohort.with_lock("FOR SHARE") do
      occurrence = CohortEmailOccurrence.create_or_find_intent!(**intent_attributes)
      contender = in_thread do
        Cohort.find(@cohort.id).with_lock("FOR SHARE") do
          existing = CohortEmailOccurrence.create_or_find_intent!(**intent_attributes.merge(activation_version: 2))
          [ existing.id, CohortEmails::OrderSequence.next_value ]
        end
      end
      wait_until_blocked_or_done(contender)
      assert contender.alive?, "the second writer must wait on the uncommitted occurrence"
      occurrence
    end

    second_id, next_value = Timeout.timeout(30) { contender.value }
    assert_equal first.id, second_id
    assert_operator next_value, :>, 0
    assert_equal [ [ first.id, 1 ] ], CohortEmailOccurrence.where(cohort_id: @cohort.id).pluck(:id, :activation_version)
  end

  test "concurrent trigger writers using different key generations preserve one enrollment event" do
    @recipient = User.create!(email: "trigger-race@example.test", clerk_id: "trigger-race")
    contender = nil
    first = @recipient.with_lock("FOR SHARE") do
      @cohort.with_lock("FOR SHARE") do
        result = insert_enrollment_trigger("v1")
        contender = in_thread do
          User.find(@recipient.id).with_lock("FOR SHARE") do
            Cohort.find(@cohort.id).with_lock("FOR SHARE") { insert_enrollment_trigger("v2") }
          end
        end
        wait_until_blocked_or_done(contender)
        assert contender.alive?, "the second capture must wait for the first trigger to commit"
        result.rows.sole.sole
      end
    end

    assert_empty Timeout.timeout(30) { contender.value }.rows
    assert_equal [ first ], CohortEmailTriggerEvent.pending.where(cohort_id: @cohort.id).pluck(:id)
  end

  test "shared capture transactions can sample strictly increasing values before either commits" do
    assert_raises(ArgumentError) { CohortEmails::OrderSequence.next_value }
    Cohort.cache do
      @cohort.with_lock("FOR SHARE") do
        first = CohortEmails::OrderSequence.next_value
        second = on_second_connection { Cohort.find(@cohort.id).with_lock("FOR SHARE") { CohortEmails::OrderSequence.next_value } }
        third = CohortEmails::OrderSequence.next_value
        assert_operator first, :<, second
        assert_operator second, :<, third
      end
    end
  end

  test "approval samples after an earlier capture releases the cohort fence" do
    approval = nil
    early_capture = @cohort.with_lock("FOR SHARE") do
      approval = in_thread do
        Cohort.find(@cohort.id).with_lock("FOR NO KEY UPDATE") { CohortEmails::OrderSequence.next_value }
      end
      wait_until_blocked_or_done(approval)
      assert approval.alive?, "approval waits for the earlier capture"
      CohortEmails::OrderSequence.next_value
    end

    approval_value = Timeout.timeout(30) { approval.value }
    later_capture = @cohort.with_lock("FOR SHARE") { CohortEmails::OrderSequence.next_value }
    assert_operator early_capture, :<, approval_value
    assert_operator approval_value, :<, later_capture
  end

  private

  def revision_attributes(number:)
    { school_id: @school.id, cohort_id: @cohort.id, revision: number, draft_fingerprint: "a" * 64,
      activation_version: 1, approved_at: Time.current, approval_seq: number, epoch_first_approval_seq: 1 }
  end

  def intent_attributes
    { school_id: @school.id, cohort_id: @cohort.id, template_key: "one_off", occurrence_key: "manual:request",
      source_kind: "manual", source_key: "request", activation_version: 1, state: "planned" }
  end

  def insert_enrollment_trigger(generation)
    CohortEmailTriggerEvent.insert({
      school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: @recipient.id, kind: "first_enrollment",
      recipient_key: "#{generation}:#{"a" * 64}", source_key: "#{generation}:#{"b" * 64}",
      occurred_at: Time.current, capture_seq: CohortEmails::OrderSequence.next_value
    })
  end
end
