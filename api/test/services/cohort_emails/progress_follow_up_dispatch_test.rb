require "test_helper"
require "minitest/mock"

module CohortEmails
  # The progress follow-up chooses its audience and variant once, from Learn's
  # counts on the school's date at the first authorization.
  class ProgressFollowUpDispatchTest < ActiveSupport::TestCase
    self.use_transactional_tests = false
    include NonTransactionalTestCleanup

    ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS RESEND_FROM_EMAIL SCHOOL_SEND_BUDGETS].freeze
    EMAIL_WRITE = /\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+"?cohort_email_/i
    EMAIL_TABLE = /\b(?:FROM|JOIN|INTO|UPDATE)\s+"?cohort_email_/i
    GREAT_START = { "key" => "great_start", "progress_filter" => "started", "enabled" => true, "category" => "optional",
      "subject" => "Great start", "body" => "Done {completed_lessons_count} of {released_lessons_count}." }.freeze
    ACCESS_HELP = { "key" => "access_help", "progress_filter" => "not_started", "enabled" => true, "category" => "required_logistics",
      "subject" => "Need help getting started", "body" => "Released {released_lessons_count}." }.freeze

    setup do
      @users = []
      @env = ENV.to_h.slice(*ENV_KEYS)
      @now = Time.utc(2027, 3, 15, 9)
      @elapsed = 0
      @school = School.create!(slug: "progress-follow-up-#{SecureRandom.hex(5)}", name: "Synthetic School", time_zone: "UTC")
      ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
      ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
      ENV.delete("SCHOOL_SEND_BUDGETS")
      @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true },
        cohort_email_reply_to: "help@example.test")
      @curriculum = Curriculum.create!(school_id: @school.id, name: "Synthetic curriculum")
      @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Synthetic cohort", start_date: @now.to_date)
      @mod = @curriculum.modules.create!(name: "Foundations", position: 0, day_offset: 0, schedule_days: "daily")
      @cohort.update!(content_defaults: { @mod.id.to_s => { "assigned" => true, "unlocked" => true } })
      @lesson = @mod.all_lessons.create!(title: "Open", release_day: 0, position: 1, published: true, required: false)
      @lesson.content_blocks.create!(block_type: :text, body: "Read the notes.")
      later = @mod.all_lessons.create!(title: "Later", release_day: 1, position: 2, published: true, required: false)
      later.content_blocks.create!(block_type: :text, body: "Read the later notes.")
      @revision = CohortEmailScheduleRevision.create!(school: @school, cohort: @cohort, revision: 1,
        activation_version: @setting.cohort_email_activation_version, approved_at: @now - 1.day,
        approval_seq: 1, epoch_first_approval_seq: 1, draft_fingerprint: "synthetic")
      @sent = []
      sent = @sent
      @transport = Object.new
      @transport.define_singleton_method(:post!) do |attempt, **|
        Transport.require_committed_transaction!
        sent << JSON.parse(attempt.replay_body)
        Transport::Response.new(status: 200, body: JSON.generate(id: "follow-up-#{attempt.id}"), headers: "")
      end
      @dispatcher = Dispatcher.new(transport: @transport, clock: -> { @now },
        monotonic: -> { @elapsed }, sleeper: ->(seconds) { @elapsed += seconds })
    end

    teardown do
      ENV_KEYS.each { |key| ENV[key] = @env[key] } if @env
      if @school
        Progress.where(enrollment_id: Enrollment.where(school_id: @school.id).select(:id)).delete_all
        [ CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
          CohortEmailDispatchControl, CohortEmailConfiguration, CohortEmailRoleAssignment, CohortEmailTemplateVersion,
          PendingSchoolMailAcceptance, SchoolMailDelivery, ModuleAssignment, LessonAssignment, Enrollment, SchoolMembership, SchoolAuditEvent,
          SchoolDeliveryAlert ].each { |model| model.where(school_id: @school.id).delete_all }
        SchoolSetting.where(school_id: @school.id).delete_all
        DeliveryCounter.where(key: [ SendBudget.key_for(@school.id, "email"), DeliverySignals.key_for(@school.id, "email") ]).delete_all
        SchoolSendHold.where(school_id: @school.id).delete_all
      end
      delete_test_users(*@users)
      @cohort&.destroy!
      @curriculum&.destroy!
      @school&.destroy!
    end

    test "learners without work get required access help and learners with work get the optional Great start" do
      occurrence = follow_up
      idle, _ = plan(occurrence, 1)
      started, _ = plan(occurrence, 2)
      record_work(started, status: :completed)

      assert_equal 2, run_pass.size
      assert_equal [ "accepted", nil ], idle.reload.values_at(:state, :variant_key)
      assert_equal [ "accepted", "great_start" ], started.reload.values_at(:state, :variant_key)

      help = sent_to(idle)
      assert_equal "Hello Learner", help.fetch("subject")
      assert_includes help.fetch("html"), "Released 1, done 0."
      assert_includes help.fetch("html"), "You receive it even if optional email is off."
      great = sent_to(started)
      assert_equal "Great start", great.fetch("subject")
      assert_includes great.fetch("html"), "Done 1 of 1."
      assert_includes great.fetch("html"), "#cohort-email-preference"
    end

    test "turning off Great start skips learners with work instead of sending them access help" do
      occurrence = follow_up(great_start: GREAT_START.merge("enabled" => false))
      idle, _ = plan(occurrence, 1)
      started, _ = plan(occurrence, 2)
      record_work(started)

      assert_equal 1, run_pass.size
      assert_equal [ "accepted", nil ], idle.reload.values_at(:state, :variant_key)
      assert_equal [ "skipped", "not_eligible_for_email", nil ], started.reload.values_at(:state, :reason_code, :variant_key)
      assert_equal [ idle.recipient_user.email ], @sent.map { |mail| mail.fetch("to") }
      assert_empty CohortEmailAttentionItem.where(recipient_delivery: started)
    end

    test "an optional Great start follows the learner's preference without changing the access help" do
      occurrence = follow_up
      idle, idle_membership = plan(occurrence, 1)
      started, started_membership = plan(occurrence, 2)
      record_work(started)
      [ idle_membership, started_membership ].each { |membership| membership.update!(optional_cohort_email_enabled: false) }

      assert_equal 1, run_pass.size
      assert_equal [ "accepted", nil ], idle.reload.values_at(:state, :variant_key)
      assert_equal [ "skipped", "optional_opt_out" ], started.reload.values_at(:state, :reason_code)
    end

    test "work recorded after an unconfirmed first attempt never switches the replayed variant" do
      occurrence = follow_up
      idle, _ = plan(occurrence, 1)
      SchoolMailAcceptanceRecorder.stub(:enqueue_in_transaction!, ->(**) { raise "lost receipt" }) do
        assert_raises(RuntimeError) { run_pass }
      end
      first = idle.reload.replay_body
      assert_equal [ "authorized", nil ], idle.values_at(:state, :variant_key)

      record_work(idle, status: :completed)
      @now += 2.minutes
      replay = run_pass.sole.attempt
      assert_equal first, replay.replay_body
      assert_equal [ "accepted", nil, 2 ], idle.reload.values_at(:state, :variant_key, :attempt_number)
      assert_equal [ "Hello Learner" ], @sent.map { |mail| mail.fetch("subject") }.uniq
      assert_equal 1, CohortEmailRecipientDelivery.where(occurrence:).count
      @now += 1.hour
      assert_empty run_pass
    end

    test "a safe retry keeps the Great start chosen before the learner's work changed" do
      occurrence = follow_up
      started, _ = plan(occurrence, 1)
      work = record_work(started)
      @transport.stub(:post!, Transport::Response.new(status: 429, body: "", headers: "Retry-After: 3700\r\n")) { run_pass }
      started.reload
      first = started.replay_body
      assert_equal [ "planned", "great_start" ], started.values_at(:state, :variant_key)

      work.destroy!
      @now = started.next_eligible_at
      assert_equal first, run_pass.sole.attempt.replay_body
      assert_equal [ "accepted", "great_start" ], started.reload.values_at(:state, :variant_key)
    end

    test "zero released lessons on the school date are not behind and counts follow school midnight" do
      @school.update!(time_zone: "Pacific/Honolulu") # 09:00 UTC is 23:00 the day before cohort start
      behind = { "audience" => audience("progress_filter" => "below_threshold", "threshold_percent" => 50) }
      early, _ = plan(follow_up(key: "behind-early", great_start: nil, **behind), 1)
      assert_empty run_pass
      assert_equal [ "skipped", "not_eligible_for_email" ], early.reload.values_at(:state, :reason_code)

      @now = Time.utc(2027, 3, 15, 10) # school midnight: the first lesson opens
      late, _ = plan(follow_up(key: "behind-late", great_start: nil, **behind), 2)
      assert_equal 1, run_pass.size
      assert_equal "accepted", late.reload.state
      assert_includes sent_to(late).fetch("html"), "Released 1, done 0."
    end

    test "before the scope releases a lesson, learners without work get no access help and learners with work keep Great start" do
      @school.update!(time_zone: "Pacific/Honolulu") # 09:00 UTC is 23:00 the day before the first lesson opens
      starter = follow_up
      idle, _ = plan(starter, 1)
      started, _ = plan(starter, 2)
      record_work(started)
      filtered, _ = plan(follow_up(key: "not-started", great_start: nil, "audience" => audience("progress_filter" => "not_started")), 3)
      helped, _ = plan(follow_up(key: "help-variant", great_start: ACCESS_HELP), 4)

      assert_equal 1, run_pass.size
      assert_equal [ "accepted", "great_start" ], started.reload.values_at(:state, :variant_key)
      [ idle, filtered, helped ].each do |delivery|
        assert_equal [ "skipped", "not_eligible_for_email", nil ], delivery.reload.values_at(:state, :reason_code, :variant_key)
      end
      assert_empty CohortEmailAttentionItem.where(school_id: @school.id), "A private eligibility skip raises no alert"
      assert_equal [ "Great start" ], @sent.map { |mail| mail.fetch("subject") }

      @now = Time.utc(2027, 3, 15, 10) # school midnight: one lesson is released and nobody has started it
      opened, _ = plan(follow_up(key: "after-release"), 5)
      helped_later, _ = plan(follow_up(key: "help-after-release", great_start: ACCESS_HELP), 6)
      assert_equal 2, run_pass.size
      assert_equal [ "accepted", nil ], opened.reload.values_at(:state, :variant_key)
      assert_includes sent_to(opened).fetch("html"), "Released 1, done 0."
      assert_equal [ "accepted", "access_help" ], helped_later.reload.values_at(:state, :variant_key)
      assert_includes sent_to(helped_later).fetch("html"), "Released 1."
    end

    test "authorization re-reads releases for a learner without work, and a retry keeps the access help it chose" do
      @school.update!(time_zone: "Pacific/Honolulu") # nothing is released when the pass reads progress
      occurrence = follow_up
      unlocked, _ = plan(occurrence, 1)
      waiting, _ = plan(occurrence, 2)
      enrollment = Enrollment.find_by!(school_id: @school.id, user_id: unlocked.recipient_user_id)
      assignment = nil
      original = AudienceEvaluator::Prefetch.method(:new)
      # Staff open the first lesson for one learner after the batched read and before their authorization.
      early_unlock = lambda do |*args, **options|
        original.call(*args, **options).tap do |prefetch|
          refute_nil prefetch.enrollment(enrollment.id), "The batched read saw this learner before the unlock"
          assignment ||= enrollment.lesson_assignments.create!(lesson: @lesson, unlocked: true, **enrollment.teaching_assignment_keys)
        end
      end

      AudienceEvaluator::Prefetch.stub(:new, early_unlock) do
        @transport.stub(:post!, Transport::Response.new(status: 429, body: "", headers: "Retry-After: 3700\r\n")) { run_pass }
      end
      refute_nil assignment
      assert_equal [ "planned", nil ], unlocked.reload.values_at(:state, :variant_key)
      first = unlocked.replay_body
      assert_includes JSON.parse(first).fetch("html"), "Released 1, done 0."
      assert_equal [ "skipped", "not_eligible_for_email" ], waiting.reload.values_at(:state, :reason_code)

      # The retry sends the authorized access help although no lesson is released any more.
      assignment.destroy!
      @lesson.update!(published: false)
      @now = unlocked.next_eligible_at
      fresh, _ = plan(occurrence, 3)
      assert_equal first, run_pass.sole.attempt.replay_body
      assert_equal [ "accepted", nil ], unlocked.reload.values_at(:state, :variant_key)
      assert_equal [ "skipped", "not_eligible_for_email" ], fresh.reload.values_at(:state, :reason_code)
      assert_equal [ unlocked.recipient_user.email ], @sent.map { |mail| mail.fetch("to") }
    end

    test "pending invitees and staff-only recipients receive no learner progress mail" do
      occurrence = follow_up(audience: audience("staff" => true))
      pending, membership = plan(occurrence, 1)
      membership.update_columns(state: "pending", invitation_sent_at: @now - 1.hour)
      staff = CohortEmailRecipientDelivery.create!(school: @school, occurrence:, recipient_user: signing_admin("Staff").user,
        recipient_key: "follow-up-staff", state: "planned", resolved_cutoff_at: @now + 2.days, dispatch_timing: timing)

      assert_empty run_pass
      [ pending, staff ].each do |delivery|
        assert_equal [ "skipped", "not_eligible_for_email", nil ], delivery.reload.values_at(:state, :reason_code, :variant_key)
      end
      assert_empty @sent
    end

    test "an unresolved progress scope holds the delivery for review instead of treating progress as zero" do
      occurrence = follow_up("progress_scope" => { "kind" => "phase", "phase_key" => "live" })
      delivery, _ = plan(occurrence, 1)

      assert_empty run_pass
      assert_equal [ "review_required", "progress_unavailable", nil ], delivery.reload.values_at(:state, :reason_code, :variant_key)
      assert_equal "reapproval_required", CohortEmailAttentionItem.open.where(recipient_delivery: delivery).sole.reason_code
      assert_empty @sent
    end

    test "a pass reads progress once for learners with work and re-reads only learners without work" do
      occurrence = follow_up
      deliveries = (1..4).map { |index| plan(occurrence, index).first }
      deliveries.first(2).each { |delivery| record_work(delivery) }

      statements = capture_sql { assert_equal 4, run_pass.size }
      # One batched read for the pass, plus one fresh read for each of the two learners without work.
      assert_equal 3, statements.count { |sql| sql.match?(/FROM "progresses"/) }, statements.grep(/progresses/).inspect
      assert_equal 3, statements.count { |sql| sql.match?(/FROM "submissions"/) }, statements.grep(/submissions/).inspect
      assert_equal [ "great_start", "great_start", nil, nil ], deliveries.map { |delivery| delivery.reload.variant_key }
    end

    test "learner who records work after prefetch never gets zero work copy" do
      occurrence = follow_up
      opted_in, _ = plan(occurrence, 1)
      opted_out, opted_out_membership = plan(occurrence, 2)
      opted_out_membership.update!(optional_cohort_email_enabled: false)
      turned_off, _ = plan(follow_up(key: "follow-up-off", great_start: GREAT_START.merge("enabled" => false)), 3)
      learners = [ opted_in, opted_out, turned_off ]
      work = {}
      original = AudienceEvaluator::Prefetch.method(:new)
      # Every learner records work after the pass's batched read and before their authorization.
      late_work = lambda do |*args, **options|
        original.call(*args, **options).tap do |prefetch|
          learners.each do |delivery|
            enrollment = Enrollment.find_by!(school_id: @school.id, user_id: delivery.recipient_user_id)
            refute_nil prefetch.enrollment(enrollment.id), "The batched read saw this learner before the work"
            work[delivery.id] ||= record_work(delivery, status: :completed)
          end
        end
      end

      AudienceEvaluator::Prefetch.stub(:new, late_work) do
        @transport.stub(:post!, Transport::Response.new(status: 429, body: "", headers: "Retry-After: 3700\r\n")) { run_pass }
      end
      assert_equal 3, work.size
      assert_equal [ "planned", "great_start" ], opted_in.reload.values_at(:state, :variant_key)
      assert_equal "Great start", JSON.parse(opted_in.replay_body).fetch("subject")
      assert_equal [ "skipped", "optional_opt_out" ], opted_out.reload.values_at(:state, :reason_code)
      assert_equal [ "skipped", "not_eligible_for_email", nil ], turned_off.reload.values_at(:state, :reason_code, :variant_key)

      # The frozen replay keeps the fresh choice even after the work is gone.
      first = opted_in.replay_body
      work.fetch(opted_in.id).destroy!
      @now = opted_in.next_eligible_at
      assert_equal first, run_pass.sole.attempt.replay_body
      assert_equal [ "accepted", "great_start" ], opted_in.reload.values_at(:state, :variant_key)
      assert_equal [ "Great start" ], @sent.map { |mail| mail.fetch("subject") }
    end

    test "one learner whose progress cannot be read is held for review while the rest of the pass sends" do
      occurrence = follow_up
      broken, _ = plan(occurrence, 1)
      healthy, _ = plan(occurrence, 2)
      broken_enrollment = Enrollment.find_by!(school_id: @school.id, user_id: broken.recipient_user_id)
      original = LearnerProgress.method(:new)
      reads = Hash.new(0)
      failing = lambda do |enrollment, **options|
        reads[enrollment.id] += 1
        raise ArgumentError, "unreadable synthetic progress" if enrollment.id == broken_enrollment.id

        original.call(enrollment, **options)
      end

      receipts = LearnerProgress.stub(:new, failing) { run_pass }
      assert_equal [ healthy.id ], receipts.map { |receipt| receipt.attempt.id }
      assert_equal [ "accepted", nil ], healthy.reload.values_at(:state, :variant_key)
      assert_equal [ "review_required", "progress_unavailable", nil ], broken.reload.values_at(:state, :reason_code, :variant_key)
      assert_equal "reapproval_required", CohortEmailAttentionItem.open.where(recipient_delivery: broken).sole.reason_code
      assert_operator reads[broken_enrollment.id], :>=, 3, "Batch, single and authorization reads were all tried"
      assert_equal [ healthy.recipient_user.email ], @sent.map { |mail| mail.fetch("to") }
    end

    test "a database error in the batched read ends the pass and releases its claims without per-learner reads" do
      occurrence = follow_up
      deliveries = (1..3).map { |index| plan(occurrence, index).first }
      reads = 0
      failing = ->(*, **) { reads += 1; raise ActiveRecord::StatementInvalid, "synthetic connection loss" }

      LearnerProgress.stub(:for_all, failing) do
        assert_raises(ActiveRecord::StatementInvalid) { run_pass }
      end
      assert_equal 1, reads, "The pass stops at the batched read"
      deliveries.each do |delivery|
        assert_equal [ "planned", nil, nil ], delivery.reload.values_at(:state, :queue_lease_token, :first_attempted_at)
      end
      assert_empty @sent
      assert_equal 3, run_pass.size
    end

    test "with cohort email off, a due follow-up stays unsent and the tick writes no cohort email rows" do
      delivery, membership = plan(follow_up, 1)
      record_work(delivery)
      @setting.update!(features: { "cohort_emails" => false })
      calls = []
      refusing = Object.new
      refusing.define_singleton_method(:post!) { |*| calls << :post; raise "No provider call is expected" }
      runner = TickRunner.new(transport: refusing, clock: -> { @now }, monotonic: -> { @elapsed },
        sleeper: ->(seconds) { @elapsed += seconds }, logger: Logger.new(nil))
      enrollment = Enrollment.find_by!(user: membership.user)

      due = DueWorkSelector.new(school_id: @school.id, clock: -> { @now })
      assert_equal 1, due.preview_count, "The follow-up is due, so only the switch keeps the tick from sending it"

      learn = capture_sql do
        LearnerProgress.for_all([ Enrollment.find(enrollment.id) ], now: @now)
        LearnerProgress.new(Enrollment.find(enrollment.id), now: @now).overall
      end
      tick = capture_sql { runner.call }

      assert_empty learn.grep(EMAIL_TABLE), "Learn progress reads never query cohort email tables"
      assert_empty tick.grep(EMAIL_WRITE), "Expected zero SQL writes to cohort_email_* tables"
      assert_empty calls
      assert_equal [ "planned", nil, nil, nil ],
        delivery.reload.values_at(:state, :first_attempted_at, :variant_key, :queue_lease_token)
      assert_equal 1, due.preview_count
    end

    private

    def audience(**overrides)
      { "students" => true, "staff" => false, "include_pending_students" => false }.merge(overrides.stringify_keys)
    end

    def follow_up(key: "follow-up", great_start: GREAT_START, **rules)
      rules = { "variants" => [ great_start ].compact, "audience" => audience }.merge(rules.stringify_keys)
      create_occurrence(key, body: "Released {released_lessons_count}, done {completed_lessons_count}.", **rules)
    end

    def record_work(delivery, status: :in_progress)
      record_progress(Enrollment.find_by!(school_id: @school.id, user_id: delivery.recipient_user_id), status:)
    end

    def record_progress(enrollment, status:)
      Progress.create!(user: enrollment.user, enrollment:, content_block: @lesson.content_blocks.first, status:)
    end

    def sent_to(delivery)
      @sent.find { |mail| mail.fetch("to") == delivery.recipient_user.email }
    end

    def run_pass(**options)
      @dispatcher.call(school_id: @school.id, **options)
    end

    def capture_sql
      statements = []
      callback = lambda { |*, event| statements << event.fetch(:sql) unless event[:name] == "SCHEMA" || event[:cached] }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      statements
    end

    def signing_admin(name)
      user = User.create!(email: "#{name.downcase}-#{@school.id}@example.test", clerk_id: "follow-up-staff-#{@school.id}-#{name}", first_name: name)
      @users << user
      SchoolMembership.create!(school: @school, user:, role: :admin, state: :active)
    end

    def timing
      { "send_zone" => "UTC", "local_target_date" => "2027-03-15", "first_eligible_utc_at" => @now.iso8601,
        "window_rule" => { "start_minute" => 540, "end_minute" => 720, "weekdays" => TemplateRules::WEEKDAYS } }
    end

    def create_occurrence(key, body:, **rules)
      rules = { "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 } }.merge(rules)
      context = SchoolContext.from_membership(@fixture_admin ||= signing_admin("Fixture-Approver"))
      inputs = ApprovedInputs.new(@cohort, school: @school, setting: @setting, configuration: nil, context:, now: @now)
      template = CohortEmailTemplateVersion.create!(school: @school, template_key: key, version: 1,
        name: key, subject: "Hello {first_name}", body:, rules:)
      rules = template.rules
      fields = inputs.field_names(template, rules)
      signers = SignerResolver.new(@cohort, school: @school, setting: @setting).resolve(inputs.role_keys(fields, rules))
        .map { |signer| signer.except(:issue) }
      base = inputs.base_message_digest(template, rules, signers, inputs.field_inputs(template, fields, rules, signers:))
      snapshot = { name: key, template_key: key, sequence_entry_key: key, template_version_id: template.id,
        rules:, signer_inputs: signers, target_date: @cohort.start_date.iso8601, cutoff_date: nil,
        cohort_delivery: @cohort.course_delivery, progress_modules: nil, school_time_zone: inputs.school_zone,
        message_digest: ApprovedInputs.progress_message_digest(base, rules["progress_scope"], nil) }
      @revision.update!(schedule_snapshot: { entries: @revision.schedule_snapshot.fetch("entries", []) + [ snapshot ] })
      CohortEmailOccurrence.create!(school: @school, cohort: @cohort, schedule_revision: @revision, template_version: template,
        template_key: key, sequence_entry_key: key, occurrence_key: "entry:#{key}", source_kind: "fixed_schedule",
        source_key: key, activation_version: @revision.activation_version, state: "planned",
        anchor_date: @cohort.start_date, message_snapshot: snapshot)
    end

    def plan_learner(index)
      user = User.create!(email: "follow-up-#{index}-#{@school.id}@example.test", clerk_id: "follow-up-#{@school.id}-#{index}",
        first_name: "Learner", role: :student)
      @users << user
      member = SchoolMembership.create!(school: @school, user:, role: :student, state: :active)
      enrollment = Enrollment.create!(school_id: @school.id, user:, cohort: @cohort, status: :active)
      enrollment.module_assignments.find_or_create_by!(curriculum_module: @mod) { |record| record.unlocked = true }
      member
    end

    def plan(occurrence, index)
      member = plan_learner(index)
      delivery = CohortEmailRecipientDelivery.create!(school: @school, occurrence:, recipient_user: member.user,
        recipient_key: "follow-up-#{occurrence.id}-#{index}", state: "planned", resolved_cutoff_at: @now + 2.days, dispatch_timing: timing)
      [ delivery, member ]
    end
  end
end
