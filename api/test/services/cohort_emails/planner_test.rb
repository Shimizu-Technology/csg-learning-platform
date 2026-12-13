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

      results = stub_const(Planner, :LOCK_TIMEOUT, "30s") do
        workers = trigger.with_lock("FOR NO KEY UPDATE") do
          Array.new(2) do
            in_thread { run_planner }.tap do |planner|
              wait_until_blocked_or_done(planner)
              assert planner.alive?
            end
          end.tap { |planners| planners.each { |planner| assert planner.alive? } }
        end
        workers.map { |planner| Timeout.timeout(30) { planner.value } }
      end
      assert results.all? { |result| result.fetch(:backlog_remaining) }
      assert_equal [ 0, 20 ], results.map { |result| result.fetch(:planned) }.sort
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

    test "preapproval and switch-on staged enrollments receive ordinary pre-start mail once invited before send" do
      preapproval = learner(state: :pending)
      preapproval_member = SchoolMembership.find_by!(school: @school, user: preapproval)
      preapproval_member.update_columns(updated_at: @now - 2.days, invitation_sent_at: nil)
      capture_for(preapproval)

      existing_no_trigger = learner(state: :pending)
      existing_member = SchoolMembership.find_by!(school: @school, user: existing_no_trigger)
      existing_member.update_columns(updated_at: @now - 2.days, invitation_sent_at: nil)
      enroll(existing_no_trigger, at: @now - 2.days)

      preapproval_accept = learner(state: :pending)
      accept_member = SchoolMembership.find_by!(school: @school, user: preapproval_accept)
      accept_member.update_columns(updated_at: @now - 2.days, invitation_sent_at: nil)
      capture_for(preapproval_accept)

      pre_start = fixed_entry("pre-start-ordinary", date: @now.to_date + 1, cutoff: @now.to_date + 4, pending: true)
      default_off = fixed_entry("ordinary-active-only", date: @now.to_date + 1, cutoff: @now.to_date + 2, pending: false)
      past_catchup = fixed_entry("past-catchup", date: @now.to_date - 1, cutoff: @now.to_date + 2, policy: "catch_up", pending: false)
      approve([ event_entry, pre_start, default_off, past_catchup ], approved_at: @now)

      result = run_planner
      refute result.fetch(:backlog_remaining)
      assert_empty deliveries
      assert occurrences.where(sequence_entry_key: %w[pre-start-ordinary ordinary-active-only]).all?(&:initial_fanout_completed_at)

      # School sends invitations and one learner accepts before the ordinary future send.
      @now += 2.hours
      preapproval_member.update_columns(updated_at: @now - 1.minute, invitation_sent_at: @now)
      existing_member.update_columns(updated_at: @now - 1.minute, invitation_sent_at: @now)
      preapproval_accept.update!(clerk_id: "accepted-#{preapproval_accept.id}")
      SchoolAuditLedger.redeeming(preapproval_accept) { accept_member.update!(state: :active) }

      result = run_planner
      refute result.fetch(:backlog_remaining)
      planned_by_entry = deliveries.includes(:occurrence).group_by { |d| d.occurrence.sequence_entry_key }
        .transform_values { |rows| rows.map(&:recipient_user_id).sort }

      assert_equal [ preapproval.id, existing_no_trigger.id, preapproval_accept.id ].sort, planned_by_entry["pre-start-ordinary"]
      assert_equal [ preapproval_accept.id ], planned_by_entry["ordinary-active-only"]
      # Approval fences still block old welcomes and past-nominal catch-up for preapproval / pre-switch learners.
      assert_nil planned_by_entry["welcome"]
      assert_nil planned_by_entry["past-catchup"]

      # Repeated planning does not duplicate or livelock.
      refute run_planner.fetch(:backlog_remaining)
      assert_equal 4, deliveries.count
    end

    test "pending first-enrollment welcome starts its first_eligible_day window at acceptance without re-dating active learners or preference edits" do
      approve([ event_entry ], approved_at: @now - 1.day)

      pending_user = learner(state: :pending)
      pending_member = SchoolMembership.find_by!(school: @school, user: pending_user)
      pending_member.update_columns(updated_at: @now, invitation_sent_at: @now)
      active_user = learner(state: :active)
      active_member = SchoolMembership.find_by!(school: @school, user: active_user)

      pending_trigger = active_trigger = nil
      travel_to(@now) do
        pending_trigger = capture_for(pending_user)
        active_trigger = capture_for(active_user)
      end

      # On Monday, pending user cannot receive welcome; trigger stays pending.
      travel_to(@now) { run_planner }
      assert_equal [ active_user.id ], deliveries.pluck(:recipient_user_id)
      refute pending_trigger.reload.planned?

      # Next day (Tuesday, past Monday midnight), pending user accepts invitation.
      tuesday = @now + 1.day
      travel_to(tuesday) do
        pending_user.update!(clerk_id: "accepted-#{pending_user.id}")
        SchoolAuditLedger.redeeming(pending_user) { pending_member.update!(state: :active) }
        @now = tuesday
        run_planner
      end

      assert pending_trigger.reload.planned?
      welcome = deliveries.find_by!(recipient_user_id: pending_user.id)
      assert_equal "entry:welcome:trigger:#{pending_trigger.id}", welcome.occurrence.occurrence_key
      assert_equal Time.utc(2027, 3, 16, 10), welcome.next_eligible_at
      assert_equal Time.utc(2027, 3, 17, 0), welcome.resolved_cutoff_at

      # Repeated planning inserts at most one delivery.
      travel_to(tuesday + 1.hour) do
        @now = tuesday + 1.hour
        run_planner
      end
      assert_equal 1, deliveries.where(recipient_user_id: pending_user.id).count

      # Already-active learner whose trigger was missed past Monday midnight is NOT re-dated to Tuesday.
      missed_active = learner(state: :active)
      missed_trigger = nil
      travel_to(Time.utc(2027, 3, 15, 10)) do
        @now = Time.utc(2027, 3, 15, 10)
        missed_trigger = capture_for(missed_active)
      end
      travel_to(tuesday) do
        @now = tuesday
        run_planner
      end
      assert missed_trigger.reload.planned?
      refute deliveries.exists?(recipient_user_id: missed_active.id)

      # Later membership preference edit after Tuesday midnight does NOT reset acceptance clock.
      late_pref_user = learner(state: :pending)
      late_pref_member = SchoolMembership.find_by!(school: @school, user: late_pref_user)
      late_pref_member.update_columns(updated_at: Time.utc(2027, 3, 15, 10), invitation_sent_at: Time.utc(2027, 3, 15, 10))
      late_pref_trigger = nil
      travel_to(Time.utc(2027, 3, 15, 10)) do
        @now = Time.utc(2027, 3, 15, 10)
        late_pref_trigger = capture_for(late_pref_user)
      end
      travel_to(tuesday) do
        late_pref_user.update!(clerk_id: "accepted-#{late_pref_user.id}")
        SchoolAuditLedger.redeeming(late_pref_user) { late_pref_member.update!(state: :active) }
      end
      wednesday = tuesday + 1.day
      travel_to(wednesday) do
        late_pref_member.update!(optional_cohort_email_enabled: false)
        @now = wednesday
        run_planner
      end
      assert late_pref_trigger.reload.planned?
      refute deliveries.exists?(recipient_user_id: late_pref_user.id)
    end

    test "revisit advances past a full zero-insert page to reach a later eligible ordinary dated recipient" do
      pre_start = fixed_entry("pre-start-paged", date: @now.to_date + 1, cutoff: @now.to_date + 4, policy: "skip", pending: true)
      approve([ pre_start ], approved_at: @now)

      # Two permanently ineligible redeemed learners ahead of an eligible staged learner:
      # 1) retired/scrubbed HMAC delivery (recipient_user_id is nil, recipient_key uses old ring)
      # 2) enrolled after nominal on a skip entry
      scrubbed_user = learner(state: :pending)
      scrubbed_user.update!(clerk_id: "accepted-#{scrubbed_user.id}")
      scrubbed_member = SchoolMembership.find_by!(school: @school, user: scrubbed_user)
      SchoolAuditLedger.redeeming(scrubbed_user) { scrubbed_member.update!(state: :active) }
      enroll(scrubbed_user, at: @now - 2.days)

      late_skip_user = learner(state: :pending)
      late_skip_user.update!(clerk_id: "accepted-#{late_skip_user.id}")
      late_skip_member = SchoolMembership.find_by!(school: @school, user: late_skip_user)
      SchoolAuditLedger.redeeming(late_skip_user) { late_skip_member.update!(state: :active) }
      enroll(late_skip_user, at: @now + 2.days)

      eligible = learner(state: :pending)
      eligible_member = SchoolMembership.find_by!(school: @school, user: eligible)
      eligible_member.update_columns(updated_at: @now - 2.days, invitation_sent_at: nil)
      enroll(eligible, at: @now - 2.days)

      refute Planner.new(clock: -> { @now }, key_ring: @old_ring, monotonic: -> { 0 }).call(school_id: @school.id).fetch(:backlog_remaining)
      occurrence = occurrences.sole
      assert occurrence.initial_fanout_completed_at
      # Scrub scrubbed_user's retired-key delivery so SQL recipient_user_id exclusion cannot hide it.
      deliveries.find_by!(recipient_user_id: scrubbed_user.id).update_columns(
        recipient_user_id: nil, scrubbed: true, state: "accepted", dispatch_timing: {},
        next_eligible_at: nil, resolved_cutoff_at: nil, created_at: nil, updated_at: nil
      )

      @now += 2.hours
      eligible_member.update_columns(updated_at: @now - 1.minute, invitation_sent_at: @now)

      stub_const(Planner, :ENROLLMENTS, 2) do
        stub_const(Planner, :ENROLLMENT_PAGES, 1) do
          passes = drain_planner
          assert_operator passes.size, :>=, 2
          refute passes.last.fetch(:backlog_remaining)
          assert_nil passes.last.fetch(:continuation)
        end
      end

      assert deliveries.exists?(occurrence_id: occurrence.id, recipient_user_id: eligible.id)
      refute deliveries.exists?(occurrence_id: occurrence.id, recipient_user_id: late_skip_user.id)
      assert_equal 2, deliveries.where(occurrence_id: occurrence.id).count
    end

    test "revisit advances across multiple pages of completed occurrences" do
      entries = 3.times.map do |index|
        fixed_entry(format("pre-start-%02d", index), date: @now.to_date + 1, cutoff: @now.to_date + 4, pending: true)
      end
      approve(entries, approved_at: @now)

      staged = learner(state: :pending)
      staged_member = SchoolMembership.find_by!(school: @school, user: staged)
      staged_member.update_columns(updated_at: @now - 2.days, invitation_sent_at: nil)
      enroll(staged, at: @now - 2.days)

      drain_planner
      assert_equal 3, occurrences.where.not(initial_fanout_completed_at: nil).count
      assert_empty deliveries

      @now += 2.hours
      staged_member.update_columns(updated_at: @now - 1.minute, invitation_sent_at: @now)

      stub_const(Planner, :ENTRIES, 2) do
        passes = drain_planner
        assert_operator passes.size, :>=, 2
        refute passes.last.fetch(:backlog_remaining)
        assert_nil passes.last.fetch(:continuation)
      end

      assert_equal %w[pre-start-00 pre-start-01 pre-start-02],
        deliveries.joins(:occurrence).where(recipient_user_id: staged.id)
          .pluck("cohort_email_occurrences.sequence_entry_key").sort
    end

    test "revisit plans an enrollment restored between initial fanout pages" do
      restored = learner
      capture_for(restored)
      enrollment = Enrollment.find_by!(cohort: @cohort, user: restored)
      enrollment.update_columns(status: Enrollment.statuses.fetch("dropped"))
      later = learner
      enroll(later, at: @now - 1.day)
      entry = fixed_entry("prework", date: @now.to_date + 1, cutoff: @now.to_date + 3, policy: "skip")
      approve([ entry, event_entry ], approved_at: @now)

      stub_const(Planner, :ENROLLMENTS, 1) do
        stub_const(Planner, :ENROLLMENT_PAGES, 1) do
          assert run_planner.fetch(:backlog_remaining)
          assert_equal enrollment.id, occurrences.sole.initial_fanout_last_enrollment_id
          refute occurrences.sole.initial_fanout_completed_at

          travel_to(@now + 1.hour) { enrollment.update!(status: :active) }
          @now += 2.hours
          drain_planner
        end
      end

      assert_equal [ restored.id, later.id ].sort, deliveries.pluck(:recipient_user_id).sort
      assert_equal "prework", occurrences.sole.sequence_entry_key
    end

    test "a learner already active at capture does not get a fresh welcome after reinvitation" do
      approve([ event_entry ], approved_at: @now - 1.day)
      account = learner
      membership = SchoolMembership.find_by!(school: @school, user: account)
      travel_to(@now) { capture_for(account) }
      trigger = triggers.sole
      travel_to(@now + 1.hour) { membership.update!(state: :revoked) }
      travel_to(@now + 2.hours) { membership.update!(state: :pending) }
      @now += 1.day
      travel_to(@now) do
        SchoolAuditLedger.redeeming(account) { membership.update!(state: :active) }
        run_planner
      end

      assert trigger.reload.planned?
      assert_empty deliveries
    end

    test "a contended school lock defers planning and the next sweep can retry" do
      approve([ event_entry ])
      account = learner
      trigger = capture_for(account)
      result = @school.with_lock("FOR NO KEY UPDATE") do
        worker = in_thread { run_planner }
        Timeout.timeout(2) { worker.value }
      end

      assert result.fetch(:backlog_remaining)
      refute trigger.reload.planned?
      assert_empty deliveries
      drain_planner
      assert trigger.reload.planned?
      assert_equal account.id, deliveries.sole.recipient_user_id
    end

    test "revisit scope skips unrelated historical active accounts" do
      pre_start = fixed_entry("pre-start-skip", date: @now.to_date + 1, cutoff: @now.to_date + 4, policy: "skip", pending: true)
      approve([ pre_start ], approved_at: @now)

      # Historical active accounts created directly as active that are ineligible on this skip entry.
      historical = Array.new(3) { enroll(learner(state: :active), at: @now + 2.days) }

      staged = learner(state: :pending)
      staged_member = SchoolMembership.find_by!(school: @school, user: staged)
      staged_member.update_columns(updated_at: @now - 2.days, invitation_sent_at: nil)
      enroll(staged, at: @now - 2.days)

      refute run_planner.fetch(:backlog_remaining)
      fanout_started = occurrences.sole.created_at
      historical.each { |enrollment| enrollment.update_columns(updated_at: fanout_started - 1.day) }
      assert_empty deliveries

      @now += 2.hours
      staged_member.update_columns(updated_at: @now - 1.minute, invitation_sent_at: @now)

      # Even with a 1-row budget, unrelated historical active accounts are excluded by the scope
      # so the eligible learner is reached in a single pass.
      stub_const(Planner, :ENROLLMENTS, 1) do
        stub_const(Planner, :ENROLLMENT_PAGES, 1) do
          result = run_planner
          refute result.fetch(:backlog_remaining)
          assert_nil result.fetch(:continuation)
        end
      end

      assert_equal [ staged.id ], deliveries.pluck(:recipient_user_id)
      # Subsequent pass finds zero revisit work.
      refute run_planner.fetch(:backlog_remaining)
    end

    test "revisit continuation round-trips JSON, does not reopen finished scans, and fences activation version" do
      entries = 2.times.map do |index|
        fixed_entry(format("pre-start-%02d", index), date: @now.to_date + 1, cutoff: @now.to_date + 4, pending: true)
      end
      approve([ *entries, event_entry ], approved_at: @now)

      staged = learner(state: :pending)
      staged_member = SchoolMembership.find_by!(school: @school, user: staged)
      staged_member.update_columns(updated_at: @now - 2.days, invitation_sent_at: nil)
      enroll(staged, at: @now - 2.days)

      staged_two = learner(state: :pending)
      staged_two_member = SchoolMembership.find_by!(school: @school, user: staged_two)
      staged_two_member.update_columns(updated_at: @now - 2.days, invitation_sent_at: nil)
      enroll(staged_two, at: @now - 2.days)

      drain_planner
      assert_equal 2, occurrences.where.not(initial_fanout_completed_at: nil).count

      @now += 2.hours
      staged_member.update_columns(updated_at: @now - 1.minute, invitation_sent_at: @now)

      # Pass 1 finishes fixed and triggers, pauses revisit after 1 occurrence.
      first = stub_const(Planner, :ENTRIES, 1) { run_planner }
      assert first.fetch(:backlog_remaining)
      serialized = JSON.parse(JSON.generate(first.fetch(:continuation)))
      assert serialized.dig("fixed", "done")
      assert serialized.dig("triggers", "done")
      refute serialized.dig("revisit", "done")

      # A new trigger arriving mid-sweep is not picked up until the current sweep finishes,
      # proving triggers is not reopened while revisit continues.
      late_trigger_user = learner
      late_trigger = capture_for(late_trigger_user)

      second = stub_const(Planner, :ENTRIES, 1) { run_planner(continuation: serialized) }
      refute second.fetch(:backlog_remaining)
      assert_nil second.fetch(:continuation)
      refute late_trigger.reload.planned?
      assert_equal %w[pre-start-00 pre-start-01],
        deliveries.joins(:occurrence).where(recipient_user_id: staged.id)
          .pluck("cohort_email_occurrences.sequence_entry_key").sort

      # Fresh sweep now plans the new trigger.
      refute run_planner.fetch(:backlog_remaining)
      assert late_trigger.reload.planned?

      # Conversely, an already-finished revisit scan is not reopened while triggers continues,
      # and an activation version bump resets a stale revisit-done continuation.
      two_triggers = Array.new(2) { capture_for(learner) }

      first_trigger_pass = stub_const(Planner, :TRIGGERS, 1) do
        stub_const(Planner, :TRIGGER_PAGES, 1) { run_planner }
      end
      assert first_trigger_pass.fetch(:backlog_remaining)
      trigger_cursor = JSON.parse(JSON.generate(first_trigger_pass.fetch(:continuation)))
      assert trigger_cursor.dig("revisit", "done")
      refute trigger_cursor.dig("triggers", "done")

      # Invite staged_two mid-trigger-sweep: Pass 2 finishes triggers without reopening revisit.
      staged_two_member.update_columns(updated_at: @now - 1.minute, invitation_sent_at: @now)
      second_trigger_pass = stub_const(Planner, :TRIGGERS, 1) do
        stub_const(Planner, :TRIGGER_PAGES, 1) { run_planner(continuation: trigger_cursor) }
      end
      refute second_trigger_pass.fetch(:backlog_remaining)
      assert_nil second_trigger_pass.fetch(:continuation)
      assert two_triggers.all? { |trigger| trigger.reload.planned? }
      refute deliveries.exists?(recipient_user_id: staged_two.id)

      # Next fresh sweep picks up staged_two on both existing occurrences.
      refute run_planner.fetch(:backlog_remaining)
      assert_equal %w[pre-start-00 pre-start-01],
        deliveries.joins(:occurrence).where(recipient_user_id: staged_two.id)
          .pluck("cohort_email_occurrences.sequence_entry_key").sort

      # Passing the old revisit-done continuation after an activation bump resets all scans.
      @setting.update!(cohort_email_activation_version: @setting.cohort_email_activation_version + 1)
      approve([ fixed_entry("fresh-revisit", date: @now.to_date + 1, cutoff: @now.to_date + 4, pending: true) ], approved_at: @now)
      fenced = run_planner(continuation: trigger_cursor)
      refute fenced.fetch(:backlog_remaining)
      assert_nil fenced.fetch(:continuation)
      assert deliveries.joins(:occurrence).exists?(
        recipient_user_id: staged_two.id,
        cohort_email_occurrences: { sequence_entry_key: "fresh-revisit" }
      )
    end

    test "revisit requests explicit retry after contention and resumes after elapsed pass time" do
      entries = 2.times.map do |index|
        fixed_entry(format("pre-start-%02d", index), date: @now.to_date + 1, cutoff: @now.to_date + 4, pending: true)
      end
      approve(entries, approved_at: @now)

      staged = learner(state: :pending)
      staged_member = SchoolMembership.find_by!(school: @school, user: staged)
      staged_member.update_columns(updated_at: @now - 2.days, invitation_sent_at: nil)
      enroll(staged, at: @now - 2.days)

      drain_planner
      first_occ, second_occ = occurrences.order(:id).to_a

      @now += 2.hours
      staged_member.update_columns(updated_at: @now - 1.minute, invitation_sent_at: @now)

      # 1) Elapsed pass time before revisit pauses with continuation intact and resumes next pass.
      ticks = [ 0.0, 0.0, 0.0, 7.0, 7.0, 7.0, 7.0 ]
      timed_out = run_planner(monotonic: -> { ticks.shift || 7.0 })
      assert timed_out.fetch(:backlog_remaining)
      assert_not_nil timed_out.fetch(:continuation)
      refute timed_out.fetch(:continuation).dig(:revisit, :done)
      assert_empty deliveries

      # 2) Contention on the first occurrence still completes the second occurrence in the sweep,
      # returns backlog_remaining: true with continuation: nil, and a fresh sweep retries the first.
      contended_once = false
      inject_contention = lambda do |*, payload|
        if !contended_once && payload[:sql].include?("FOR NO KEY UPDATE") && payload[:sql].include?("cohort_email_occurrences")
          contended_once = true
          raise PlanningEntries::ConcurrentMaterialization
        end
      end

      contended = ActiveSupport::Notifications.subscribed(inject_contention, "sql.active_record") do
        run_planner(continuation: JSON.parse(JSON.generate(timed_out.fetch(:continuation))))
      end
      assert contended_once
      assert contended.fetch(:backlog_remaining)
      assert_nil contended.fetch(:continuation)
      refute deliveries.exists?(occurrence_id: first_occ.id, recipient_user_id: staged.id)
      assert deliveries.exists?(occurrence_id: second_occ.id, recipient_user_id: staged.id)

      retried = run_planner
      refute retried.fetch(:backlog_remaining)
      assert_nil retried.fetch(:continuation)
      assert deliveries.exists?(occurrence_id: first_occ.id, recipient_user_id: staged.id)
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

    def run_planner(continuation: nil, monotonic: -> { 0 }, remaining: nil)
      Planner.new(clock: -> { @now }, key_ring: @ring, monotonic:).call(school_id: @school.id, continuation:, remaining:)
    end

    def drain_planner(limit: 10, &block)
      passes = []
      continuation = nil
      limit.times do
        result = block ? block.call(continuation) : run_planner(continuation:)
        passes << result
        continuation = result[:continuation] && JSON.parse(JSON.generate(result[:continuation]))
        break unless result[:backlog_remaining]
      end
      passes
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
