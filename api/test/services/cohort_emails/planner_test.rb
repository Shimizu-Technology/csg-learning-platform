require "test_helper"
require "active_support/testing/constant_stubbing"
require_relative "../../support/row_lock_race_helpers"

module CohortEmails
  class PlannerTest < ActiveSupport::TestCase
    self.use_transactional_tests = false
    include NonTransactionalTestCleanup
    include RowLockRaceHelpers
    include ActiveSupport::Testing::ConstantStubbing

    setup do
      @threads, @users = [], []
      @env = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "RESEND_FROM_EMAIL")
      @now = Time.utc(2027, 3, 15, 10)
      @school = School.create!(slug: "planning-#{SecureRandom.hex(5)}", name: "Synthetic School", time_zone: "UTC")
      ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
      ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
      @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true },
        cohort_email_reply_to: "help@example.test")
      @curriculum = Curriculum.create!(school_id: @school.id, name: "Synthetic Curriculum")
      @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Synthetic Cohort", start_date: @now.to_date + 3)
      @template = CohortEmailTemplateVersion.create!(school: @school, template_key: "welcome", version: 1,
        name: "Welcome", subject: "Welcome", body: "Welcome to class")
      @old_ring = RecipientKey.new(JSON.generate(current: "old", keys: { old: "a" * 64 }))
      @ring = RecipientKey.new(JSON.generate(current: "new", keys: { old: "a" * 64, new: "b" * 64 }))
    end

    teardown do
      finish_test_threads(@threads)
      %w[ACTIVE_SCHOOL_SLUGS RESEND_FROM_EMAIL].each { |key| ENV[key] = @env[key] }
      if @school
        [ CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
          CohortEmailTriggerEvent, CohortEmailTemplateVersion, Enrollment, SchoolMembership, SchoolAuditEvent, SchoolSetting ].each do |model|
          model.where(school_id: @school.id).delete_all
        end
        DataDeletionRequest.where(user_id: @users.map(&:id)).delete_all
        delete_test_users(*@users)
        @extra_cohort&.destroy!
        @cohort&.destroy!
        @curriculum&.destroy!
        @school.destroy!
      end
    end

    test "capture commits with enrollment, dedupes restores and rotations, and never backfills a welcome" do
      old_user = learner
      old_enrollment = trigger = nil
      capture_locks(old_user) do |cohort, user|
        old_enrollment = enroll(user)
        trigger = record(old_enrollment, cohort, user, ring: @old_ring)
      end
      assert_match(/\Aold:[a-f0-9]{64}\z/, trigger.recipient_key)
      assert_equal @old_ring.source_key_for(school_id: @school.id, kind: "first_enrollment", raw_id: old_enrollment.id), trigger.source_key
      revision = approve([ event_entry ])
      assert_operator trigger.capture_seq, :<, revision.epoch_first_approval_seq

      rollback_user = learner
      capture_locks(rollback_user) do |cohort, user|
        record(enroll(user), cohort, user)
        raise ActiveRecord::Rollback
      end
      refute Enrollment.exists?(user_id: rollback_user.id, cohort_id: @cohort.id)
      refute triggers.exists?(recipient_user_id: rollback_user.id)

      old_enrollment.update_columns(status: Enrollment.statuses.fetch("dropped"))
      capture_locks(old_user) do |cohort, user|
        old_enrollment.reload.update!(status: :active)
        assert_equal trigger.id, record(old_enrollment, cohort, user).id
      end
      pending = learner
      capture_locks(pending) { |cohort, user| record(enroll(user), cohort, user) }
      assert_equal 2, triggers.count
      run_planner
      assert_equal [ pending.id ], deliveries.pluck(:recipient_user_id)

      @setting.update!(cohort_email_activation_version: @setting.cohort_email_activation_version + 1)
      between_epochs = learner
      capture_locks(between_epochs) { |cohort, user| record(enroll(user), cohort, user) }
      run_planner
      approve([ event_entry ])
      run_planner
      refute deliveries.exists?(recipient_user_id: between_epochs.id)
      assert_equal 1, deliveries.count
    end

    test "a scrubbed retired key still blocks the same named learner on rotation" do
      account = learner
      capture_locks(account) do |cohort, user|
        enrollment = enroll(user)
        trigger = record(enrollment, cohort, user, ring: @old_ring)
        trigger.update!(scrubbed: true, planned: true, recipient_user_id: nil, occurred_at: nil, capture_seq: nil, created_at: nil)
        assert_equal trigger.id, record(enrollment, cohort, user).id
      end
      assert_equal 1, triggers.count
    end

    test "sequence is sampled after waiting for the cohort approval fence" do
      account = learner
      worker = revision = nil
      @cohort.with_lock("FOR NO KEY UPDATE") do
        worker = in_thread do
          capture_locks(account) { |cohort, user| record(enroll(user), cohort, user) }
        end
        wait_until_blocked_or_done(worker)
        assert worker.alive?
        revision = approve([ event_entry ])
      end
      trigger = Timeout.timeout(30) { worker.value }
      assert_operator trigger.capture_seq, :>, revision.approval_seq
      run_planner
      assert_equal account.id, deliveries.sole.recipient_user_id
    end

    test "late visible lower enrollment id replays both occurrence pages on reapproval with overlapping planners" do
      entries = 25.times.map do |index|
        fixed_entry(format("entry-%02d", index), date: @now.to_date + (index < 20 ? 1 : -1), cutoff: @now.to_date + 2)
      end
      first_revision = approve(entries)
      slow, fast = [ learner, learner ]
      inserted, release = Queue.new, Queue.new
      worker = in_thread do
        capture_locks(slow) do |cohort, user|
          enrollment = enroll(user)
          inserted << enrollment.id
          release.pop
          record(enrollment, cohort, user)
        end
      end
      low_id = Timeout.timeout(30) { inserted.pop }
      fast_enrollment = enroll(fast, at: @now - 3.days)
      assert_operator fast_enrollment.id, :>, low_id
      assert run_planner.fetch(:backlog_remaining)
      assert_equal 20, occurrences.count
      run_planner
      assert_equal 25, occurrences.count
      assert_equal [ fast_enrollment.id ], occurrences.distinct.pluck(:initial_fanout_last_enrollment_id)
      refute deliveries.exists?(recipient_user_id: slow.id)
      release << true
      trigger = Timeout.timeout(30) { worker.value }

      workers = trigger.with_lock("FOR NO KEY UPDATE") do
        Array.new(2) do
          in_thread { run_planner }.tap do |planner|
            wait_until_blocked_or_done(planner)
            assert planner.alive?
          end
        end
      end
      workers.each { |planner| Timeout.timeout(30) { planner.value } }
      assert_equal [ false, first_revision.revision, "entry-19" ], trigger.reload.values_at(:planned, :planned_revision, :planned_through_entry_key)
      slow_scope = deliveries.where(recipient_user_id: slow.id)
      first_ids = slow_scope.ids
      assert_equal 20, first_ids.size

      second = approve(entries, previous: first_revision)
      run_planner
      assert_equal [ false, second.revision, "entry-19" ], trigger.reload.values_at(:planned, :planned_revision, :planned_through_entry_key)
      assert_equal first_ids.sort, slow_scope.ids.sort
      run_planner
      assert_equal [ true, second.revision, nil ], trigger.reload.values_at(:planned, :planned_revision, :planned_through_entry_key)
      assert_equal 25, slow_scope.count
      assert_equal 5, slow_scope.joins(:occurrence).where(cohort_email_occurrences: { anchor_date: @now.to_date - 1 }).count
      assert_equal 25, slow_scope.distinct.count(:occurrence_id)
    ensure
      release << true if release
    end

    test "skip, catch up and the exact school cutoff preserve frozen local timing" do
      day = @now.to_date
      @now = Time.utc(2027, 3, 15, 22)
      approve([ fixed_entry("catch-up", date: day - 1, cutoff: day), fixed_entry("skip", date: day - 1, cutoff: day, policy: "skip"),
        fixed_entry("too-far", date: day + 4, cutoff: day + 5), fixed_entry("future", date: day + 1, cutoff: day + 2) ])
      before = learner(zone: "Asia/Tokyo")
      capture_locks(before) { |cohort, user| record(enroll(user), cohort, user) }
      run_planner
      catch_up = deliveries.joins(:occurrence).find_by!(cohort_email_occurrences: { sequence_entry_key: "catch-up" })
      assert_equal [ "Asia/Tokyo", "2027-03-14" ], catch_up.dispatch_timing.values_at("send_zone", "local_target_date")
      assert_equal @now, catch_up.next_eligible_at
      timing = catch_up.dispatch_timing
      before.update!(time_zone: "UTC")
      @now = Time.utc(2027, 3, 16)
      equal, after = [ learner, learner ]
      capture_locks(equal) { |cohort, user| record(enroll(user), cohort, user) }
      @now += 1.second
      capture_locks(after) { |cohort, user| record(enroll(user), cohort, user) }
      run_planner
      refute deliveries.joins(:occurrence).exists?(cohort_email_occurrences: { sequence_entry_key: "skip" })
      refute deliveries.joins(:occurrence).exists?(recipient_user_id: [ equal.id, after.id ], cohort_email_occurrences: { sequence_entry_key: "catch-up" })
      refute occurrences.exists?(sequence_entry_key: "too-far")
      assert_equal timing, catch_up.reload.dispatch_timing
      @now += 2.days
      run_planner
      assert deliveries.joins(:occurrence).exists?(recipient_user_id: before.id, cohort_email_occurrences: { sequence_entry_key: "too-far" })
    end

    test "newly approved past dates catch up only for enrollments after that entry's approval" do
      day = @now.to_date
      first = approve([])
      historic = learner
      enroll(historic, at: @now - 2.days)
      staff = learner
      SchoolMembership.find_by!(school: @school, user: staff).update!(role: :admin)
      before = learner
      capture_locks(before) { |cohort, user| record(enroll(user), cohort, user) }

      skip = fixed_entry("new-skip", date: day - 1, cutoff: day + 1, policy: "skip")
      late = fixed_entry("new-catch-up", date: day - 1, cutoff: day + 1)
      [ skip, late ].each { |entry| entry.fetch(:rules).fetch("audience")["staff"] = true }
      approve([ skip, late ], previous: first, approved_at: @now)

      after = learner
      capture_locks(after) { |cohort, user| record(enroll(user), cohort, user) }
      run_planner
      assert_equal [ [ after.id, "new-catch-up" ] ],
        deliveries.joins(:occurrence).pluck(:recipient_user_id, "cohort_email_occurrences.sequence_entry_key")
    end

    test "a staged invitation does not consume dated catch-up or the welcome before eligibility changes" do
      day = @now.to_date
      approve([ event_entry, fixed_entry("before-start", date: day - 1, cutoff: day + 1, pending: true) ])
      waiting = learner(state: :pending)
      member = SchoolMembership.find_by!(school: @school, user: waiting)
      trigger = capture_locks(waiting) { |cohort, user| record(enroll(user), cohort, user) }

      refute run_planner.fetch(:backlog_remaining)
      refute trigger.reload.planned?
      assert_empty deliveries

      member.update_columns(updated_at: @now, invitation_sent_at: @now)
      refute run_planner.fetch(:backlog_remaining)
      assert_equal "before-start", deliveries.sole.occurrence.sequence_entry_key
      refute trigger.reload.planned?
      refute run_planner.fetch(:backlog_remaining)
      assert_equal 1, deliveries.count

      waiting.update!(clerk_id: "accepted-#{waiting.id}")
      member.update_columns(state: "active")
      run_planner
      assert trigger.reload.planned?
      assert_equal %w[before-start welcome],
        deliveries.joins(:occurrence).pluck("cohort_email_occurrences.sequence_entry_key").sort
    end

    test "sent and staged invitations do not exhaust the trigger page ahead of new eligible enrollments" do
      approve([ event_entry ])
      staged, sent = Array.new(2) { learner(state: :pending) }
      SchoolMembership.find_by!(school: @school, user: sent).update_columns(updated_at: @now, invitation_sent_at: @now)
      active = learner
      staged_trigger, sent_trigger, live_trigger = [ staged, sent, active ].map do |account|
        capture_locks(account) { |cohort, user| record(enroll(user), cohort, user) }
      end

      stub_const(Planner, :TRIGGERS, 1) do
        stub_const(Planner, :TRIGGER_PAGES, 1) do
          first = run_planner
          assert first.fetch(:backlog_remaining)
          assert_equal sent_trigger.id, first.fetch(:continuation).fetch(:triggers).fetch(:id)
          assert_empty deliveries

          second = run_planner(continuation: first.fetch(:continuation))
          refute second.fetch(:backlog_remaining)
          assert_nil second.fetch(:continuation)
        end
      end

      assert_equal active.id, deliveries.sole.recipient_user_id
      refute staged_trigger.reload.planned?
      refute sent_trigger.reload.planned?
      assert live_trigger.reload.planned?
    end

    test "both scans complete when the trigger scan needs more passes than the cohort scan" do
      approve([ event_entry ])
      @extra_cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Second cohort", start_date: @cohort.start_date)
      approve([], cohort: @extra_cohort)
      active_trigger = capture_for(learner)
      pending = Array.new(2) do
        account = learner(state: :pending)
        member = SchoolMembership.find_by!(school: @school, user: account)
        member.update_columns(updated_at: @now, invitation_sent_at: @now)
        capture_for(account)
      end

      stub_const(Planner, :COHORTS, 1) do
        stub_const(Planner, :TRIGGERS, 1) do
          stub_const(Planner, :TRIGGER_PAGES, 1) do
            first = run_planner
            second = run_planner(continuation: first.fetch(:continuation).deep_stringify_keys)
            third = run_planner(continuation: second.fetch(:continuation).deep_stringify_keys)
            assert first.fetch(:backlog_remaining)
            assert second.fetch(:backlog_remaining)
            refute third.fetch(:backlog_remaining)
            assert_nil third.fetch(:continuation)
          end
        end
      end

      assert active_trigger.reload.planned?
      pending.each { |trigger| refute trigger.reload.planned? }
      assert_equal 1, deliveries.count
    end

    test "contention before a page boundary requests another sweep after later triggers finish" do
      approve([ event_entry ])
      blocked, later = Array.new(2) { capture_for(learner) }
      interrupt_insert = lambda do |*, payload|
        if payload[:sql].start_with?('INSERT INTO "cohort_email_occurrences"')
          raise PlanningEntries::ConcurrentMaterialization
        end
      end

      stub_const(Planner, :TRIGGERS, 1) do
        stub_const(Planner, :TRIGGER_PAGES, 1) do
          first = ActiveSupport::Notifications.subscribed(interrupt_insert, "sql.active_record") { run_planner }
          assert first.fetch(:backlog_remaining)
          refute blocked.reload.planned?
          assert_empty occurrences
          assert_empty deliveries

          second = run_planner(continuation: first.fetch(:continuation))
          assert later.reload.planned?
          assert second.fetch(:backlog_remaining)
          assert_nil second.fetch(:continuation)

          third = run_planner
          refute third.fetch(:backlog_remaining)
          assert blocked.reload.planned?
          assert_equal 2, deliveries.count
        end
      end
    end

    test "a continuation from an old activation cannot skip newly approved fixed work" do
      approve([ event_entry ])
      accounts = Array.new(2) { learner }
      accounts.each { |account| capture_for(account) }

      stub_const(Planner, :TRIGGERS, 1) do
        stub_const(Planner, :TRIGGER_PAGES, 1) do
          first = run_planner
          assert first.fetch(:continuation).fetch(:fixed).fetch(:done)

          @setting.update!(cohort_email_activation_version: @setting.cohort_email_activation_version + 1)
          day = @now.to_date
          approve([ fixed_entry("fresh-date", date: day + 1, cutoff: day + 2) ], approved_at: @now)

          result = run_planner(continuation: first.fetch(:continuation).deep_stringify_keys)
          refute result.fetch(:backlog_remaining)
          assert_nil result.fetch(:continuation)
          planned = deliveries.joins(:occurrence).where(cohort_email_occurrences: { sequence_entry_key: "fresh-date" })
          assert_equal accounts.map(&:id).sort, planned.pluck(:recipient_user_id).sort
        end
      end
    end

    test "sent pending catch-up resumes after a full page and leaves active-only work available" do
      day = @now.to_date
      entries = 21.times.map { |index| fixed_entry("pre-start-#{index}", date: day - 1, cutoff: day + 1, pending: true) }
      approve([ *entries, event_entry ])
      account = learner(state: :pending)
      member = SchoolMembership.find_by!(school: @school, user: account)
      member.update_columns(updated_at: @now, invitation_sent_at: @now)
      trigger = capture_locks(account) { |cohort, user| record(enroll(user), cohort, user) }

      assert run_planner.fetch(:backlog_remaining)
      assert_equal 20, deliveries.count
      refute trigger.reload.planned?
      ids = deliveries.ids
      refute run_planner.fetch(:backlog_remaining)
      assert_equal 21, deliveries.count
      assert_empty ids - deliveries.ids
      refute trigger.reload.planned?

      account.update!(clerk_id: "accepted-#{account.id}")
      member.update_columns(state: "active")
      2.times { run_planner }
      assert trigger.reload.planned?
      assert_equal 22, deliveries.count
      assert_equal 1, deliveries.joins(:occurrence).where(cohort_email_occurrences: { sequence_entry_key: "welcome" }).count
    end

    test "an interrupted trigger page leaves neither occurrence effects nor an acknowledgment" do
      approve([ event_entry ])
      account = learner
      trigger = capture_locks(account) { |cohort, user| record(enroll(user), cohort, user) }
      abort_write = lambda do |*, payload|
        raise RuntimeError, "interrupt page" if payload[:sql].start_with?('INSERT INTO "cohort_email_recipient_deliveries"')
      end
      assert_raises(RuntimeError, "interrupt page") do
        ActiveSupport::Notifications.subscribed(abort_write, "sql.active_record") { run_planner }
      end
      assert_equal [ false, nil, nil ], trigger.reload.values_at(:planned, :planned_revision, :planned_through_entry_key)
      assert_empty occurrences
      assert_empty deliveries
      run_planner
      assert trigger.reload.planned?
      assert_equal account.id, deliveries.sole.recipient_user_id
    end

    test "initial fan-out advances at most two enrollment pages before yielding" do
      approve([ fixed_entry("bounded", date: @now.to_date + 1, cutoff: @now.to_date + 2) ])
      enrollments = Array.new(201) { enroll(learner) }
      recipient_queries = []
      record_queries = ->(*, payload) { recipient_queries << payload[:sql] if payload[:sql].include?("AS preview_membership_state") }
      ActiveSupport::Notifications.subscribed(record_queries, "sql.active_record") do
        assert run_planner.fetch(:backlog_remaining)
      end
      assert_equal 2, recipient_queries.size
      row = occurrences.sole
      assert_equal enrollments.fetch(199).id, row.initial_fanout_last_enrollment_id
      assert_nil row.initial_fanout_completed_at
      assert_equal 200, deliveries.count
      refute run_planner.fetch(:backlog_remaining)
      assert_equal @now, row.reload.initial_fanout_completed_at
      assert_equal 201, deliveries.count
    end

    test "fixed staff fan-out uses the school window and does not duplicate audience work" do
      staff = learner(zone: "Asia/Tokyo")
      SchoolMembership.find_by!(school: @school, user: staff).update!(role: :admin)
      entry = fixed_entry("staff", date: @now.to_date + 1, cutoff: @now.to_date + 2)
      entry.fetch(:rules).fetch("audience")["staff"] = true
      approve([ entry ])
      2.times { run_planner }
      assert_equal @now, occurrences.sole.staff_fanout_completed_at
      assert_equal staff.id, deliveries.sole.recipient_user_id
      assert_equal "UTC", deliveries.sole.dispatch_timing.fetch("send_zone")
    end

    test "only current sent invitations receive opted in required pre-start work" do
      opted_in = fixed_entry("pre-start", date: @now.to_date + 1, cutoff: @now.to_date + 4, pending: true)
      approve([ opted_in, fixed_entry("default-off", date: @now.to_date + 1, cutoff: @now.to_date + 2),
        fixed_entry("progress", date: @now.to_date + 1, cutoff: @now.to_date + 2, pending: true, progress: true) ])
      sent, staged, stale, expired, revoked = Array.new(5) { learner(state: :pending) }
      invitations = [ [ sent, @now, @now ], [ staged, @now, nil ], [ stale, @now, @now - 1.second ],
        [ expired, @now - User::INVITE_LINK_LIFETIME, @now - User::INVITE_LINK_LIFETIME ], [ revoked, @now, @now ] ]
      invitations.each do |account, updated, sent_at|
        member = SchoolMembership.find_by!(school: @school, user: account)
        member.update_columns(updated_at: updated, invitation_sent_at: sent_at)
        member.update!(state: :revoked) if account == revoked
        enroll(account)
      end
      excluded = learner
      enroll(excluded)
      DataDeletionRequest.create!(user: excluded, status: :pending)
      run_planner
      delivery = deliveries.sole
      assert_equal sent.id, delivery.recipient_user_id
      assert_equal "pre-start", delivery.occurrence.sequence_entry_key
      assert_equal Time.utc(2027, 3, 18), delivery.resolved_cutoff_at
    end

    private

    def learner(state: :active, zone: "UTC")
      token = SecureRandom.hex(6)
      clerk_id = state == :pending ? "pending_#{token}" : "learner-#{token}"
      User.create!(email: "learner-#{token}@example.test", clerk_id:, first_name: "Learner", role: :student, time_zone: zone).tap do |account|
        @users << account
        SchoolMembership.create!(school: @school, user: account, role: :student, state:)
      end
    end

    def capture_locks(account)
      Enrollment.transaction do
        user = User.lock("FOR UPDATE").find(account.id)
        cohort = Cohort.lock("FOR SHARE").find(@cohort.id)
        yield cohort, user
      end
    end

    def capture_for(account)
      capture_locks(account) { |cohort, user| record(enroll(user), cohort, user) }
    end

    def enroll(user, at: @now)
      Enrollment.create!(school_id: @school.id, user:, cohort: @cohort, status: :active, enrolled_at: at)
    end

    def record(enrollment, cohort, user, ring: @ring)
      TriggerRecorder.record_first_enrollment!(enrollment:, cohort:, user:, key_ring: ring, clock: -> { @now })
    end

    def run_planner(continuation: nil)
      Planner.new(clock: -> { @now }, key_ring: @ring, monotonic: -> { 0 }).call(school_id: @school.id, continuation:)
    end

    def approve(entries, previous: nil, approved_at: @now - 3.days, cohort: @cohort)
      cohort.with_lock("FOR NO KEY UPDATE") do
        prior = CohortEmailScheduleRevision.active.find_by(cohort:)
        prior&.update!(superseded_at: @now)
        sequence = OrderSequence.next_value
        through = previous&.schedule_snapshot&.fetch("entries")&.index_by { |entry| entry.fetch("sequence_entry_key") } || {}
        entries = entries.map do |entry|
          first_approved_seq = through.dig(entry.fetch(:sequence_entry_key), "first_approved_seq") || sequence
          entry.merge(first_approved_seq:)
        end
        revision = CohortEmailScheduleRevision.create!(school: @school, cohort:, revision: (prior&.revision || 0) + 1,
          activation_version: @setting.cohort_email_activation_version, approval_seq: sequence,
          epoch_first_approval_seq: previous&.epoch_first_approval_seq || sequence, approved_at:,
          draft_fingerprint: "synthetic", schedule_snapshot: { entries: })
        ScheduleReconciler.new(revision, actor: nil).call if previous
        revision
      end
    end

    def event_entry
      entry("welcome", rules: @template.rules.merge("trigger" => { "kind" => "first_enrollment" }))
    end

    def fixed_entry(key, date:, cutoff:, policy: "catch_up", pending: false, progress: false)
      audience = { "students" => true, "staff" => false, "include_pending_students" => pending }
      audience["progress_filter"] = "started" if progress
      rules = @template.rules.merge("trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 },
        "late_joiner_policy" => policy, "recipient_local_send_window" => true, "audience" => audience, "category" => "required_logistics")
      entry(key, rules:).merge(target_date: date.iso8601, cutoff_date: cutoff.iso8601)
    end

    def entry(key, rules:)
      { sequence_entry_key: key, template_key: @template.template_key, template_version_id: @template.id, rules:,
        school_time_zone: "UTC", send_window: WindowCalculator::DEFAULT, material_digest: key }
    end

    def triggers = CohortEmailTriggerEvent.where(cohort: @cohort)
    def occurrences = CohortEmailOccurrence.where(cohort: @cohort)
    def deliveries = CohortEmailRecipientDelivery.where(school: @school)
  end
end
