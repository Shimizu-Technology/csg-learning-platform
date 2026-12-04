require "test_helper"
require_relative "../support/non_transactional_test_cleanup"

class CohortSetupSessionDraftConcurrencyTest < ActiveSupport::TestCase
  include NonTransactionalTestCleanup
  self.use_transactional_tests = false

  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @school = School.create!(slug: "draft-session-race", name: "Schedule Race School", time_zone: "Australia/Brisbane")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug

    @hosts = %w[first second].map do |label|
      user = User.create!(email: "draft-race-#{label}@example.test", clerk_id: "draft-session-race-#{label}", role: :admin)
      @school.school_memberships.create!(user: user, role: :admin, state: :active)
      user
    end
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Race curriculum")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Race cohort",
      start_date: Date.current, class_setup_snapshot: { "time_zone" => @school.time_zone })
    start = 2.days.from_now.change(usec: 0)
    @draft = @cohort.cohort_setup_session_drafts.create!(school: @school, created_by: @hosts.first,
      event_kind: "live_class", title: "Concurrent class", recurrence: "once", starts_at: start, ends_at: start + 1.hour)
  end

  teardown do
    finish_test_threads(@workers)
    @cohort&.destroy!
    @curriculum&.destroy!
    SchoolAuditEvent.where(school_id: @school.id).delete_all
    SchoolMembership.where(school_id: @school.id).delete_all
    @school.reload.destroy!
    delete_test_users(*@hosts)
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
  end

  test "activation locks the host before the draft" do
    host = @hosts.first
    context = SchoolContext.for_school(host, @school.id)
    locked_tables = []
    record_lock = ->(*args) do
      sql = args.last.fetch(:sql)
      if (lock = sql.match(/FROM "(users|cohort_setup_session_drafts)".*FOR (?:NO KEY )?UPDATE/))
        locked_tables << lock[1]
      end
    end

    ActiveSupport::Notifications.subscribed(record_lock, "sql.active_record") do
      @draft.activate!(host: host, context: context, verified: true, meeting_url: "https://meet.example.test/activation")
    end

    assert_equal %w[users cohort_setup_session_drafts], locked_tables
  end

  test "concurrent activations by two hosts both resolve to the same event" do
    ready = Queue.new
    start = Queue.new
    @workers = @hosts.map do |host|
      Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          context = SchoolContext.for_school(host, @school.id)
          draft = CohortSetupSessionDraft.find(@draft.id)
          ready << true
          raise "Activation barrier timed out" unless start.pop(timeout: 10)

          draft.activate!(host: host, context: context, verified: true, meeting_url: "https://meet.example.test/#{host.id}").id
        end
      end
    end
    2.times { assert ready.pop(timeout: 10) }
    2.times { start << true }

    ids = @workers.map do |worker|
      assert worker.join(15), "Activation did not finish"
      worker.value
    end
    event = @cohort.office_hours.sole
    assert_equal [ event.id, event.id ], ids
    assert_equal event.id, @draft.reload.activated_event_id
    assert_equal "https://meet.example.test/#{event.created_by_id}", event.meeting_url
  end
end
