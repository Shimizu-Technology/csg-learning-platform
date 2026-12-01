import { useEffect, useState } from 'react'
import { useAuthContext } from '../../contexts/AuthContext'
import { api } from '../../lib/api'

export function QuietWindowWarning({ cohortId, at, endsAt, repeatWeeks, meetingSlot, children }: {
  cohortId?: number
  at?: string | null
  endsAt?: string | null
  repeatWeeks?: number
  meetingSlot?: boolean
  children: string
}) {
  const { schoolSlug } = useAuthContext()
  const [warnedFor, setWarnedFor] = useState<string>()
  const key = schoolSlug && cohortId && at ? JSON.stringify([schoolSlug, cohortId, at, endsAt, repeatWeeks, meetingSlot]) : null

  useEffect(() => {
    if (!key || !cohortId || !at) return
    const controller = new AbortController()
    const timer = window.setTimeout(() => {
      void api.getCohortQuietWindow(cohortId, { at, endsAt, repeatWeeks, meetingSlot }, controller.signal).then(({ data, error }) => {
        if (!controller.signal.aborted) setWarnedFor(!error && data?.warning ? key : undefined)
      })
    }, 200)
    return () => {
      window.clearTimeout(timer)
      controller.abort()
    }
  }, [key, cohortId, at, endsAt, repeatWeeks, meetingSlot])

  return key && warnedFor === key
    ? <p role="status" className="rounded-xl border border-line bg-surface-sunken p-3 text-sm font-semibold text-ink">{children}</p>
    : null
}
