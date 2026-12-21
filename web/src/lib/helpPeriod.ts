import { formatShortDateTime } from './format'

export function helpPeriodText(period?: {
  support_expires_at?: string | null
  support_expires_if_opened_now?: string | null
  ended?: boolean
}) {
  if (period?.support_expires_at) {
    const ended = period.ended ?? Date.parse(period.support_expires_at) <= Date.now()
    return `Your help period ${ended ? 'ended' : 'ends'} on ${formatShortDateTime(period.support_expires_at)}.`
  }
  if (period?.support_expires_if_opened_now) {
    return `Your help period starts when you first open the course. If you open it now, it ends on ${formatShortDateTime(period.support_expires_if_opened_now)}.`
  }
  return ''
}
