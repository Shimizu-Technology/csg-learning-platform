require "test_helper"

class CohortEmailTestSendConcurrencyTest < ActiveSupport::TestCase
  include NonTransactionalTestCleanup

  self.use_transactional_tests = false

  setup do
    @original_budgets = ENV["SCHOOL_SEND_BUDGETS"]
    @school = School.create!(slug: "test-send-race-#{SecureRandom.hex(4)}", name: "Test Send Race", time_zone: "America/Chicago")
    @now = Time.current
    ENV["SCHOOL_SEND_BUDGETS"] = { @school.slug => { email: 1 } }.to_json
  end

  teardown do
    ENV["SCHOOL_SEND_BUDGETS"] = @original_budgets
    if @school&.persisted?
      DeliveryCounter.where(key: [ "send:s#{@school.id}:email_test", "send:s#{@school.id}:email",
        "email_test:s#{@school.id}:u1", "email_test:s#{@school.id}:u2" ]).delete_all
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      School.where(id: @school.id).delete_all
    end
  end

  test "one concurrent test gets the last admin quota slot and the last budget slot" do
    quota = CohortEmails::TestSendQuota.new(school_id: @school.id, user_id: 1)
    2.times { assert_nil quota.reserve(now: @now) }

    assert_equal %i[allowed quota_exhausted], race(1, 1).sort
    assert_equal 0, quota.status(now: @now).fetch(:admin_remaining)
    assert_equal 1, SendBudget.usage(@school.id, now: @now).fetch("email")
  end

  test "one concurrent test gets the last budget slot when both admins have quota" do
    assert_equal %i[allowed exhausted], race(1, 2).sort
    assert_equal 1, SendBudget.usage(@school.id, now: @now).fetch("email")
  end

  private

  def race(*user_ids)
    ready = Queue.new
    start = Queue.new
    threads = user_ids.map do |user_id|
      Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          ready << true
          start.pop
          quota = CohortEmails::TestSendQuota.new(school_id: @school.id, user_id: user_id)
          quota.reserve(now: @now) ? :quota_exhausted : SendBudget.consume_test_email(@school, now: @now)
        end
      end
    end
    threads.size.times { assert ready.pop(timeout: 5), "Worker did not reach the race barrier" }
    threads.size.times { start << true }
    threads.map do |thread|
      assert thread.join(5), "Worker did not finish the reservation"
      thread.value
    end
  ensure
    finish_test_threads(threads)
  end
end
