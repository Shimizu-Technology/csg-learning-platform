require "test_helper"
require_relative "../support/cohort_deletion_history_fixtures"
require_relative "../../../scripts/qa/x6-actualize-demo-fixtures"

class DemoCohortCleanupTest < ActiveSupport::TestCase
  include CohortDeletionHistoryFixtures

  setup do
    @school = School.create!(slug: "demo-cleanup-school", name: "Demo Cleanup School", time_zone: "UTC")
    @curriculum = Curriculum.create!(school_id: @school.id, name: X6ActualizeDemo::CURRICULUM_NAME)
    @draft = create_demo_draft
  end

  %i[create_email_history create_skip_date].each do |create_history|
    test "demo reset preserves #{create_history.to_s.delete_prefix('create_').tr('_', ' ')}" do
      protected_draft = create_demo_draft
      history = public_send(create_history, protected_draft)

      _, stderr = capture_io do
        assert_equal 1, assert_raises(SystemExit) { cleanup }.status
      end

      assert_match(/cohort history.*fresh QA database/i, stderr)
      assert history.reload
      assert protected_draft.reload
      assert @draft.reload
      assert @curriculum.reload
    end
  end

  test "demo reset deletes a draft without history" do
    assert_difference [ "Cohort.count", "Curriculum.count" ], -1 do
      cleanup
    end
    assert_not Cohort.exists?(@draft.id)
  end

  private

  def create_demo_draft
    Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: X6ActualizeDemo::COHORT_NAME,
      start_date: Date.tomorrow, status: :upcoming)
  end

  def cleanup
    ApplicationRecord.transaction(requires_new: true) { X6ActualizeDemo.cleanup_existing! }
  end
end
