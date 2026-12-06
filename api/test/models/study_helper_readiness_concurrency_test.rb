require "test_helper"

class StudyHelperReadinessConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  setup do
    @threads = []
    @school = School.create!(slug: "sh-readiness-race-#{SecureRandom.hex(4)}", name: "Readiness Race", time_zone: "Pacific/Guam")
    @learner = User.create!(clerk_id: "shr_race_#{SecureRandom.hex(4)}", email: "shr-race-#{SecureRandom.hex(4)}@example.test", role: :student)
    @staff = 2.times.map do |i|
      User.create!(clerk_id: "shr_race_staff_#{i}_#{SecureRandom.hex(3)}", email: "shr-race-staff-#{i}-#{SecureRandom.hex(3)}@example.test", role: :instructor)
    end
  end

  teardown do
    finish_test_threads(@threads)
    if @school
      AiAuditEvent.where(school_id: @school.id).delete_all
      StudyHelperReadiness.where(school_id: @school.id).delete_all
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      @school.destroy!
    end
    [ @learner, *@staff ].compact.each(&:destroy!)
  end

  test "two staff writing at once run one after the other" do
    barrier = Queue.new
    results = Queue.new
    writes = [
      { status: "adult", family_notified_on: nil },
      { status: "minor_family_notified", family_notified_on: Date.new(2026, 12, 1) }
    ]
    writes.each_with_index do |write, i|
      @threads << Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          barrier.pop
          StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, actor: @staff[i], **write)
          results << :ok
        rescue StandardError => e
          results << e
        end
      end
    end
    2.times { barrier << true }
    outcomes = 2.times.map { results.pop }

    assert_equal [ :ok, :ok ], outcomes
    assert_equal 1, StudyHelperReadiness.where(school_id: @school.id, user_id: @learner.id).count

    audits = AiAuditEvent.where(school_id: @school.id, event_type: "readiness_set").order(:id).map(&:payload_meta)
    assert_equal 2, audits.size
    assert_nil audits.first["previous_status"]
    assert_equal audits.first["status"], audits.second["previous_status"]
    assert_equal audits.second["status"], StudyHelperReadiness.find_by!(school_id: @school.id, user_id: @learner.id).status
  end

  test "a set and a clear at once leave a consistent row and audit trail" do
    StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "adult", family_notified_on: nil, actor: @staff[0])
    barrier = Queue.new
    results = Queue.new
    @threads << Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        barrier.pop
        StudyHelperReadiness.clear!(school_id: @school.id, user_id: @learner.id, actor: @staff[0])
        results << :ok
      rescue StandardError => e
        results << e
      end
    end
    @threads << Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        barrier.pop
        StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "minor_family_notified",
          family_notified_on: Date.new(2026, 12, 1), actor: @staff[1])
        results << :ok
      rescue StandardError => e
        results << e
      end
    end
    2.times { barrier << true }
    assert_equal [ :ok, :ok ], 2.times.map { results.pop }

    events = AiAuditEvent.where(school_id: @school.id).order(:id).pluck(:event_type)
    row = StudyHelperReadiness.find_by(school_id: @school.id, user_id: @learner.id)
    if events.last == "readiness_cleared"
      assert_nil row
    else
      assert_equal "minor_family_notified", row.status
    end
  end
end
