# One row in a school's audit ledger (W5-AUDIT): who changed what in which
# school. SchoolAuditLedger writes rows with a single INSERT inside the
# caller's transaction; the app never updates or deletes them.
class SchoolAuditEvent < ApplicationRecord
  ACTOR_KINDS = %w[user platform_owner system].freeze

  ACTIONS = %w[
    membership.added membership.removed membership.restored membership.state_changed membership.role_changed
    invite.sent invite.resent invite.revoked invite.redeemed
    school.created school.brand_updated school.policy_updated school.settings_updated
    feature_switches.updated feature_switches.cohort_updated cohort.settings_updated
    observer_acknowledgement.accepted attendance.recorded attendance.changed attendance.enrollment_status_changed
    course_payment.checked
    cohort_email.enabled cohort_email.disabled cohort_email.reply_to_updated
    cohort_email.defaults_updated cohort_email.template_saved cohort_email.template_archived cohort_email.config_updated cohort_email.signers_updated
    cohort_email.schedule_approved cohort_email.paused cohort_email.resumed cohort_email.attention_resolved
    cohort_email.manual_send_confirmed cohort_email.one_off_confirmed cohort_email.one_off_reconfirmed
    cohort_email.update_email_queued cohort_email.update_email_reconfirmed cohort_email.update_email_stopped
    study_helper.block_setting_changed study_helper.final_project_marked study_helper.gate_recorded study_helper.gate_removed
    study_helper.block_check_recorded
    course_review.work_marked
    calendar_subscriptions.paused_links_revoked
    recording_link.enabled recording_link.replaced recording_link.revoked
  ].freeze

  def readonly? = persisted?
end
