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
