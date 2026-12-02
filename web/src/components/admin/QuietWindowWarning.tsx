import { useEffect, useState } from 'react'
import { useAuthContext } from '../../contexts/AuthContext'
import { api } from '../../lib/api'
import { Button } from '../ui/Button'

export function QuietWindowWarning({ cohortId, at, endsAt, repeatWeeks, meetingSlot, children }: {
  cohortId?: number
  at?: string | null
  endsAt?: string | null
  repeatWeeks?: number
  meetingSlot?: boolean
  children: string
}) {
  const { schoolSlug } = useAuthContext()
  const [result, setResult] = useState<{ key: string; status: 'warning' | 'error' }>()
  const [attempt, setAttempt] = useState(0)
  const key = schoolSlug && cohortId && at ? JSON.stringify([schoolSlug, cohortId, at, endsAt, repeatWeeks, meetingSlot]) : null

  useEffect(() => {
    if (!key || !cohortId || !at) return
    const controller = new AbortController()
    const timer = window.setTimeout(() => {
      const showError = () => {
        if (!controller.signal.aborted) setResult({ key, status: 'error' })
      }
      void api.getCohortQuietWindow(cohortId, { at, endsAt, repeatWeeks, meetingSlot }, controller.signal)
        .then(({ data, error }) => {
          if (controller.signal.aborted) return
          if (error || !data) showError()
          else setResult(data.warning ? { key, status: 'warning' } : undefined)
        })
        .catch(showError)
    }, 200)
    return () => {
      window.clearTimeout(timer)
      controller.abort()
    }
  }, [key, cohortId, at, endsAt, repeatWeeks, meetingSlot, attempt])

  if (!key || result?.key !== key) return null
  return (
    <div className="rounded-xl border border-line bg-surface-sunken p-3 text-sm font-semibold text-ink">
      <p role="status">{result.status === 'warning' ? children : 'Could not check the quiet window'}</p>
      {result.status === 'error' && (
        <Button type="button" variant="quiet" onClick={() => { setResult(undefined); setAttempt(attempt + 1) }}>
          Retry
        </Button>
      )}
    </div>
  )
}
