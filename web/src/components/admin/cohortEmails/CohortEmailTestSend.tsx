import { Send } from 'lucide-react'
import { useEffect, useState } from 'react'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { Button } from '../../ui/Button'

type TestStatus = components['schemas']['CohortEmailTestStatus']
type TestSelection = components['schemas']['CohortEmailTestRequest']

export function CohortEmailTestSend({ cohortId, selection }: { cohortId: number; selection: TestSelection }) {
  const [status, setStatus] = useState<TestStatus | null>(null)
  const [statusError, setStatusError] = useState('')
  const selectionKey = JSON.stringify([cohortId, selection.template_key, selection.entry_key])
  const [feedback, setFeedback] = useState({ selectionKey, sendError: '', sentTo: '' })
  const [sending, setSending] = useState(false)
  const [refreshing, setRefreshing] = useState(true)
  const [refresh, setRefresh] = useState(0)

  if (feedback.selectionKey !== selectionKey) {
    setFeedback({ selectionKey, sendError: '', sentTo: '' })
  }
  const { sendError, sentTo } = feedback

  useEffect(() => {
    const request = new AbortController()
    void api.getCohortEmailTestStatus(cohortId, request.signal).then((result) => {
      if (request.signal.aborted) return
      setStatus(result.data)
      setStatusError(result.error || '')
      setRefreshing(false)
    })
    return () => request.abort()
  }, [cohortId, refresh])

  function refreshStatus() {
    setRefreshing(true)
    setStatusError('')
    setRefresh((value) => value + 1)
  }

  async function sendTest() {
    if (sending || refreshing || !status || status.retry_after > 0) return
    setSending(true)
    const pending = { selectionKey, sendError: '', sentTo: '' }
    setFeedback(pending)
    const result = await api.sendCohortEmailTest(cohortId, selection)
    setSending(false)
    const data = result.data
    if (data) setStatus(data)
    else refreshStatus()
    setFeedback((current) => current === pending ? {
      ...pending,
      sendError: data ? '' : result.error || 'Could not confirm that the test email was sent.',
      sentTo: data?.recipient_email || '',
    } : current)
  }

  return (
    <div className="min-w-0 space-y-3 rounded-xl border border-line p-4 text-sm">
      {status && (
        <dl className="space-y-1 text-ink-secondary">
          <div>
            <dt className="inline font-semibold text-ink">Test recipient </dt>
            <dd className="inline [overflow-wrap:anywhere]">{status.recipient_email}</dd>
          </div>
          <div>
            <dt className="inline font-semibold text-ink">Tests remaining </dt>
            <dd className="inline">{status.admin_remaining} for you in this school · {status.school_remaining} for the school today</dd>
          </div>
        </dl>
      )}
      {refreshing && <p role="status" className="text-ink-muted">Checking test allowance…</p>}
      {statusError && statusError !== sendError && <p role="alert" className="text-danger-ink">{statusError}</p>}
      {sendError && <p role="alert" className="text-danger-ink">{sendError}</p>}
      {sentTo && <p role="status" className="[overflow-wrap:anywhere] text-ink">Test sent to {sentTo}.</p>}
      {status && status.retry_after > 0 && (
        <p className="text-ink-secondary">
          {status.school_remaining === 0 ? 'The school has reached its daily test limit.' : 'You’ve reached your ten-minute test limit.'}
        </p>
      )}
      <div className="flex flex-wrap gap-2">
        <Button variant="secondary" className="min-h-11" disabled={sending || refreshing || !status || status.retry_after > 0}
          onClick={() => void sendTest()}>
          <Send aria-hidden="true" className="size-4" />
          {sending ? 'Sending test…' : 'Send test to me'}
        </Button>
        {(statusError || (status && status.retry_after > 0)) && (
          <Button variant="quiet" className="min-h-11" disabled={refreshing} onClick={() => {
            setFeedback((current) => ({ ...current, sendError: '' }))
            refreshStatus()
          }}>Refresh test allowance</Button>
        )}
      </div>
    </div>
  )
}
