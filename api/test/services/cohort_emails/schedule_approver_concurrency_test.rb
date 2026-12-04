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

  private

  def submit(fingerprint)
    approver = CohortEmails::ScheduleApprover.new(@cohort.id, actor: @actor, context: @context)
    approver.approve!(fingerprint:, activation_version: @setting.cohort_email_activation_version, acknowledge: false)
    "ok"
  rescue CohortEmails::ScheduleApprover::Conflict => error
    error.code
  end
end
