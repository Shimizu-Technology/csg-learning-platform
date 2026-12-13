require "test_helper"
require_relative "../../support/row_lock_race_helpers"

class CohortEmails::ScheduleApproverConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  setup do
    @threads = []
    @old_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @old_sender = ENV["RESEND_FROM_EMAIL"]
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    @school = School.create!(slug: "approval-race-#{SecureRandom.hex(4)}", name: "Race School", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true },
      cohort_email_reply_to: "help@example.test")
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Race curriculum")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Race cohort", start_date: Date.new(2027, 3, 15))
    @actor = User.create!(clerk_id: "approval-race", email: "approval-race@example.test", role: :admin)
    @school.school_memberships.create!(user: @actor, role: :admin, state: :active)
    @context = SchoolContext.for_school(@actor, @school.id)
    @template = CohortEmailTemplateVersion.create!(school: @school, name: "Welcome", template_key: "welcome", version: 1,
      subject: "Welcome", body: "Welcome to the cohort", rules: {
        "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 }
      })
    CohortEmailConfiguration.create!(school: @school, cohort: @cohort, sequence_overrides: {
      "mode" => "custom", "omitted_keys" => [], "entries" => [
        { "key" => "welcome", "template_key" => "welcome", "template_version_id" => @template.id, "variant_overrides" => {} }
      ]
    })
  end

  teardown do
    finish_test_threads(@threads)
    if @school
      CohortEmailAttentionItem.where(school_id: @school.id).delete_all
      CohortEmailRecipientDelivery.where(school_id: @school.id).delete_all
      CohortEmailOccurrence.where(school_id: @school.id).delete_all
      CohortEmailScheduleRevision.where(school_id: @school.id).delete_all
      CohortEmailConfiguration.where(school_id: @school.id).delete_all
      CohortEmailTemplateVersion.where(school_id: @school.id).delete_all
      @cohort&.destroy!
      SchoolMembership.where(school_id: @school.id).delete_all
      @setting&.destroy!
      @curriculum&.destroy!
      delete_test_users(@actor) if @actor
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      @school.reload.destroy!
    end
    ENV["ACTIVE_SCHOOL_SLUGS"] = @old_slugs
    ENV["RESEND_FROM_EMAIL"] = @old_sender
  end

  test "two overlapping approvals of one review can commit only one revision" do
    builder = CohortEmails::TimelineBuilder.new(@cohort, school: @school, setting: @setting, context: @context, admin: true)
    fingerprint = builder.fingerprint
    first = second = nil
    @school.with_lock("FOR NO KEY UPDATE") do
      first = in_thread { submit(fingerprint) }
      wait_until_blocked_or_done(first)
      second = in_thread { submit(fingerprint) }
      wait_until_blocked_or_done(second)
      assert first.alive?
      assert second.alive?
    end

    results = [ first, second ].map { |thread| Timeout.timeout(30) { thread.value } }
    assert_equal [ "draft_changed", "ok" ], results.sort
    assert_equal 1, CohortEmailScheduleRevision.where(cohort_id: @cohort.id).count
    revision = CohortEmailScheduleRevision.active.where(cohort_id: @cohort.id).sole
    assert_equal @actor.id, revision.approved_by_id
    assert_equal revision.approval_seq, revision.epoch_first_approval_seq
    audit = SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.schedule_approved", subject_id: revision.id).sole
    assert_equal @actor.id, audit.actor_id
    assert_equal "user", audit.actor_kind
  end

  test "overlapping reapprovals revise one existing occurrence and delivery once" do
    travel_to Time.utc(2027, 3, 14, 10) do
      assert_equal "ok", submit(fingerprint)
      revision = CohortEmailScheduleRevision.active.where(cohort_id: @cohort.id).sole
      occurrence = CohortEmailOccurrence.create!(school: @school, cohort: @cohort, schedule_revision: revision,
        template_version: @template, template_key: "welcome", sequence_entry_key: "welcome", occurrence_key: "entry:welcome",
        source_kind: "fixed_schedule", source_key: "welcome", activation_version: revision.activation_version, state: "active",
        anchor_date: @cohort.start_date, scheduled_at: Time.utc(2027, 3, 14, 10))
      delivery = CohortEmailRecipientDelivery.create!(school: @school, occurrence:,
        recipient_key: "v1:#{"a" * 64}", state: "planned", next_eligible_at: Time.utc(2027, 3, 15))
      attempted = CohortEmailRecipientDelivery.create!(school: @school, occurrence:, recipient_user: @actor,
        recipient_key: "v1:#{"b" * 64}", state: "held", ever_ambiguous: true, attempt_number: 1,
        first_attempted_at: Time.current, replay_deadline_at: 23.hours.from_now, replay_body: '{"example":"retry"}')
      updated = @template.dup
      updated.assign_attributes(version: 2, body: "New welcome copy")
      updated.save!
      configuration = CohortEmailConfiguration.find_by!(cohort: @cohort)
      sequence = configuration.sequence_overrides.deep_dup
      sequence.fetch("entries").sole["template_version_id"] = updated.id
      configuration.update!(sequence_overrides: sequence)
      @cohort.update!(start_date: @cohort.start_date + 1)
      reviewed = fingerprint
      threads = @school.with_lock("FOR NO KEY UPDATE") do
        [ in_thread { submit(reviewed) }, in_thread { submit(reviewed) } ].each do |thread|
          wait_until_blocked_or_done(thread)
          assert thread.alive?
        end
      end

      results = threads.map { |thread| Timeout.timeout(30) { thread.value } }
      assert_equal [ "draft_changed", "ok" ], results.sort
      current = CohortEmailScheduleRevision.active.where(cohort_id: @cohort.id).sole
      assert_equal 2, current.revision
      assert_equal revision.epoch_first_approval_seq, current.epoch_first_approval_seq
      assert_equal current.id, occurrence.reload.schedule_revision_id
      assert_equal "entry:welcome", occurrence.occurrence_key
      assert_equal @cohort.start_date, occurrence.anchor_date
      assert_equal [ delivery.id, attempted.id ], CohortEmailRecipientDelivery.where(occurrence_id: occurrence.id).order(:id).ids
      assert_equal "v1:#{"a" * 64}", delivery.reload.recipient_key
      assert_equal Time.utc(2027, 3, 16), delivery.next_eligible_at
      assert_equal "uncertain", attempted.reload.state
      assert_nil attempted.replay_body
      item = CohortEmailAttentionItem.open.where(recipient_delivery_id: attempted.id, reason_code: "required_mail_uncertain").sole
      assert_equal current.id, item.schedule_revision_id
    end
  end

  private

  def fingerprint
    CohortEmails::TimelineBuilder.new(@cohort, school: @school, setting: @setting, context: @context, admin: true).fingerprint
  end

  def submit(fingerprint)
    approver = CohortEmails::ScheduleApprover.new(@cohort.id, actor: @actor, context: @context)
    approver.approve!(fingerprint:, activation_version: @setting.cohort_email_activation_version, acknowledge: false)
    "ok"
  rescue CohortEmails::ScheduleApprover::Conflict => error
    error.code
  end
end
