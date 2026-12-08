import type { components } from '../../../types/api.generated'
import type { BadgeTone } from '../../../components/ui/Badge'
import { humanize } from '../../../lib/glossary'

export type FlagKind = components['schemas']['StudyHelperConversationFlagKind']
export type ConversationAlert = components['schemas']['StudyHelperConversationAlert']

/** Flag kinds in the order the filters and badges list them. */
export const FLAG_KINDS: FlagKind[] = ['blocked_reply', 'reached_step_4', 'repeated_answer_requests', 'many_new_threads', 'worrying', 'ask_leon']

export const FLAG_LABELS: Record<FlagKind, string> = {
  blocked_reply: 'Blocked reply',
  reached_step_4: 'Reached the hand-off step',
  repeated_answer_requests: 'Repeated requests for the answer',
  many_new_threads: 'Many new threads',
  worrying: 'Worrying message',
  ask_leon: 'Ask Leon',
}

export const FLAG_TONES: Record<FlagKind, BadgeTone> = {
  blocked_reply: 'warning',
  reached_step_4: 'info',
  repeated_answer_requests: 'warning',
  many_new_threads: 'info',
  worrying: 'danger',
  ask_leon: 'brand',
}

export { STEP_LABELS } from '../studentWorkspace/HintLadders'

/** What the screen removed from a learner's message before sending, by category. */
export const REDACTION_LABELS: Record<string, string> = {
  secret: 'a secret',
  url: 'a link',
  email: 'an email address',
  raw_id: 'an ID',
  handle: 'a username',
  full_name: 'a full name',
}

/** Why a model reply was kept from the learner, after the shared "never shown" label. */
export const NEVER_SHOWN_REASONS: Record<string, string> = {
  blocked: 'The reply check blocked it.',
  malformed: 'The reply came back in the wrong format.',
  discarded_worrying: 'Held back because the message was worrying.',
  suppressed: 'The exercise changed or the helper closed before it was saved.',
  discarded_late: 'It arrived after the time limit.',
}

/** How a worrying flag's alert to the platform owner went. */
export function alertLabel(alert: ConversationAlert) {
  if (alert.state === 'delivered') return 'Alert sent'
  if (alert.state === 'pending') return `Retrying (attempt ${alert.attempts})`
  if (alert.state === 'in_app_only') return 'In app only (12-hour limit)'
  return `Not delivered: ${alert.last_error ? humanize(alert.last_error).toLowerCase() : 'unknown reason'}`
}
