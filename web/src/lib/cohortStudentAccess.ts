import { inviteStatusPresentation, resolveInviteState, type InviteFields } from './inviteStatus'

export const JOINED_COHORT = 'Joined cohort'
export const NOT_YET_JOINED = 'Not yet joined'

export function cohortStudentAccess(student: InviteFields) {
  const accountReady = student.invite_pending === false
  // Acceptance describes access. A recorded send is separate evidence of email delivery.
  const delivery = student.invite_delivery_status === 'accepted'
    ? student.invite_sent_at ? 'sent' : 'unrecorded'
    : student.invite_delivery_status ?? 'unrecorded'
  const state = !accountReady && resolveInviteState(student) === 'expired' ? 'expired' : delivery

  const labels = {
    not_sent: 'Invite email not sent',
    unrecorded: 'No invite email recorded',
    queued: 'Invite email queued',
    sent: 'Invite email sent',
    failed: 'Invite email failed',
    expired: 'Invite link expired',
  }

  const invite = inviteStatusPresentation({
    ...student,
    invite_state: state === 'unrecorded' ? 'not_sent' : state,
  })

  return {
    accountReady,
    accessReady: accountReady || state === 'sent',
    state,
    emailLabel: labels[state],
    tone: invite.tone,
    detail: accountReady || state === 'unrecorded' ? null : invite.detail,
    actionLabel: accountReady ? null : invite.actionLabel,
  }
}
