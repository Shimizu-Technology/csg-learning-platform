require "test_helper"
require_relative "../support/row_lock_race_helpers"

class CohortEmailDispatchControlConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  setup do
    @threads = []
    @school = School.create!(slug: "control-race-school", name: "Control Race School", time_zone: "UTC")
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Control race curriculum")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Control race cohort", start_date: Date.current)
  end

  teardown do
    finish_test_threads(@threads)
    @cohort&.destroy!
    @curriculum&.destroy!
    if @school
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      @school.destroy!
    end
  end

  test "overlapping first-control requests wait on the cohort and reuse one committed row" do
    cohort_id = @cohort.id
    controls = CohortEmailDispatchControl.where(school_id: @school.id, cohort_id: cohort_id)
    second = nil
    first_id = @cohort.with_lock("FOR NO KEY UPDATE") do
      second = in_thread do
        CohortEmailDispatchControl.find_or_create_for_cohort!(Cohort.find(cohort_id)).id
      end
      wait_until_blocked_or_done(second)
      assert second.alive?, "the second request must wait for the cohort lock before inserting"
      assert_empty controls
      CohortEmailDispatchControl.find_or_create_for_cohort!(@cohort).id
    end

    assert_equal first_id, Timeout.timeout(30) { second.value }
    assert_equal [ first_id ], controls.pluck(:id)
  end
end
