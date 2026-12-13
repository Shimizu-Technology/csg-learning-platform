require "test_helper"
require "minitest/mock"
require_relative "../support/non_transactional_test_cleanup"

class CohortEmailB1IntegrationTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS RESEND_FROM_EMAIL SCHOOL_SEND_BUDGETS].freeze

  setup do
    @env = ENV.to_h.slice(*ENV_KEYS)
    @users = []
    @schools = []
    @sent_payloads = []
    @now = Time.utc(2027, 3, 15, 14, 0, 0) # Monday 2027-03-15 09:00 America/Chicago (CDT)
    @elapsed = 0

    suffix = SecureRandom.hex(4)
    @created_csg_school = false
    unless School.exists?(id: School::CSG_ID)
      CsgSchoolBootstrap.new(apply: true).run
      @created_csg_school = true
    end
    @school = School.create!(slug: "b1-email-#{suffix}", name: "Synthetic B1 School", time_zone: "America/Chicago")
    @other_school = School.create!(slug: "b1-other-#{suffix}", name: "Synthetic Other School", time_zone: "UTC")
    @schools = [ @school, @other_school ]
    ENV["ACTIVE_SCHOOL_SLUGS"] = @schools.map(&:slug).join(",")
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV.delete("SCHOOL_SEND_BUDGETS")

    @setting = SchoolSetting.create!(
      school_id: @school.id,
      features: { "cohort_emails" => true, "learning_skip_dates" => true },
      cohort_email_reply_to: "support@example.test"
    )
    @other_setting = SchoolSetting.create!(
      school_id: @other_school.id,
      features: { "cohort_emails" => true, "learning_skip_dates" => true },
      cohort_email_reply_to: "other@example.test"
    )

    @admin = create_user("admin-#{suffix}", @school, role: "admin")
    @learner = create_user("learner-#{suffix}", @school, role: "student")
    @sent_learner = create_user("sent-#{suffix}", @school, role: "student")
    @other_admin = create_user("other-admin-#{suffix}", @other_school, role: "admin")

    @curriculum = Curriculum.create!(school_id: @school.id, name: "Shared Program")
    @mod1 = @curriculum.modules.create!(
      school_id: @school.id, name: "Module One", position: 0, day_offset: 0, schedule_days: "weekdays"
    )
    @lesson1 = @mod1.lessons.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, title: "Day 1 Lesson",
      release_day: 0, position: 0, published: true
    )
    @lesson2 = @mod1.lessons.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, title: "Day 3 Lesson",
      release_day: 2, position: 1, published: true
    )
    @mod2 = @curriculum.modules.create!(
      school_id: @school.id, name: "Module Two", position: 1, day_offset: 7, schedule_days: "weekdays"
    )
    @lesson3 = @mod2.lessons.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, title: "Week 2 Lesson",
      release_day: 0, position: 0, published: true
    )

    @cohort = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Spring Cohort",
      start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 4, 30),
      status: :active, course_delivery: "program"
    )
    @sibling_cohort = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Sibling Cohort",
      start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 4, 30),
      status: :active, course_delivery: "program"
    )
    CohortModuleSchedule.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, cohort: @cohort,
      curriculum_module: @mod1, start_date: Date.new(2027, 3, 15)
    )
    CohortModuleSchedule.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, cohort: @cohort,
      curriculum_module: @mod2, start_date: Date.new(2027, 3, 22)
    )
    @window = CohortModuleSubmissionWindow.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, cohort: @cohort,
      curriculum_module: @mod1, week_number: 1,
      submissions_close_at: Time.utc(2027, 3, 19, 22, 0, 0),
      created_by: @admin, updated_by: @admin
    )

    @enrollment = Enrollment.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, cohort: @cohort, user: @learner, status: :active,
      enrolled_at: @now - 3.days
    )
    ModuleAssignment.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, enrollment: @enrollment,
      curriculum_module: @mod1, unlocked: false
    )
    @sent_enrollment = Enrollment.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, cohort: @cohort, user: @sent_learner, status: :active,
      enrolled_at: @now - 3.days
    )

    @context = SchoolContext.resolve(user: @admin, selector: @school.slug)
    @transport = Object.new
    sent_payloads = @sent_payloads
    @transport.define_singleton_method(:post!) do |attempt, **|
      CohortEmails::Transport.require_committed_transaction!
      sent_payloads << JSON.parse(attempt.replay_body)
      CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "b1-send-#{attempt.id}"), headers: "")
    end
  end

  teardown do
    CurriculumCopyForCohort.stage_hook = nil
    ENV_KEYS.each { |key| ENV[key] = @env[key] } if @env
    school_ids = @schools.map(&:id)
    if school_ids.any?
      cohort_ids = Cohort.where(school_id: school_ids).ids
      OfficeHour.where(cohort_id: cohort_ids).delete_all if cohort_ids.any?
      [
        CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence,
        CohortEmailTriggerEvent, CohortEmailScheduleRevision, CohortEmailDispatchControl,
        CohortEmailConfiguration, CohortEmailRoleAssignment, CohortEmailTemplateVersion,
        PendingSchoolMailAcceptance, SchoolMailDelivery, CohortLearningDateAdjustment,
        LearningSkipDate, ContentRedirect, CurriculumCopy, ClassTemplate,
        CohortModuleSubmissionWindow, CohortModuleSchedule, LessonAssignment,
        ModuleAssignment, Enrollment, ActivityEvent, Notification,
        SchoolAuditEvent, SchoolDeliveryAlert, FeatureSwitchChange, SchoolMembership
      ].each { |model| model.where(school_id: school_ids).delete_all if model.column_names.include?("school_id") }
      SchoolSetting.where(school_id: school_ids).delete_all
      school_ids.each do |sid|
        DeliveryCounter.where(key: SendBudget.key_for(sid, "email")).delete_all
        DeliveryCounter.where(key: DeliverySignals.key_for(sid, "email")).delete_all
        SchoolSendHold.where(school_id: sid).delete_all
      end
      ActivityEvent.where(cohort_id: cohort_ids).delete_all if cohort_ids.any?
      curricula = Curriculum.where(school_id: school_ids).ids
      module_ids = CurriculumModule.where(curriculum_id: curricula).ids
      lesson_ids = Lesson.where(module_id: module_ids).ids
      ContentBlock.where(lesson_id: lesson_ids).delete_all if lesson_ids.any?
      Lesson.where(id: lesson_ids).delete_all if lesson_ids.any?
      CurriculumModule.where(id: module_ids).delete_all if module_ids.any?
      Cohort.where(school_id: school_ids).delete_all
      Curriculum.where(id: curricula).delete_all if curricula.any?
      School.where(id: school_ids).delete_all
    end
    if @created_csg_school
      SchoolAuditEvent.where(school_id: School::CSG_ID).delete_all
      SchoolSetting.where(school_id: School::CSG_ID).delete_all
      School.where(id: School::CSG_ID).delete_all
    end
    delete_test_users(*@users)
  end

  test "holiday shifting module_start reopens directly bound, offset, and alias unsent mail while preserving unaffected mail and sent history" do
    t_direct = create_template("direct-start",
      body: "Direct start reminder.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 })
    t_offset = create_template("offset-start",
      body: "Transitive offset reminder for {phase.downstream.start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "downstream", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "downstream", "offset_days" => 3 })
    t_alias = create_template("alias-start",
      body: "Live starts {live_start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 1 },
      validity: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 5 })
    t_unaffected = create_template("other-mod",
      body: "Module 2 starts {phase.second.start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "second", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "second", "offset_days" => 3 })

    CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "end_anchor" => { "kind" => "module_end", "module_id" => @mod1.id }
        },
        "downstream" => {
          "label" => "Downstream",
          "start_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "live", "days" => 2 }
        },
        "second" => {
          "label" => "Second",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod2.id }
        }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for(
        [ "direct", t_direct ], [ "offset", t_offset ], [ "alias", t_alias ], [ "unaffected", t_unaffected ]
      )
    )

    # Approve and materialize occurrences before Monday 2027-03-15 (on Saturday 2027-03-13).
    approval_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: approval_time)
    occ_direct = materialize_occurrence!(revision, "direct", t_direct, state: "active", at: approval_time)
    occ_offset = materialize_occurrence!(revision, "offset", t_offset, state: "active", at: approval_time)
    occ_alias = materialize_occurrence!(revision, "alias", t_alias, state: "active", at: approval_time)
    occ_unaffected = materialize_occurrence!(revision, "unaffected", t_unaffected, state: "active", at: approval_time)

    del_direct = plan_delivery!(occ_direct, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))
    del_offset = plan_delivery!(occ_offset, @learner, eligible_at: Time.utc(2027, 3, 17, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 21, 4, 59, 0))
    del_alias = plan_delivery!(occ_alias, @learner, eligible_at: Time.utc(2027, 3, 16, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 21, 4, 59, 0))
    del_unaffected = plan_delivery!(occ_unaffected, @learner, eligible_at: Time.utc(2027, 3, 22, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 26, 4, 59, 0))
    sent_delivery = CohortEmailRecipientDelivery.create!(
      school: @school, occurrence: occ_direct, recipient_user: @sent_learner,
      recipient_key: SecureRandom.hex(16), state: "accepted",
      provider_id: "prior-sent-1", first_attempted_at: approval_time,
      replay_deadline_at: approval_time + 23.hours,
      attempt_number: 1, settled_at: approval_time + 1.minute,
      resolved_cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0),
      dispatch_timing: { "first_eligible_utc_at" => approval_time.iso8601 }
    )
    sent_snapshot = sent_delivery.reload.attributes

    # Publish holiday on Monday 2027-03-15 -> shifts mod1 first slot from Mar 15 to Mar 16.
    travel_to(approval_time) do
      apply_skip_date!(skip_on: "2027-03-15", label: "Monday Holiday", now: approval_time)
    end

    assert_equal "review_required", occ_direct.reload.state
    assert_equal "review_required", occ_offset.reload.state
    assert_equal "review_required", occ_alias.reload.state
    assert_equal "active", occ_unaffected.reload.state

    [ del_direct, del_offset, del_alias ].each do |del|
      assert_equal [ "review_required", "reapproval_required" ], del.reload.values_at(:state, :reason_code)
      assert CohortEmailAttentionItem.open.exists?(
        cohort: @cohort, recipient_delivery_id: del.id, reason_code: "reapproval_required"
      )
    end

    assert_equal "planned", del_unaffected.reload.state
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occ_unaffected.id)
    assert_equal sent_snapshot, sent_delivery.reload.attributes
  end

  test "holiday shifting only module_end keeps module_start emails approved and dispatchable while reopening module_end mail" do
    t_start = create_template("start-only",
      body: "Live starts {live_start_date} and follow-up starts {phase.from_start.start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 })
    t_end = create_template("end-only",
      body: "Module wraps up on {phase.live.end_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_end", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_end", "phase_key" => "live", "offset_days" => 3 })

    config = CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "end_anchor" => { "kind" => "module_end", "module_id" => @mod1.id }
        },
        "from_start" => {
          "label" => "Follow-up",
          "start_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "live", "days" => 1 }
        }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "start_mail", t_start ], [ "end_mail", t_end ])
    )

    approval_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: approval_time)
    occ_start = materialize_occurrence!(revision, "start_mail", t_start, state: "active", at: approval_time)
    occ_end = materialize_occurrence!(revision, "end_mail", t_end, state: "active", at: approval_time)

    del_start = plan_delivery!(occ_start, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))
    del_end = plan_delivery!(occ_end, @learner, eligible_at: Time.utc(2027, 3, 17, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 21, 4, 59, 0))

    # Publish holiday on Wednesday 2027-03-17 -> moves ONLY mod1 last slot (Mar 17 -> Mar 18); first slot stays Mar 15.
    travel_to(approval_time) do
      apply_skip_date!(skip_on: "2027-03-17", label: "Wednesday Holiday", now: approval_time)
    end

    assert_equal "active", occ_start.reload.state
    assert_equal "planned", del_start.reload.state
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occ_start.id)

    assert_equal "review_required", occ_end.reload.state
    assert_equal [ "review_required", "reapproval_required" ], del_end.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, recipient_delivery_id: del_end.id, reason_code: "reapproval_required"
    )

    # Verify ApprovedInputs#matches_snapshot? and Dispatcher both treat start_mail as eligible and send 1 email.
    dispatch_time = Time.utc(2027, 3, 15, 14, 5, 0)
    inputs = CohortEmails::ApprovedInputs.new(
      @cohort, school: @school, setting: @setting, configuration: config.reload, context: @context, now: dispatch_time
    )
    fields = inputs.field_names(t_start, occ_start.message_snapshot.fetch("rules"))
    signers = occ_start.message_snapshot.fetch("signer_inputs").map(&:deep_symbolize_keys)
    assert inputs.matches_snapshot?(occ_start.message_snapshot, t_start, signers, fields, source_kind: occ_start.source_kind)

    receipts = run_dispatcher(at: dispatch_time)
    assert_equal 1, receipts.size
    assert_equal 1, @sent_payloads.size
    assert_equal "accepted", del_start.reload.state
    assert_includes @sent_payloads.sole.fetch("html"), "March 15, 2027"
    assert_includes @sent_payloads.sole.fetch("html"), "March 16, 2027"
  end

  test "turning learning_skip_dates off preserves effective dates and leaves A2 approval and dispatch intact" do
    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    travel_to(setup_time) do
      apply_skip_date!(skip_on: "2027-03-15", label: "Opening Holiday", now: setup_time)
    end
    # Verify B1 moved slot 0 to 2027-03-16 and slot 2 to 2027-03-17 (wait: nominal slot 2 was 2027-03-17, still 2027-03-17).
    slot0_adj = CohortLearningDateAdjustment.find_by!(
      school_id: @school.id, cohort_id: @cohort.id,
      schedule_item_key: CohortLearningDateAdjustment.module_slot_key(@mod1.id, 0)
    )
    assert_equal "2027-03-16", slot0_adj.effective_value

    t_live = create_template("live-effective",
      body: "Effective start is {live_start_date}, ending {phase.live.end_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 })

    config = CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "end_anchor" => { "kind" => "module_end", "module_id" => @mod1.id }
        }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "live_mail", t_live ])
    )

    revision = approve_schedule!(at: setup_time)
    entry = revision.schedule_snapshot.fetch("entries").sole
    assert_equal "2027-03-16", entry.fetch("target_date")

    occ = materialize_occurrence!(revision, "live_mail", t_live, state: "active", at: setup_time)
    del = plan_delivery!(occ, @learner, eligible_at: Time.utc(2027, 3, 16, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 20, 4, 59, 0))

    # Turn learning_skip_dates OFF on SchoolSetting.
    @setting.update!(features: @setting.features.merge("learning_skip_dates" => false))

    dispatch_time = Time.utc(2027, 3, 16, 14, 5, 0)
    timeline = CohortEmails::TimelineBuilder.new(
      @cohort, school: @school, setting: @setting.reload, context: @context, admin: true, now: dispatch_time
    ).call
    assert_equal false, timeline.fetch(:needs_reapproval)
    assert_empty timeline.fetch(:changes)
    assert_equal Date.new(2027, 3, 16), timeline.fetch(:phases).sole.fetch(:start_date)
    assert_equal Date.new(2027, 3, 17), timeline.fetch(:phases).sole.fetch(:end_date)

    inputs = CohortEmails::ApprovedInputs.new(
      @cohort, school: @school, setting: @setting, configuration: config.reload, context: @context, now: dispatch_time
    )
    fields = inputs.field_names(t_live, occ.message_snapshot.fetch("rules"))
    signers = occ.message_snapshot.fetch("signer_inputs").map(&:deep_symbolize_keys)
    assert inputs.matches_snapshot?(occ.message_snapshot, t_live, signers, fields, source_kind: occ.source_kind)

    receipts = run_dispatcher(at: dispatch_time)
    assert_equal 1, receipts.size
    assert_equal "accepted", del.reload.state
    assert_includes @sent_payloads.sole.fetch("html"), "March 16, 2027"
    assert_includes @sent_payloads.sole.fetch("html"), "March 17, 2027"
  end

  test "skip date apply rolls back atomically when EffectiveDateObserver raises" do
    t_live = create_template("atomic-live",
      body: "Starts {live_start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 })

    CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => { "label" => "Live", "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id } }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "live_mail", t_live ])
    )

    apply_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: apply_time)
    occ = materialize_occurrence!(revision, "live_mail", t_live, state: "active", at: apply_time)
    del = plan_delivery!(occ, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))

    travel_to(apply_time) do
      service = LearningSkipDateBatchService.new(context: @context, now: apply_time)
      preview = service.preview(cohort_id: @cohort.id, add: [ { skip_on: "2027-03-15", label: "Atomic Test" } ])

      original_call = CohortEmails::EffectiveDateObserver.method(:call)
      observer_writes_verified = false
      simulated_error = Class.new(StandardError)

      CohortEmails::EffectiveDateObserver.stub(:call, lambda { |**kwargs|
        original_call.call(**kwargs)
        assert_equal "review_required", occ.reload.state
        assert_equal [ "review_required", "reapproval_required" ], del.reload.values_at(:state, :reason_code)
        assert CohortEmailAttentionItem.open.exists?(
          cohort: @cohort, recipient_delivery_id: del.id, reason_code: "reapproval_required"
        )
        observer_writes_verified = true
        raise simulated_error, "simulated post-observer failure"
      }) do
        assert_raises(simulated_error) do
          service.apply!(
            cohort_id: @cohort.id,
            add: [ { skip_on: "2027-03-15", label: "Atomic Test" } ],
            fingerprint: preview.fetch(:fingerprint),
            cutoff_date: preview.fetch(:cutoff_date),
            actor: @admin
          )
        end
      end
      assert observer_writes_verified
    end

    assert_empty LearningSkipDate.where(school_id: @school.id)
    assert_empty CohortLearningDateAdjustment.where(school_id: @school.id, cohort_id: @cohort.id)
    assert_equal "active", occ.reload.state
    assert_equal "planned", del.reload.state
    assert_empty CohortEmailAttentionItem.where(cohort: @cohort)
  end

  [ true, false ].each do |skip_dates_enabled|
    test "equivalent private curriculum copy preserves adjusted/frozen dates, class template, sent history, and approval when learning_skip_dates=#{skip_dates_enabled}" do
      setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
      travel_to(setup_time) do
        apply_skip_date!(skip_on: "2027-03-15", label: "Opening Holiday", now: setup_time)
      end

      # Also attach a frozen historical slot row, a lesson adjustment, and a week-close adjustment.
      slot0_key = CohortLearningDateAdjustment.module_slot_key(@mod1.id, 0)
      lesson1_key = CohortLearningDateAdjustment.lesson_key(@lesson1.id)
      close_key = CohortLearningDateAdjustment.week_close_key(@mod1.id, 1)
      frozen_at = Time.utc(2027, 3, 16, 5, 0, 0)
      CohortLearningDateAdjustment.find_by!(cohort_id: @cohort.id, schedule_item_key: slot0_key).update!(frozen_at: frozen_at)
      CohortLearningDateAdjustment.find_by!(cohort_id: @cohort.id, schedule_item_key: lesson1_key).update!(frozen_at: frozen_at)
      close_adj = CohortLearningDateAdjustment.find_or_create_by!(
        school: @school, cohort: @cohort, schedule_item_key: close_key
      ) do |row|
        row.nominal_value = "2027-03-19T22:00:00Z"
        row.effective_value = "2027-03-20T22:00:00Z"
      end
      close_before = close_adj.attributes.slice("nominal_value", "effective_value", "frozen_at", "causes")

      class_template = ClassTemplate.create!(
        school_id: @school.id, curriculum_id: @curriculum.id, created_by_id: @admin.id,
        template_key: "shared-template", name: "Shared Template", version: 1, defaults: {}
      )

      # Other school cohort & data to verify strict cross-school isolation.
      other_curriculum = Curriculum.create!(school_id: @other_school.id, name: "Other Curriculum")
      other_mod = other_curriculum.modules.create!(school_id: @other_school.id, name: "Other Mod", position: 0)
      other_cohort = Cohort.create!(
        school_id: @other_school.id, curriculum: other_curriculum, name: "Other Cohort",
        start_date: Date.new(2027, 3, 15), status: :active
      )
      other_template = ClassTemplate.create!(
        school_id: @other_school.id, curriculum_id: other_curriculum.id, created_by_id: @other_admin.id,
        template_key: "other-template", name: "Other Template", version: 1, defaults: {}
      )
      other_adj = CohortLearningDateAdjustment.create!(
        school: @other_school, cohort: other_cohort,
        schedule_item_key: CohortLearningDateAdjustment.module_slot_key(other_mod.id, 0),
        nominal_value: "2027-03-15", effective_value: "2027-03-16"
      )
      other_config = CohortEmailConfiguration.create!(
        school: @other_school, cohort: other_cohort,
        phase_bindings: { "live" => { "label" => "Live", "start_anchor" => { "kind" => "module_start", "module_id" => other_mod.id } } }
      )

      t_fixed = create_template("copy-fixed",
        body: "Live starts {live_start_date} ({phase.live.start_date}). Start here: {first_lesson_link}",
        trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
        validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 },
        progress_scope: { "kind" => "phase", "phase_key" => "live" })
      t_event = create_template("copy-event",
        body: "Welcome! Live starts {live_start_date}. Lesson: {first_lesson_link}",
        trigger: { "kind" => "first_enrollment" },
        validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 5 },
        progress_scope: { "kind" => "phase", "phase_key" => "live" })

      config = CohortEmailConfiguration.create!(
        school: @school, cohort: @cohort,
        phase_bindings: {
          "live" => {
            "label" => "Live",
            "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
            "end_anchor" => { "kind" => "module_end", "module_id" => @mod1.id },
            "progress_module_ids" => [ @mod1.id ]
          }
        },
        field_alias_bindings: { "live_start_date" => "live" },
        send_window_override: default_window,
        sequence_overrides: sequence_for([ "fixed_mail", t_fixed ], [ "event_mail", t_event ])
      )

      revision = approve_schedule!(at: setup_time)
      occ_fixed = materialize_occurrence!(revision, "fixed_mail", t_fixed, state: "active", at: setup_time)
      occ_event = materialize_occurrence!(revision, "event_mail", t_event, state: "active", source_kind: "event_trigger", at: setup_time)
      occ_completed = CohortEmailOccurrence.create!(
        school: @school, cohort: @cohort, schedule_revision: revision, template_version: t_fixed,
        template_key: t_fixed.template_key, sequence_entry_key: "fixed_mail",
        occurrence_key: "entry:fixed_mail:prior", source_kind: "fixed_schedule", source_key: "fixed_mail",
        activation_version: revision.activation_version, state: "completed",
        scheduled_at: setup_time - 2.days, expires_at: setup_time - 1.day,
        message_snapshot: occ_fixed.message_snapshot
      )

      del_fixed = plan_delivery!(occ_fixed, @learner, eligible_at: Time.utc(2027, 3, 16, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 20, 4, 59, 0))
      sent_on_active = CohortEmailRecipientDelivery.create!(
        school: @school, occurrence: occ_fixed, recipient_user: @sent_learner,
        recipient_key: SecureRandom.hex(16), state: "accepted", provider_id: "active-sent-1",
        first_attempted_at: setup_time, replay_deadline_at: setup_time + 23.hours,
        attempt_number: 1, settled_at: setup_time + 1.minute,
        attempt_approval_digest: "keep-digest-1",
        resolved_cutoff_at: Time.utc(2027, 3, 20, 4, 59, 0),
        dispatch_timing: { "first_eligible_utc_at" => setup_time.iso8601 }
      )
      sent_on_completed = CohortEmailRecipientDelivery.create!(
        school: @school, occurrence: occ_completed, recipient_user: @sent_learner,
        recipient_key: SecureRandom.hex(16), state: "accepted", provider_id: "completed-sent-1",
        first_attempted_at: setup_time - 2.days, replay_deadline_at: setup_time - 2.days + 23.hours,
        attempt_number: 1, settled_at: setup_time - 2.days + 1.minute,
        attempt_approval_digest: "keep-digest-2",
        resolved_cutoff_at: setup_time - 1.day,
        dispatch_timing: { "first_eligible_utc_at" => (setup_time - 2.days).iso8601 }
      )
      sent_active_before = sent_on_active.reload.attributes
      sent_completed_before = sent_on_completed.reload.attributes

      unless skip_dates_enabled
        @setting.update!(features: @setting.features.merge("learning_skip_dates" => false))
      end

      dispatch_time = Time.utc(2027, 3, 16, 14, 5, 0)
      learner_context = SchoolContext.resolve(user: @learner, selector: @school.slug)
      render_for_learner = lambda do |occ, tmpl|
        recipient = CohortEmails::PreviewRecipients.new(@cohort.reload, context: learner_context, now: dispatch_time).find(@learner.id)
        CohortEmails::Preview.new(
          @cohort, school: @school, context: learner_context, setting: @setting.reload,
          template_key: tmpl.template_key, entry_key: nil, now: dispatch_time, approved_occurrence: occ.reload
        ).dispatch(recipient:, user: @learner)
      end
      before_renders = {
        fixed: render_for_learner.call(occ_fixed, t_fixed),
        event: render_for_learner.call(occ_event, t_event)
      }
      before_renders.each_value do |rendered|
        assert_includes rendered.fetch(:body), "/lessons/#{@lesson1.id}?cohort_id=#{@cohort.id}"
      end

      result = travel_to(setup_time + 1.hour) do
        CurriculumCopyForCohort.new(
          cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: @context
        ).copy!
      end
      refute result.already_copied

      @cohort.reload
      copied_mod1 = @cohort.curriculum.modules.find_by!(name: "Module One")
      copied_lesson1 = copied_mod1.lessons.find_by!(title: "Day 1 Lesson")
      refute_equal @mod1.id, copied_mod1.id
      refute_equal @lesson1.id, copied_lesson1.id

      # 1. Adjusted & frozen B1 dates preserved under remapped keys.
      remapped_slot0 = CohortLearningDateAdjustment.find_by!(
        school_id: @school.id, cohort_id: @cohort.id,
        schedule_item_key: CohortLearningDateAdjustment.module_slot_key(copied_mod1.id, 0)
      )
      assert_equal [ "2027-03-15", "2027-03-16", frozen_at ],
        [ remapped_slot0.nominal_value, remapped_slot0.effective_value, remapped_slot0.frozen_at ]

      remapped_lesson1 = CohortLearningDateAdjustment.find_by!(
        school_id: @school.id, cohort_id: @cohort.id,
        schedule_item_key: CohortLearningDateAdjustment.lesson_key(copied_lesson1.id)
      )
      assert_equal [ "2027-03-15", "2027-03-16", frozen_at ],
        [ remapped_lesson1.nominal_value, remapped_lesson1.effective_value, remapped_lesson1.frozen_at ]

      remapped_close = CohortLearningDateAdjustment.find_by!(
        school_id: @school.id, cohort_id: @cohort.id,
        schedule_item_key: CohortLearningDateAdjustment.week_close_key(copied_mod1.id, 1)
      )
      assert_equal close_before, remapped_close.attributes.slice("nominal_value", "effective_value", "frozen_at", "causes")

      # 2. Class template stays on source curriculum; cross-school records untouched.
      assert_equal @curriculum.id, class_template.reload.curriculum_id
      assert_equal other_curriculum.id, other_cohort.reload.curriculum_id
      assert_equal other_curriculum.id, other_template.reload.curriculum_id
      assert_equal CohortLearningDateAdjustment.module_slot_key(other_mod.id, 0), other_adj.reload.schedule_item_key
      assert_equal other_mod.id, other_config.reload.phase_bindings.dig("live", "start_anchor", "module_id")

      # 3. Sent history untouched; open occurrences stay active with remapped progress_modules.
      assert_equal sent_active_before, sent_on_active.reload.attributes
      assert_equal sent_completed_before, sent_on_completed.reload.attributes
      assert_equal "completed", occ_completed.reload.state
      assert_equal "active", occ_fixed.reload.state
      assert_equal "active", occ_event.reload.state
      assert_equal [ copied_mod1.id ], occ_fixed.message_snapshot.fetch("progress_modules")
      assert_equal [ copied_mod1.id ], occ_event.message_snapshot.fetch("progress_modules")
      assert_empty CohortEmailAttentionItem.where(cohort: @cohort)

      # 4. TimelineBuilder sees zero changes / no reapproval required.
      timeline = CohortEmails::TimelineBuilder.new(
        @cohort, school: @school, setting: @setting.reload, context: @context, admin: true, now: dispatch_time
      ).call
      assert_equal false, timeline.fetch(:needs_reapproval)
      assert_empty timeline.fetch(:changes)
      assert_empty timeline.fetch(:validation_errors)

      # 5. ApprovedInputs#matches_snapshot? passes for both fixed and event-trigger occurrences.
      inputs = CohortEmails::ApprovedInputs.new(
        @cohort, school: @school, setting: @setting, configuration: config.reload, context: @context, now: dispatch_time
      )
      [ [ occ_fixed, t_fixed ], [ occ_event, t_event ] ].each do |occ, tmpl|
        fields = inputs.field_names(tmpl, occ.message_snapshot.fetch("rules"))
        signers = occ.message_snapshot.fetch("signer_inputs").map(&:deep_symbolize_keys)
        assert inputs.matches_snapshot?(occ.message_snapshot, tmpl, signers, fields, source_kind: occ.source_kind),
          "Expected matches_snapshot? true for #{occ.source_kind}"
      end

      # 5b. Recipient-visible rendering before vs after equivalent copy: links resolve
      # to the copied lesson ID and all other text/metadata is byte-for-byte identical.
      { fixed: [ occ_fixed, t_fixed ], event: [ occ_event, t_event ] }.each do |label, (occ, tmpl)|
        before_copy = before_renders.fetch(label)
        after_copy = render_for_learner.call(occ, tmpl)
        assert_equal before_copy.fetch(:subject), after_copy.fetch(:subject)
        assert_equal before_copy.fetch(:signature), after_copy.fetch(:signature)
        assert_equal before_copy.fetch(:category), after_copy.fetch(:category)
        if before_copy.fetch(:preferences_url).nil?
          assert_nil after_copy.fetch(:preferences_url)
        else
          assert_equal before_copy.fetch(:preferences_url), after_copy.fetch(:preferences_url)
        end
        assert_includes after_copy.fetch(:body), "/lessons/#{copied_lesson1.id}?cohort_id=#{@cohort.id}"
        refute_includes after_copy.fetch(:body), "/lessons/#{@lesson1.id}?cohort_id=#{@cohort.id}"
        expected_body = before_copy.fetch(:body).gsub("/lessons/#{@lesson1.id}", "/lessons/#{copied_lesson1.id}")
        assert_equal expected_body, after_copy.fetch(:body)
      end

      # 6. Dispatcher sends the unsent approved mail with the effective date and copied first lesson link!
      receipts = run_dispatcher(at: dispatch_time)
      assert_equal 1, receipts.size, "Expected 1 receipt, delivery=#{del_fixed.reload.values_at(:state, :reason_code, :next_eligible_at).inspect}"
      assert_equal "accepted", del_fixed.reload.state
      html = @sent_payloads.sole.fetch("html")
      assert_includes html, "March 16, 2027"
      assert_includes html, "/lessons/#{copied_lesson1.id}?cohort_id=#{@cohort.id}"
    end
  end

  test "private curriculum copy reopens approved mail when a recipient-visible field like first_lesson_link changes on copy" do
    # Add a second published lesson on release_day 0 so unpublishing Day 1 Lesson
    # changes first_lesson_link without moving module_start (2027-03-15) or module_end (2027-03-17).
    @mod1.lessons.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, title: "Day 1 Alt Lesson",
      release_day: 0, position: 1, published: true
    )

    t_link = create_template("link-divergence",
      body: "Start here: {first_lesson_link}",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 },
      progress_scope: { "kind" => "phase", "phase_key" => "live" })
    config = CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "end_anchor" => { "kind" => "module_end", "module_id" => @mod1.id },
          "progress_module_ids" => [ @mod1.id ]
        }
      },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "link_mail", t_link ])
    )
    approval_time = @now - 1.day
    revision = approve_schedule!(at: approval_time)
    occ = materialize_occurrence!(revision, "link_mail", t_link, state: "active", at: approval_time)
    del = plan_delivery!(occ, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))

    render_time = Time.utc(2027, 3, 15, 14, 5, 0)
    learner_context = SchoolContext.resolve(user: @learner, selector: @school.slug)
    before_recipient = CohortEmails::PreviewRecipients.new(@cohort, context: learner_context, now: render_time).find(@learner.id)
    before_render = CohortEmails::Preview.new(
      @cohort, school: @school, context: learner_context, setting: @setting,
      template_key: t_link.template_key, entry_key: nil, now: render_time, approved_occurrence: occ
    ).dispatch(recipient: before_recipient, user: @learner)
    assert_includes before_render.fetch(:body), "/lessons/#{@lesson1.id}?cohort_id=#{@cohort.id}"

    cohort_id = @cohort.id
    CurriculumCopyForCohort.stage_hook = lambda do |stage|
      next unless stage == :learner_data

      copied_cohort = Cohort.find(cohort_id)
      copied_lesson1 = copied_cohort.curriculum.modules.find_by!(name: "Module One").lessons.find_by!(title: "Day 1 Lesson")
      copied_lesson1.update_columns(published: false)
    end
    # Remove enrollments so verify! doesn't reject our injected divergence before testing email review reopening.
    ModuleAssignment.where(enrollment_id: Enrollment.where(cohort_id: @cohort.id).select(:id)).delete_all
    Enrollment.where(cohort_id: @cohort.id).delete_all

    travel_to(approval_time + 1.hour) do
      CurriculumCopyForCohort.new(
        cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: @context
      ).copy!
    end

    @cohort.reload
    post_copy_phases = CohortEmails::ApprovedInputs.new(
      @cohort, school: @school, setting: @setting, configuration: config.reload, context: @context, now: render_time
    ).resolve_phases.fetch(:resolved_phases)
    assert_equal({ start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 3, 17) }, post_copy_phases.fetch("live"))

    assert_equal "review_required", occ.reload.state
    assert_equal "review_required", del.reload.state
    assert_equal "reapproval_required", del.reason_code
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, recipient_delivery_id: del.id, reason_code: "reapproval_required"
    )

    # Confirm the live post-copy render of first_lesson_link actually changed to the copied alt lesson.
    copied_mod1 = @cohort.curriculum.modules.find_by!(name: "Module One")
    copied_alt = copied_mod1.lessons.find_by!(title: "Day 1 Alt Lesson")
    new_enrollment = Enrollment.create!(
      school_id: @school.id, curriculum_id: @cohort.curriculum_id, cohort: @cohort, user: @learner, status: :active
    )
    ModuleAssignment.create!(
      school_id: @school.id, curriculum_id: @cohort.curriculum_id, enrollment: new_enrollment,
      curriculum_module: copied_mod1, unlocked: false
    )
    after_recipient = CohortEmails::PreviewRecipients.new(@cohort, context: learner_context, now: render_time).find(@learner.id)
    after_render = CohortEmails::Preview.new(
      @cohort, school: @school, context: @context, setting: @setting,
      template_key: nil, entry_key: "link_mail", now: render_time
    ).call(after_recipient)
    assert_includes after_render.fetch(:body), "/lessons/#{copied_alt.id}?cohort_id=#{@cohort.id}"
  end

  test "private curriculum copy reopens affected unsent mail when a milestone date changes while preserving unaffected mail and sent history" do
    t_live = create_template("changed-milestone",
      body: "Live starts {live_start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 })
    t_unaffected = create_template("stable-milestone",
      body: "Cohort starts {start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 1 },
      validity: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 5 })

    CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => { "label" => "Live", "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id } }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "live_mail", t_live ], [ "stable_mail", t_unaffected ])
    )

    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: setup_time)
    occ_live = materialize_occurrence!(revision, "live_mail", t_live, state: "active", at: setup_time)
    occ_stable = materialize_occurrence!(revision, "stable_mail", t_unaffected, state: "active", at: setup_time)
    del_live = plan_delivery!(occ_live, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))
    del_stable = plan_delivery!(occ_stable, @learner, eligible_at: Time.utc(2027, 3, 16, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 21, 4, 59, 0))
    sent_delivery = CohortEmailRecipientDelivery.create!(
      school: @school, occurrence: occ_live, recipient_user: @sent_learner,
      recipient_key: SecureRandom.hex(16), state: "accepted", provider_id: "copy-changed-sent-1",
      first_attempted_at: setup_time, replay_deadline_at: setup_time + 23.hours,
      attempt_number: 1, settled_at: setup_time + 1.minute,
      resolved_cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0),
      dispatch_timing: { "first_eligible_utc_at" => setup_time.iso8601 }
    )
    sent_before = sent_delivery.reload.attributes

    # Simulate a post-copy milestone shift right after :cohort (before email reconciliation at :references).
    cohort_id = @cohort.id
    CurriculumCopyForCohort.stage_hook = lambda do |stage|
      next unless stage == :cohort

      copied_cohort = Cohort.find(cohort_id)
      copied_mod1 = copied_cohort.curriculum.modules.find_by!(name: "Module One")
      CohortLearningDateAdjustment.create!(
        school_id: copied_cohort.school_id,
        cohort_id: copied_cohort.id,
        schedule_item_key: CohortLearningDateAdjustment.module_slot_key(copied_mod1.id, 0),
        nominal_value: "2027-03-15",
        effective_value: "2027-03-17"
      )
      # Keep learner progress verification consistent by avoiding enrollments? No — update lesson1 slot too?
      # Wait: verify! compares LearnerProgress before vs after, so remove enrollments before this test or shift only future unlocked date.
    end
    # Remove enrollments so verify! doesn't reject our injected date divergence before testing email review reopening.
    ModuleAssignment.where(enrollment_id: Enrollment.where(cohort_id: @cohort.id).select(:id)).delete_all
    Enrollment.where(cohort_id: @cohort.id).delete_all

    travel_to(setup_time + 1.hour) do
      CurriculumCopyForCohort.new(
        cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: @context
      ).copy!
    end

    assert_equal "review_required", occ_live.reload.state
    assert_equal [ "review_required", "reapproval_required" ], del_live.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, recipient_delivery_id: del_live.id, reason_code: "reapproval_required"
    )
    assert_equal "active", occ_stable.reload.state
    assert_equal "planned", del_stable.reload.state
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occ_stable.id)
    assert_equal sent_before, sent_delivery.reload.attributes
  end

  test "private curriculum copy reopens affected unsent mail when a bound module is unresolved while preserving unaffected mail and sent history" do
    t_live = create_template("unresolved-progress",
      body: "Progress check for {live_start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 },
      progress_scope: { "kind" => "phase", "phase_key" => "live" })
    t_unaffected = create_template("unaffected-mail",
      body: "Cohort starts {start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 1 },
      validity: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 5 })

    config = CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "progress_module_ids" => [ @mod1.id ]
        }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "live_mail", t_live ], [ "stable_mail", t_unaffected ])
    )

    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: setup_time)
    occ_live = materialize_occurrence!(revision, "live_mail", t_live, state: "active", at: setup_time)
    occ_stable = materialize_occurrence!(revision, "stable_mail", t_unaffected, state: "active", at: setup_time)
    del_live = plan_delivery!(occ_live, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))
    del_stable = plan_delivery!(occ_stable, @learner, eligible_at: Time.utc(2027, 3, 16, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 21, 4, 59, 0))
    sent_delivery = CohortEmailRecipientDelivery.create!(
      school: @school, occurrence: occ_live, recipient_user: @sent_learner,
      recipient_key: SecureRandom.hex(16), state: "accepted", provider_id: "copy-unresolved-sent-1",
      first_attempted_at: setup_time, replay_deadline_at: setup_time + 23.hours,
      attempt_number: 1, settled_at: setup_time + 1.minute,
      resolved_cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0),
      dispatch_timing: { "first_eligible_utc_at" => setup_time.iso8601 }
    )
    sent_before = sent_delivery.reload.attributes

    # Introduce an unmapped module ID into the phase's progress_module_ids before copy.
    broken_bindings = config.phase_bindings.deep_dup
    broken_bindings["live"]["progress_module_ids"] = [ @mod1.id, 999_999 ]
    config.update_columns(phase_bindings: broken_bindings)

    travel_to(setup_time + 1.hour) do
      CurriculumCopyForCohort.new(
        cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: @context
      ).copy!
    end

    assert_equal "review_required", occ_live.reload.state
    assert_equal [ "review_required", "reapproval_required" ], del_live.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, recipient_delivery_id: del_live.id, reason_code: "reapproval_required"
    )
    assert_equal "active", occ_stable.reload.state
    assert_equal "planned", del_stable.reload.state
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occ_stable.id)
    assert_equal sent_before, sent_delivery.reload.attributes
  end

  test "HTTP email_configuration resolves B1 effective dates with switch on and off and HTTP skip-date apply surfaces email attention items" do
    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    t_live = create_template("http-live",
      body: "Live starts {live_start_date} and ends {phase.live.end_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 })

    CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "end_anchor" => { "kind" => "module_end", "module_id" => @mod1.id }
        }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "http_live", t_live ])
    )

    revision = approve_schedule!(at: setup_time)
    occ = materialize_occurrence!(revision, "http_live", t_live, state: "active", at: setup_time)
    del = plan_delivery!(occ, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))

    travel_to(setup_time) do
      as_admin do |headers|
        post "/api/v1/learning_skip_dates/preview",
          headers: headers,
          params: { cohort_id: @cohort.id, add: [ { skip_on: "2027-03-15", label: "HTTP Holiday" } ] },
          as: :json
        assert_response :ok
        preview = response.parsed_body

        patch "/api/v1/learning_skip_dates",
          headers: headers,
          params: {
            cohort_id: @cohort.id,
            add: [ { skip_on: "2027-03-15", label: "HTTP Holiday" } ],
            fingerprint: preview.fetch("fingerprint"),
            cutoff_date: preview.fetch("cutoff_date")
          },
          as: :json
        assert_response :ok

        get "/api/v1/cohorts/#{@cohort.id}/email_attention_items", headers: headers
        assert_response :ok
        items = response.parsed_body.fetch("items")
        assert items.any? { |item| item["reason_code"] == "reapproval_required" && item["delivery_id"] == del.id }

        get "/api/v1/cohorts/#{@cohort.id}/email_configuration", headers: headers
        assert_response :ok
        assert_equal({ "start_date" => "2027-03-16", "end_date" => "2027-03-17" },
          response.parsed_body.dig("resolved_phases", "live"))

        @setting.update!(features: @setting.features.merge("learning_skip_dates" => false))

        get "/api/v1/cohorts/#{@cohort.id}/email_configuration", headers: headers
        assert_response :ok
        assert_equal({ "start_date" => "2027-03-16", "end_date" => "2027-03-17" },
          response.parsed_body.dig("resolved_phases", "live"))
      end
    end
  end

  test "private curriculum copy reopens mail bound to an unmapped module_start anchor and fences pending attempted digest changes" do
    t_broken = create_template("unmapped-anchor",
      body: "Broken start {phase.broken.start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "broken", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "broken", "offset_days" => 3 })
    t_attempt = create_template("attempted-progress",
      body: "Attempted lesson: {first_lesson_link}",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 },
      progress_scope: { "kind" => "phase", "phase_key" => "live" })

    config = CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "progress_module_ids" => [ @mod1.id ]
        },
        "broken" => {
          "label" => "Broken",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod2.id }
        }
      },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "broken_mail", t_broken ], [ "attempt_mail", t_attempt ])
    )

    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: setup_time)
    occ_broken = materialize_occurrence!(revision, "broken_mail", t_broken, state: "active", at: setup_time)
    occ_attempt = materialize_occurrence!(revision, "attempt_mail", t_attempt, state: "active", at: setup_time)
    del_broken = plan_delivery!(occ_broken, @learner, eligible_at: Time.utc(2027, 3, 22, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 26, 4, 59, 0))
    pre_copy_approval_digest = Digest::SHA256.hexdigest(
      JSON.generate([ occ_attempt.activation_version, nil, [ "approved-message", occ_attempt.message_snapshot.fetch("message_digest") ] ])
    )
    pending_attempt = CohortEmailRecipientDelivery.create!(
      school: @school, occurrence: occ_attempt, recipient_user: @sent_learner,
      recipient_key: SecureRandom.hex(16), state: "held",
      first_attempted_at: setup_time, replay_deadline_at: setup_time + 23.hours,
      attempt_number: 1, attempt_approval_digest: pre_copy_approval_digest,
      attempt_required_logistics: true, replay_body: '{"synthetic":true}',
      resolved_cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0),
      dispatch_timing: { "first_eligible_utc_at" => setup_time.iso8601 }
    )
    assert_equal pre_copy_approval_digest,
      CohortEmails::DeliveryAttempt.new(transport: @transport).send(:approval_digest, occ_attempt, pending_attempt)
    attempt_evidence = pending_attempt.reload.values_at(:first_attempted_at, :attempt_number, :replay_deadline_at, :attempt_approval_digest)

    # Point broken phase at an unmapped module ID before copy.
    broken_bindings = config.phase_bindings.deep_dup
    broken_bindings["broken"]["start_anchor"]["module_id"] = 888_888
    config.update_columns(phase_bindings: broken_bindings)

    travel_to(setup_time + 1.hour) do
      CurriculumCopyForCohort.new(
        cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: @context
      ).copy!
    end

    assert_equal "review_required", occ_broken.reload.state
    assert_equal [ "review_required", "reapproval_required" ], del_broken.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, recipient_delivery_id: del_broken.id, reason_code: "reapproval_required"
    )

    # Pending attempted delivery whose occurrence digest would change is fenced cleanly, preserving its attempt evidence.
    assert_equal "review_required", occ_attempt.reload.state
    assert_equal [ "failed", "reapproval_required" ], pending_attempt.reload.values_at(:state, :reason_code)
    assert_equal attempt_evidence, pending_attempt.values_at(:first_attempted_at, :attempt_number, :replay_deadline_at, :attempt_approval_digest)
  end

  test "legacy whole-phase phase-date digests still dispatch and reconcile when unchanged, and fail review when the date changes" do
    t_dispatch = create_template("legacy-dispatch",
      body: "Live starts {live_start_date} and ends {phase.live.end_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 3 })
    t_reconcile = create_template("legacy-reconcile",
      body: "Reminder: live starts {live_start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 1 },
      validity: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 4 })
    t_changed = create_template("legacy-changed",
      body: "Changed start {live_start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 3 })

    config = CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "end_anchor" => { "kind" => "module_end", "module_id" => @mod1.id }
        }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "legacy_dispatch", t_dispatch ], [ "legacy_reconcile", t_reconcile ], [ "legacy_changed", t_changed ])
    )

    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: setup_time)
    inputs = CohortEmails::ApprovedInputs.new(
      @cohort, school: @school, setting: @setting, configuration: config.reload, context: @context, now: setup_time
    )

    # Rewrite revision entries to the pre-#560 whole-phase digest format.
    templates_by_key = { "legacy_dispatch" => t_dispatch, "legacy_reconcile" => t_reconcile, "legacy_changed" => t_changed }
    legacy_entries = revision.schedule_snapshot.fetch("entries").map do |entry|
      tmpl = templates_by_key.fetch(entry.fetch("sequence_entry_key"))
      rules = entry.fetch("rules")
      fields = inputs.field_names(tmpl, rules)
      signers = entry.fetch("signer_inputs").map(&:deep_symbolize_keys)
      legacy_field_inputs = inputs.field_inputs(tmpl, fields, rules, signers:, legacy_phase_dates: true)
      legacy_msg = inputs.message_digest_for(tmpl, rules, signers, fields, entry["progress_modules"], legacy_phase_dates: true)
      refute_equal entry.fetch("message_digest"), legacy_msg
      legacy_material = CohortEmails::ApprovedInputs.digest(
        template_version_id: entry["template_version_id"], rules: rules,
        target_date: entry["target_date"], cutoff_date: entry["cutoff_date"],
        school_time_zone: entry["school_time_zone"], send_window: entry["send_window"],
        quiet_window: entry["quiet_window"], cohort_delivery: entry["cohort_delivery"],
        signer_inputs: entry["signer_inputs"], fields: legacy_field_inputs,
        progress_modules: entry["progress_modules"], bound_session: entry["bound_session"]
      )
      entry.merge("message_digest" => legacy_msg, "material_digest" => legacy_material)
    end
    revision.update_columns(schedule_snapshot: revision.schedule_snapshot.merge("entries" => legacy_entries))

    occ_dispatch = materialize_occurrence!(revision.reload, "legacy_dispatch", t_dispatch, state: "active", at: setup_time)
    del_dispatch = plan_delivery!(occ_dispatch, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))

    occ_reconcile = materialize_occurrence!(revision, "legacy_reconcile", t_reconcile, state: "completed", at: setup_time)
    attempted_reconcile = CohortEmailRecipientDelivery.create!(
      school: @school, occurrence: occ_reconcile, recipient_user: @sent_learner,
      recipient_key: SecureRandom.hex(16), state: "held",
      first_attempted_at: setup_time, replay_deadline_at: setup_time + 23.hours,
      attempt_number: 1, attempt_required_logistics: true, replay_body: '{"example":"legacy"}',
      resolved_cutoff_at: Time.utc(2027, 3, 20, 4, 59, 0),
      dispatch_timing: { "first_eligible_utc_at" => setup_time.iso8601 }
    )

    # 1. Unchanged legacy snapshot verifies and dispatches without spurious re-review.
    dispatch_time = Time.utc(2027, 3, 15, 14, 5, 0)
    dispatch_inputs = CohortEmails::ApprovedInputs.new(
      @cohort, school: @school, setting: @setting, configuration: config.reload, context: @context, now: dispatch_time
    )
    dispatch_fields = dispatch_inputs.field_names(t_dispatch, occ_dispatch.message_snapshot.fetch("rules"))
    dispatch_signers = occ_dispatch.message_snapshot.fetch("signer_inputs").map(&:deep_symbolize_keys)
    assert dispatch_inputs.matches_snapshot?(
      occ_dispatch.message_snapshot, t_dispatch, dispatch_signers, dispatch_fields, source_kind: occ_dispatch.source_kind
    )
    receipts = run_dispatcher(at: dispatch_time)
    assert_equal 1, receipts.size
    assert_equal "accepted", del_dispatch.reload.state

    # 2. ScheduleReconciler treats unchanged legacy copy on an attempted delivery as unchanged.
    attempted_before = attempted_reconcile.reload.attributes
    @cohort.update!(end_date: Date.new(2027, 5, 5))
    approve_schedule!(at: setup_time + 1.hour)
    assert_equal attempted_before, attempted_reconcile.reload.attributes

    # 3. Changed-date control: legacy snapshot MUST fail matches_snapshot? and dispatch review gate when bound date shifts.
    new_revision = CohortEmailScheduleRevision.active.find_by!(school: @school, cohort: @cohort)
    changed_entry = legacy_entries.find { |item| item["sequence_entry_key"] == "legacy_changed" }
    updated_entries = new_revision.schedule_snapshot.fetch("entries").map do |entry|
      entry["sequence_entry_key"] == "legacy_changed" ? changed_entry : entry
    end
    new_revision.update_columns(schedule_snapshot: new_revision.schedule_snapshot.merge("entries" => updated_entries))

    occ_changed = materialize_occurrence!(new_revision.reload, "legacy_changed", t_changed, state: "active", at: setup_time)
    del_changed = plan_delivery!(occ_changed, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))

    CohortLearningDateAdjustment.create!(
      school: @school, cohort: @cohort,
      schedule_item_key: CohortLearningDateAdjustment.module_slot_key(@mod1.id, 0),
      nominal_value: "2027-03-15", effective_value: "2027-03-16"
    )
    shifted_inputs = CohortEmails::ApprovedInputs.new(
      @cohort.reload, school: @school, setting: @setting, configuration: config.reload, context: @context, now: dispatch_time
    )
    changed_fields = shifted_inputs.field_names(t_changed, occ_changed.message_snapshot.fetch("rules"))
    changed_signers = occ_changed.message_snapshot.fetch("signer_inputs").map(&:deep_symbolize_keys)
    refute shifted_inputs.matches_snapshot?(
      occ_changed.message_snapshot, t_changed, changed_signers, changed_fields, source_kind: occ_changed.source_kind
    )

    @sent_payloads.clear
    receipts_after = run_dispatcher(at: dispatch_time)
    assert_empty receipts_after
    assert_empty @sent_payloads
    assert_equal [ "review_required", "reapproval_required" ], del_changed.reload.values_at(:state, :reason_code)
  end

  test "holiday shift holds out-of-horizon unmaterialized fixed mail for review while letting unaffected future mail plan normally" do
    t_affected = create_template("future-affected",
      body: "Module 2 starts {phase.second.start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "second", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "second", "offset_days" => 3 })
    t_unaffected = create_template("future-unaffected",
      body: "Check-in ten days after {start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 10 },
      validity: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 13 })

    CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "second" => { "label" => "Second", "start_anchor" => { "kind" => "module_start", "module_id" => @mod2.id } }
      },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "future_affected", t_affected ], [ "future_unaffected", t_unaffected ])
    )

    approval_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: approval_time)
    assert_empty CohortEmailOccurrence.where(cohort: @cohort), "Both entries start outside the 48h planner horizon"

    # Shift @mod2 module_start (Mar 22 -> Mar 23), >48h out from Mar 13.
    travel_to(approval_time) do
      apply_skip_date!(skip_on: "2027-03-22", label: "Week 2 Holiday", now: approval_time)
    end

    entries_by_key = revision.reload.schedule_snapshot.fetch("entries").index_by { |e| e.fetch("sequence_entry_key") }
    assert_equal true, entries_by_key.fetch("future_affected")["review_required"]
    assert_nil entries_by_key.fetch("future_unaffected")["review_required"]

    affected_occ = CohortEmailOccurrence.find_by!(
      school: @school, cohort: @cohort, template_key: t_affected.template_key, occurrence_key: "entry:future_affected"
    )
    assert_equal "review_required", affected_occ.state
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, occurrence_id: affected_occ.id, reason_code: "reapproval_required"
    )
    refute CohortEmailOccurrence.exists?(
      school: @school, cohort: @cohort, template_key: t_unaffected.template_key, occurrence_key: "entry:future_unaffected"
    )

    # Planner entering future_affected's 48h horizon must NOT materialize deliveries or clear review_required.
    run_planner(at: Time.utc(2027, 3, 21, 14, 0, 0))
    assert_equal "review_required", affected_occ.reload.state
    assert_empty CohortEmailRecipientDelivery.where(occurrence_id: affected_occ.id)

    # Planner entering future_unaffected's 48h horizon plans it normally.
    run_planner(at: Time.utc(2027, 3, 24, 14, 0, 0))
    unaffected_occ = CohortEmailOccurrence.find_by!(
      school: @school, cohort: @cohort, template_key: t_unaffected.template_key, occurrence_key: "entry:future_unaffected"
    )
    assert_equal "active", unaffected_occ.state
    assert CohortEmailRecipientDelivery.exists?(occurrence_id: unaffected_occ.id, recipient_user_id: @learner.id, state: "planned")
  end

  test "non-equivalent curriculum copy holds unmaterialized stale fixed mail for review while keeping equivalent future mail active" do
    t_equiv = create_template("copy-future-equiv",
      body: "Module 1 follow-up for {live_start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 8 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 11 },
      progress_scope: { "kind" => "phase", "phase_key" => "live" })
    t_stale = create_template("copy-future-stale",
      body: "Module 2 starts {phase.stale.start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "stale", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "stale", "offset_days" => 3 })

    config = CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "progress_module_ids" => [ @mod1.id ]
        },
        "stale" => {
          "label" => "Stale",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod2.id }
        }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "future_equiv", t_equiv ], [ "future_stale", t_stale ])
    )

    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: setup_time)
    assert_empty CohortEmailOccurrence.where(cohort: @cohort)

    broken_bindings = config.phase_bindings.deep_dup
    broken_bindings["stale"]["start_anchor"]["module_id"] = 777_777
    config.update_columns(phase_bindings: broken_bindings)

    travel_to(setup_time + 1.hour) do
      CurriculumCopyForCohort.new(
        cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: @context
      ).copy!
    end

    @cohort.reload
    copied_mod1 = @cohort.curriculum.modules.find_by!(name: "Module One")
    entries_by_key = revision.reload.schedule_snapshot.fetch("entries").index_by { |e| e.fetch("sequence_entry_key") }
    assert_equal true, entries_by_key.fetch("future_stale")["review_required"]
    assert_nil entries_by_key.fetch("future_equiv")["review_required"]
    assert_equal [ copied_mod1.id ], entries_by_key.fetch("future_equiv").fetch("progress_modules")

    stale_occ = CohortEmailOccurrence.find_by!(
      school: @school, cohort: @cohort, template_key: t_stale.template_key, occurrence_key: "entry:future_stale"
    )
    assert_equal "review_required", stale_occ.state
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, occurrence_id: stale_occ.id, reason_code: "reapproval_required"
    )

    # Planner inside both horizons skips stale entry and plans equivalent entry normally.
    run_planner(at: Time.utc(2027, 3, 22, 14, 0, 0))
    assert_equal "review_required", stale_occ.reload.state
    assert_empty CohortEmailRecipientDelivery.where(occurrence_id: stale_occ.id)

    equiv_occ = CohortEmailOccurrence.find_by!(
      school: @school, cohort: @cohort, template_key: t_equiv.template_key, occurrence_key: "entry:future_equiv"
    )
    assert_equal "active", equiv_occ.state
    assert CohortEmailRecipientDelivery.exists?(occurrence_id: equiv_occ.id, recipient_user_id: @learner.id, state: "planned")
  end

  test "curriculum copy reopens pre-existing occurrence whose stored target_date disagrees with post-copy resolution while preserving event trigger nil target" do
    t_fixed = create_template("stale-stored-target",
      body: "Wrap up on {phase.live.end_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_end", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_end", "phase_key" => "live", "offset_days" => 3 })
    t_event = create_template("valid-event-trigger",
      body: "Welcome! Live starts {live_start_date}.",
      trigger: { "kind" => "first_enrollment" },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 5 })

    CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "end_anchor" => { "kind" => "module_end", "module_id" => @mod1.id }
        }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "fixed_mail", t_fixed ], [ "event_mail", t_event ])
    )

    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: setup_time)
    occ_fixed = materialize_occurrence!(revision, "fixed_mail", t_fixed, state: "active", at: setup_time)
    occ_event = materialize_occurrence!(revision, "event_mail", t_event, state: "active", source_kind: "event_trigger", at: setup_time)
    del_fixed = plan_delivery!(occ_fixed, @learner, eligible_at: Time.utc(2027, 3, 19, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 21, 4, 59, 0))

    # Simulate a pre-#560 approval that stored Friday 2027-03-19 even though published lessons end Wednesday 2027-03-17.
    stale_snapshot = occ_fixed.message_snapshot.merge("target_date" => "2027-03-19")
    occ_fixed.update_columns(message_snapshot: stale_snapshot, anchor_date: Date.new(2027, 3, 19))
    assert_nil occ_event.message_snapshot["target_date"]

    travel_to(setup_time + 1.hour) do
      CurriculumCopyForCohort.new(
        cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: @context
      ).copy!
    end

    assert_equal "review_required", occ_fixed.reload.state
    assert_equal [ "review_required", "reapproval_required" ], del_fixed.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, recipient_delivery_id: del_fixed.id, reason_code: "reapproval_required"
    )
    assert_equal "active", occ_event.reload.state
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occ_event.id)
  end

  test "concurrent office-hour edit during equivalent curriculum copy routes affected mail to review without certifying changed session inputs" do
    @setting.update!(features: @setting.features.merge("office_hours" => true))
    office_hour = OfficeHour.create!(
      school_id: @school.id, cohort: @cohort, created_by: @admin,
      title: "Weekly Office Hours", event_kind: :office_hours, recurrence: :weekly,
      starts_at: Time.utc(2027, 3, 16, 15, 0, 0), ends_at: Time.utc(2027, 3, 16, 16, 0, 0),
      meeting_url: "https://meet.example.test/oh", timezone: "America/Chicago"
    )

    t_oh = create_template("oh-and-lesson",
      body: "Office hours: {office_hours}. Start here: {first_lesson_link}",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 },
      progress_scope: { "kind" => "phase", "phase_key" => "live" })
    t_plain = create_template("plain-lesson",
      body: "Start here: {first_lesson_link}",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 3 },
      progress_scope: { "kind" => "phase", "phase_key" => "live" })

    CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id },
          "progress_module_ids" => [ @mod1.id ]
        }
      },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "oh_mail", t_oh ], [ "plain_mail", t_plain ])
    )

    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    revision = approve_schedule!(at: setup_time)
    occ_oh = materialize_occurrence!(revision, "oh_mail", t_oh, state: "active", at: setup_time)
    occ_plain = materialize_occurrence!(revision, "plain_mail", t_plain, state: "active", at: setup_time)
    del_oh = plan_delivery!(occ_oh, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))
    del_plain = plan_delivery!(occ_plain, @learner, eligible_at: Time.utc(2027, 3, 15, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 19, 4, 59, 0))
    oh_digest_before = occ_oh.message_snapshot.fetch("message_digest")

    CurriculumCopyForCohort.stage_hook = lambda do |stage|
      next unless stage == :content

      office_hour.update_columns(
        starts_at: Time.utc(2027, 3, 16, 17, 0, 0),
        ends_at: Time.utc(2027, 3, 16, 18, 0, 0)
      )
    end

    travel_to(setup_time + 1.hour) do
      CurriculumCopyForCohort.new(
        cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: @context
      ).copy!
    end

    assert_equal "review_required", occ_oh.reload.state
    assert_equal oh_digest_before, occ_oh.message_snapshot.fetch("message_digest"),
      "Copy must not recompute approved digest over unreviewed office-hour edits"
    assert_equal [ "review_required", "reapproval_required" ], del_oh.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, recipient_delivery_id: del_oh.id, reason_code: "reapproval_required"
    )

    assert_equal "active", occ_plain.reload.state
    assert_equal "planned", del_plain.reload.state
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occ_plain.id)
  end

  test "end-only holiday shift making phase dates contradictory reopens start-only mail in the same transaction" do
    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    # Add Wednesday holiday so @mod1 module_end shifts from 2027-03-17 to 2027-03-18.
    travel_to(setup_time) do
      apply_skip_date!(skip_on: "2027-03-17", label: "Midweek Holiday", now: setup_time)
    end
    skip_date = LearningSkipDate.find_by!(school_id: @school.id, skip_on: Date.new(2027, 3, 17))

    t_start_only = create_template("contradictory-start",
      body: "Live starts {live_start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 1 },
      validity: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 5 })

    CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "date", "date" => "2027-03-18" },
          "end_anchor" => { "kind" => "module_end", "module_id" => @mod1.id }
        }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "start_only", t_start_only ])
    )

    revision = approve_schedule!(at: setup_time)
    occ_start = materialize_occurrence!(revision, "start_only", t_start_only, state: "active", at: setup_time)
    del_start = plan_delivery!(occ_start, @learner, eligible_at: Time.utc(2027, 3, 16, 14, 0, 0), cutoff_at: Time.utc(2027, 3, 21, 4, 59, 0))

    # Remove the Wednesday holiday -> module_end moves back to 2027-03-17 (< start_anchor 2027-03-18),
    # making phase "live" contradictory even though start_anchor itself did not change.
    travel_to(setup_time + 1.hour) do
      service = LearningSkipDateBatchService.new(context: @context, now: setup_time + 1.hour)
      preview = service.preview(cohort_id: @cohort.id, remove_ids: [ skip_date.id ])
      service.apply!(
        cohort_id: @cohort.id,
        remove_ids: [ skip_date.id ],
        fingerprint: preview.fetch(:fingerprint),
        cutoff_date: preview.fetch(:cutoff_date),
        confirm_shortening: true,
        actor: @admin
      )
    end

    assert_equal "review_required", occ_start.reload.state
    assert_equal [ "review_required", "reapproval_required" ], del_start.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, recipient_delivery_id: del_start.id, reason_code: "reapproval_required"
    )
  end

  test "an unused end-date change preserves approved start-only class-template mail" do
    at = Time.utc(2027, 3, 13, 14)
    revision, template = approve_self_paced_start_only_mail!(at:, start_date: "2027-03-17")
    occurrence = materialize_occurrence!(revision, "start_only", template, state: "active", at:)
    delivery = plan_delivery!(occurrence, @learner, eligible_at: at + 4.days, cutoff_at: at + 8.days)

    ApplicationRecord.transaction do
      @school.lock!
      @cohort.lock!
      @mod1.lessons.find(@lesson2.id).update!(release_day: 1)
      CohortEmails::EffectiveDateObserver.call(
        cohort: @cohort, changed_module_boundaries: [ [ @mod1.id, "module_end" ] ],
        school: @school, setting: @setting, context: @context, now: at + 1.hour
      )
    end
    assert_operator resolved_live_phase.fetch(:end_date), :<, Date.iso8601("2027-03-17")

    assert_equal "active", occurrence.reload.state
    assert_equal "planned", delivery.reload.state
    assert_empty CohortEmailAttentionItem.open.where(cohort: @cohort)
  end

  test "equivalent curriculum copy preserves approved start-only class-template mail with an unused reversed end" do
    at = Time.utc(2027, 3, 13, 14)
    revision, template = approve_self_paced_start_only_mail!(at:, start_date: "2027-03-18")
    assert_operator resolved_live_phase.fetch(:end_date), :<, Date.iso8601("2027-03-18")
    occurrence = materialize_occurrence!(revision, "start_only", template, state: "active", at:)
    delivery = plan_delivery!(occurrence, @learner, eligible_at: at + 5.days, cutoff_at: at + 8.days)
    original_snapshot = occurrence.message_snapshot

    travel_to(at + 1.hour) do
      CurriculumCopyForCohort.new(
        cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: @context
      ).copy!
    end

    assert_not_equal @curriculum.id, @cohort.reload.curriculum_id
    assert_equal "active", occurrence.reload.state
    assert_equal original_snapshot, occurrence.message_snapshot
    assert_equal "planned", delivery.reload.state
    assert_empty CohortEmailAttentionItem.open.where(cohort: @cohort)
  end

  test "learner enrolling while a first_enrollment welcome entry is held gets review_required mail that sends after reapproval" do
    setup_time = Time.utc(2027, 3, 13, 14, 0, 0)
    t_welcome = create_template("held-welcome",
      body: "Welcome! Live starts {live_start_date}.",
      trigger: { "kind" => "first_enrollment" },
      validity: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 5 })

    CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort,
      phase_bindings: {
        "live" => { "label" => "Live", "start_anchor" => { "kind" => "module_start", "module_id" => @mod1.id } }
      },
      field_alias_bindings: { "live_start_date" => "live" },
      send_window_override: default_window,
      sequence_overrides: sequence_for([ "welcome_mail", t_welcome ])
    )

    revision = approve_schedule!(at: setup_time)

    # Shift @mod1 start from 2027-03-15 -> 2027-03-16 before any learner triggers the welcome email.
    hold_time = Time.utc(2027, 3, 13, 15, 0, 0)
    travel_to(hold_time) do
      apply_skip_date!(skip_on: "2027-03-15", label: "Day 1 Holiday", now: hold_time)
    end

    held_entry = revision.reload.schedule_snapshot.fetch("entries").find { |item| item["sequence_entry_key"] == "welcome_mail" }
    assert_equal true, held_entry["review_required"]
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, dedupe_key: "reapproval_required:entry:welcome_mail", reason_code: "reapproval_required"
    )

    # A new learner enrolls during the hold.
    enroll_time = Time.utc(2027, 3, 14, 14, 0, 0)
    in_hold_learner = create_user("in-hold-welcome-#{SecureRandom.hex(4)}", @school, role: "student")
    key_ring = CohortEmails::RecipientKey.new(JSON.generate(current: "k1", keys: { k1: "a" * 64 }))
    trigger = nil
    ApplicationRecord.transaction do
      enrollment = Enrollment.create!(user: in_hold_learner, cohort: @cohort, school_id: @school.id, enrolled_at: enroll_time)
      trigger = CohortEmails::TriggerRecorder.record_first_enrollment!(
        enrollment: enrollment, cohort: @cohort, user: in_hold_learner, clock: -> { enroll_time }, key_ring: key_ring
      )
    end

    # Planner runs during the hold: creates a review_required occurrence & delivery + open attention item,
    # and does NOT send while unapproved.
    run_planner(at: enroll_time + 5.minutes)
    assert_equal true, trigger.reload.planned

    occ = CohortEmailOccurrence.find_by!(
      school: @school, cohort: @cohort, sequence_entry_key: "welcome_mail",
      occurrence_key: "entry:welcome_mail:trigger:#{trigger.id}"
    )
    assert_equal "review_required", occ.state
    del = CohortEmailRecipientDelivery.find_by!(school: @school, occurrence: occ, recipient_user: in_hold_learner)
    assert_equal [ "review_required", "reapproval_required" ], del.values_at(:state, :reason_code)
    assert_nil del.next_eligible_at
    assert CohortEmailAttentionItem.open.exists?(
      cohort: @cohort, occurrence_id: occ.id, reason_code: "reapproval_required"
    )

    receipts_while_held = run_dispatcher(at: Time.utc(2027, 3, 15, 12, 5, 0))
    assert_empty receipts_while_held
    assert_equal "review_required", del.reload.state

    # Admin reapproves -> occurrence & delivery activate with fresh timing, attention resolves,
    # and the learner receives the welcome mail with the updated March 16, 2027 date.
    reapprove_time = Time.utc(2027, 3, 15, 13, 0, 0)
    approve_schedule!(at: reapprove_time)

    assert_equal "planned", occ.reload.state
    assert_equal "planned", del.reload.state
    assert_nil del.reason_code
    assert_not_nil del.next_eligible_at
    assert_empty CohortEmailAttentionItem.open.where(cohort: @cohort, reason_code: "reapproval_required")

    dispatch_time = [ del.next_eligible_at + 1.minute, Time.utc(2027, 3, 15, 14, 5, 0) ].max
    receipts = run_dispatcher(at: dispatch_time)
    assert_equal 1, receipts.size
    assert_equal "accepted", del.reload.state
    assert_includes @sent_payloads.sole.fetch("html"), "March 16, 2027"
  end

  test "CSG-shaped cohort without email configuration succeeds with zero writes to cohort_email tables on skip-date apply and curriculum copy" do
    @setting.update!(features: @setting.features.merge("cohort_emails" => false))
    assert_equal 0, CohortEmailConfiguration.where(cohort: @cohort).count
    assert_equal 0, CohortEmailScheduleRevision.where(cohort: @cohort).count
    assert_equal 0, CohortEmailOccurrence.where(cohort: @cohort).count

    email_writes = []
    callback = lambda do |_name, _start, _finish, _id, payload|
      sql = payload[:sql].to_s
      if sql.match?(/\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+"?cohort_email_/i)
        email_writes << sql
      end
    end

    now = Time.utc(2027, 3, 13, 14, 0, 0)
    copy_result = nil
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      travel_to(now) do
        apply_skip_date!(skip_on: "2027-03-15", label: "CSG Holiday", now: now)
        copy_result = CurriculumCopyForCohort.new(
          cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: @context
        ).copy!
      end
    end

    refute copy_result.already_copied
    @cohort.reload
    refute_equal @curriculum.id, @cohort.curriculum_id
    copied_mod1 = @cohort.curriculum.modules.find_by!(name: "Module One")
    remapped = CohortLearningDateAdjustment.find_by!(
      school_id: @school.id, cohort_id: @cohort.id,
      schedule_item_key: CohortLearningDateAdjustment.module_slot_key(copied_mod1.id, 0)
    )
    assert_equal "2027-03-16", remapped.effective_value

    assert_empty email_writes, "Expected zero SQL writes to cohort_email_* tables, got: #{email_writes.inspect}"
    assert_equal 0, CohortEmailConfiguration.where(cohort: @cohort).count
    assert_equal 0, CohortEmailScheduleRevision.where(cohort: @cohort).count
    assert_equal 0, CohortEmailOccurrence.where(cohort: @cohort).count
    assert_equal 0, CohortEmailRecipientDelivery.where(school: @school).count
    assert_equal 0, CohortEmailAttentionItem.where(cohort: @cohort).count
  end

  private

  def as_admin
    headers = { "X-School-Slug" => @school.slug, "Authorization" => "Bearer test_token" }
    ClerkAuth.stub(:verify, { "sub" => @admin.clerk_id, "email" => @admin.email }) { yield headers }
  end

  def create_user(key, school, role:)
    user = User.create!(clerk_id: "b1-int-#{key}", email: "#{key}@example.test", role: role == "observer" ? "student" : role, first_name: "Learner")
    school.school_memberships.create!(user: user, role: role, state: "active")
    @users << user
    user
  end

  def default_window
    { "weekdays" => %w[monday tuesday wednesday thursday friday], "start_minute" => 540, "end_minute" => 600 }
  end

  def create_template(key, body:, trigger:, validity:, progress_scope: nil)
    rules = {
      "category" => "required_logistics",
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => false, "progress_filter" => nil },
      "trigger" => trigger,
      "validity" => validity,
      "late_joiner_policy" => "skip",
      "recipient_local_send_window" => false,
      "signer_role_key" => CohortEmails::SignerResolver::SCHOOL_ROLE,
      "fields" => {},
      "variants" => []
    }
    rules["progress_scope"] = progress_scope if progress_scope
    CohortEmailTemplateVersion.create!(
      school: @school, template_key: key, version: 1, name: key.humanize,
      subject: "Subject #{key}", body: body, rules: rules
    )
  end

  def sequence_for(*pairs)
    {
      "mode" => "custom",
      "omitted_keys" => [],
      "entries" => pairs.map do |entry_key, template|
        {
          "key" => entry_key,
          "template_key" => template.template_key,
          "template_version_id" => template.id,
          "variant_overrides" => {}
        }
      end
    }
  end

  def approve_self_paced_start_only_mail!(at:, start_date:)
    template = create_template("self-paced-start-only",
      body: "Live starts {live_start_date}.",
      trigger: { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
      validity: { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 10 })
    bindings = {
      "live" => {
        "label" => "Live",
        "start_anchor" => { "kind" => "date", "date" => start_date },
        "end_anchor" => { "kind" => "module_end", "module_id" => @mod1.id }
      }
    }
    @cohort.update!(course_delivery: "self_paced",
      class_setup_snapshot: { "applied_defaults" => { "cohort_email" => { "phase_bindings" => bindings } } })
    CohortEmailConfiguration.create!(
      school: @school, cohort: @cohort, phase_bindings: bindings,
      field_alias_bindings: { "live_start_date" => "live" }, send_window_override: default_window,
      sequence_overrides: sequence_for([ "start_only", template ])
    )
    [ approve_schedule!(at:), template ]
  end

  def resolved_live_phase
    inputs = CohortEmails::ApprovedInputs.new(@cohort, school: @school, setting: @setting,
      configuration: CohortEmailConfiguration.find_by!(cohort: @cohort), context: @context, now: Time.current)
    inputs.resolve_phases.fetch(:resolved_phases).fetch("live")
  end

  def approve_schedule!(at:)
    travel_to(at) do
      timeline = CohortEmails::TimelineBuilder.new(
        @cohort, school: @school, setting: @setting.reload, context: @context, admin: true, now: at
      ).call
      assert_empty timeline.fetch(:validation_errors), "Unexpected timeline errors: #{timeline.fetch(:validation_errors).inspect}"
      CohortEmails::ScheduleApprover.new(@cohort.id, actor: @admin, context: @context).approve!(
        fingerprint: timeline.fetch(:draft_fingerprint),
        activation_version: timeline.fetch(:activation_version),
        acknowledge: true
      )
    end
    CohortEmailScheduleRevision.active.find_by!(school: @school, cohort: @cohort)
  end

  def materialize_occurrence!(revision, entry_key, template, state:, at:, source_kind: "fixed_schedule")
    entry = revision.schedule_snapshot.fetch("entries").find { |item| item.fetch("sequence_entry_key") == entry_key }
    target = entry["target_date"] ? Date.iso8601(entry["target_date"]) : nil
    cutoff = entry["cutoff_date"] ? Date.iso8601(entry["cutoff_date"]).end_of_day.utc : at + 5.days
    CohortEmailOccurrence.create!(
      school: @school, cohort: @cohort, schedule_revision: revision, template_version: template,
      template_key: template.template_key, sequence_entry_key: entry_key,
      occurrence_key: "entry:#{entry_key}", source_kind: source_kind, source_key: entry_key,
      activation_version: revision.activation_version, state: state,
      anchor_date: target, scheduled_at: target ? CohortEmails::TimelineDates.fixed_planning_at(target) : at,
      expires_at: cutoff, message_snapshot: entry
    )
  end

  def plan_delivery!(occurrence, user, eligible_at:, cutoff_at:)
    CohortEmailRecipientDelivery.create!(
      school: @school, occurrence: occurrence, recipient_user: user,
      recipient_key: SecureRandom.hex(16), state: "planned",
      next_eligible_at: eligible_at, resolved_cutoff_at: cutoff_at,
      dispatch_timing: {
        "first_eligible_utc_at" => eligible_at.iso8601,
        "send_zone" => @school.time_zone,
        "school_zone" => @school.time_zone,
        "local_target_date" => eligible_at.in_time_zone(@school.time_zone).to_date.iso8601,
        "window_rule" => default_window
      }
    )
  end

  def apply_skip_date!(skip_on:, label:, now:)
    service = LearningSkipDateBatchService.new(context: @context, now: now)
    preview = service.preview(cohort_id: @cohort.id, add: [ { skip_on: skip_on, label: label } ])
    service.apply!(
      cohort_id: @cohort.id,
      add: [ { skip_on: skip_on, label: label } ],
      fingerprint: preview.fetch(:fingerprint),
      cutoff_date: preview.fetch(:cutoff_date),
      actor: @admin
    )
  end

  def run_dispatcher(at:)
    dispatcher = CohortEmails::Dispatcher.new(
      transport: @transport,
      clock: -> { at },
      monotonic: -> { @elapsed },
      sleeper: ->(seconds) { @elapsed += seconds }
    )
    dispatcher.call(school_id: @school.id, run_maintenance: false)
  end

  def run_planner(at:)
    key_ring = CohortEmails::RecipientKey.new(JSON.generate(current: "k1", keys: { k1: "a" * 64 }))
    CohortEmails::Planner.new(clock: -> { at }, key_ring: key_ring).call(school_id: @school.id)
  end
end
