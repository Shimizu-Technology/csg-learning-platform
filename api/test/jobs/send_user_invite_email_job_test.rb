require "test_helper"
require_relative "../support/job_adapter_helpers"

class SendUserInviteEmailJobTest < ActiveJob::TestCase
  include JobAdapterHelpers
  test "records successful invitation delivery" do
    user = User.create!(
      clerk_id: "pending_#{SecureRandom.uuid}",
      email: "invite-success@example.com",
      role: :student,
      invite_delivery_status: "queued"
    )

    with_invite_service(send_invite: true) do
      SendUserInviteEmailJob.perform_now(user.id)
    end

    assert_equal "sent", user.reload.invite_delivery_status
    assert user.invite_sent_at.present?
    assert_nil user.invite_last_error
  end

  test "a suppressed address is skipped once, with the reason the inviter sees, and no email" do
    csg = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "UTC")
    user = User.create!(clerk_id: "pending_#{SecureRandom.uuid}", email: "Bounced-Invite@example.com", role: :student, invite_delivery_status: "queued")
    SchoolMailDelivery.record_acceptance(csg.id, user.email, "invite-bounce")
    ResendMailEvent.create!(webhook_id: "invite-bounce", provider_id: "invite-bounce", kind: "email.bounced", suppress: true,
      recipient_digest: SchoolMailDelivery.recipient_digest(user.email))
    env = ENV.to_h.slice("RESEND_API_KEY", "RESEND_FROM_EMAIL", "ACTIVE_SCHOOL_SLUGS")
    ENV.update("RESEND_API_KEY" => "re_test", "RESEND_FROM_EMAIL" => "CSG Learn <noreply@shimizu-technology.com>", "ACTIVE_SCHOOL_SLUGS" => "")
    sent = []
    original = Resend::Emails.method(:send)
    Resend::Emails.define_singleton_method(:send) { |params, *_args, **_options| sent << params; { id: "unexpected" } }

    assert_nothing_raised { SendUserInviteEmailJob.perform_now(user.id) }

    assert_empty sent
    assert_equal [ "failed", UserInviteEmailService::SUPPRESSED_MESSAGE ], user.reload.values_at(:invite_delivery_status, :invite_last_error)
  ensure
    Resend::Emails.define_singleton_method(:send, original) if original
    %w[RESEND_API_KEY RESEND_FROM_EMAIL ACTIVE_SCHOOL_SLUGS].each { |key| env&.key?(key) ? ENV[key] = env[key] : ENV.delete(key) }
  end

  test "a school-less invite uses CSG's suppression list even when another school brands the account" do
    csg = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "UTC")
    other = School.create!(slug: "invite-other", name: "Invite Other", time_zone: "UTC")
    user = User.create!(clerk_id: "pending_#{SecureRandom.uuid}", email: "dual-invite@example.com", role: :student)
    suppress = lambda do |school, provider_id|
      SchoolMailDelivery.record_acceptance(school.id, user.email, provider_id)
      ResendMailEvent.create!(webhook_id: provider_id, provider_id: provider_id, kind: "email.complained", suppress: true,
        recipient_digest: SchoolMailDelivery.recipient_digest(user.email))
    end
    env = ENV.to_h.slice("RESEND_API_KEY", "RESEND_FROM_EMAIL")
    ENV.update("RESEND_API_KEY" => "re_test", "RESEND_FROM_EMAIL" => "CSG Learn <noreply@shimizu-technology.com>")
    sent = []
    original = Resend::Emails.method(:send)
    Resend::Emails.define_singleton_method(:send) { |params, *_args, **_options| sent << params; { id: "dual-#{sent.size}" } }

    SchoolBranding.stub(:school_for, other) do
      suppress.call(other, "other-only")
      assert_equal true, UserInviteEmailService.send_invite(user: user, invited_by: nil), "the other school's list does not apply"
      suppress.call(csg, "csg-too")
      assert_equal :suppressed, UserInviteEmailService.send_invite(user: user, invited_by: nil)
    end
    assert_equal 1, sent.size
  ensure
    Resend::Emails.define_singleton_method(:send, original) if original
    %w[RESEND_API_KEY RESEND_FROM_EMAIL].each { |key| env&.key?(key) ? ENV[key] = env[key] : ENV.delete(key) } if env
  end

  test "records an unavailable invitation provider as a retryable failure" do
    user = User.create!(
      clerk_id: "pending_#{SecureRandom.uuid}",
      email: "invite-unconfigured@example.com",
      role: :student,
      invite_delivery_status: "queued"
    )

    with_invite_service(send_invite: false, configured: false) do
      SendUserInviteEmailJob.perform_now(user.id)
    end

    assert_equal "failed", user.reload.invite_delivery_status
    assert_match "not configured", user.invite_last_error
  end

  test "does not overwrite accepted status when delivery finishes after sign-in" do
    user = User.create!(
      clerk_id: "clerk_accepted",
      email: "already-accepted@example.com",
      role: :student,
      invite_delivery_status: "accepted"
    )

    with_invite_service(send_invite: true) do |call_count|
      SendUserInviteEmailJob.perform_now(user.id)
      assert_equal 0, call_count.call
    end

    assert_equal "accepted", user.reload.invite_delivery_status
    assert_nil user.invite_sent_at
  end

  test "a superseded legacy job cannot restore its delivery status during activation" do
    previous = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    user = User.create!(clerk_id: "pending_superseded", email: "superseded@example.test", invite_delivery_status: "queued")

    with_invite_service(send_invite: -> {
      user.with_lock { LegacyCsgMembership.supersede_invite!(user, school_id: School::CSG_ID) }
      true
    }) do |call_count|
      SendUserInviteEmailJob.perform_now(user.id)
      SendUserInviteEmailJob.perform_now(user.id)
      assert_equal 1, call_count.call
    end

    assert_equal "not_sent", user.reload.invite_delivery_status
    assert_nil user.invite_sent_at
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous
  end

  test "does not deliver an invitation after the user is archived" do
    user = User.create!(
      clerk_id: "pending_#{SecureRandom.uuid}",
      email: "archived-before-delivery@example.com",
      role: :student,
      invite_delivery_status: "queued",
      archived_at: Time.current
    )

    with_invite_service(send_invite: true) do |call_count|
      SendUserInviteEmailJob.perform_now(user.id)
      assert_equal 0, call_count.call
    end

    assert_equal "failed", user.reload.invite_delivery_status
    assert_match "archived", user.invite_last_error
    assert_nil user.invite_sent_at
  end

  test "inline false delivery records class only without scheduling retries while queues retain retries" do
    user = User.create!(clerk_id: "pending_false_delivery", email: "false-delivery@example.test", role: :student)
    with_invite_service(send_invite: false, configured: true) do
      with_job_adapter(SendUserInviteEmailJob, ActiveJob::QueueAdapters::InlineAdapter.new) do
        SendUserInviteEmailJob.perform_now(user.id)
        assert_equal "failed", user.reload.invite_delivery_status
        assert_equal "RuntimeError", user.invite_last_error
      end
      with_job_adapter(SendUserInviteEmailJob, queue_adapter) do
        ApplicationJob.enqueue_within_transaction do
          assert_enqueued_jobs 1, only: SendUserInviteEmailJob do
            SendUserInviteEmailJob.perform_now(user.id)
          end
        end
      end
    end
  end

  private

  def with_invite_service(send_invite:, configured: nil)
    original_send_invite = UserInviteEmailService.method(:send_invite)
    original_configured = UserInviteEmailService.method(:configured?)
    call_count = 0
    UserInviteEmailService.define_singleton_method(:send_invite) do |**|
      call_count += 1
      send_invite.respond_to?(:call) ? send_invite.call : send_invite
    end
    UserInviteEmailService.define_singleton_method(:configured?) { configured } unless configured.nil?
    yield -> { call_count }
  ensure
    UserInviteEmailService.define_singleton_method(:send_invite, original_send_invite)
    UserInviteEmailService.define_singleton_method(:configured?, original_configured)
  end
end
