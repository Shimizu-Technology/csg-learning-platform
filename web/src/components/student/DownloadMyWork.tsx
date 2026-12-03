import { useLayoutEffect, useRef, useState } from 'react'
import { Download } from 'lucide-react'
import { api } from '../../lib/api'
import { Button } from '../ui/Button'

export function DownloadMyWork() {
  const [busy, setBusy] = useState(false)
  const [queued, setQueued] = useState(false)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const [ready, setReady] = useState(false)
  const requestRef = useRef<AbortController | null>(null)

  useLayoutEffect(() => () => requestRef.current?.abort(), [])

  async function download(save = false) {
    requestRef.current?.abort()
    const requestController = new AbortController()
    requestRef.current = requestController
    const { signal } = requestController
    setBusy(true)
    setError('')
    setMessage('')
    try {
      const current = await api.getLearnerWorkExport(signal)
      if (signal.aborted) return
      setReady(Boolean(current.data?.download_url))
      if (current.error) {
        setError(current.error)
      } else if (current.data?.download_url) {
        setQueued(false)
        if (save) {
          const link = document.createElement('a')
          link.href = current.data.download_url
          link.referrerPolicy = 'no-referrer'
          link.click()
        }
      } else if (current.data?.pending) {
        setQueued(true)
        setMessage('Check Notifications for an update on your archive.')
      } else if (save) {
        setMessage('This archive is no longer available. Request a new one.')
      } else {
        const request = await api.requestLearnerWorkExport(signal)
        if (signal.aborted) return
        if (request.error) {
          setError(request.error)
        } else {
          setQueued(true)
          setMessage('We’ll let you know in Notifications when your ZIP is ready.')
        }
      }
    } catch {
      if (!signal.aborted) setError('Could not check your archive. Try again.')
    } finally {
      if (!signal.aborted) setBusy(false)
    }
  }

  return <section id="download-my-work" className="app-surface scroll-mt-24 p-5 sm:p-6" aria-labelledby="download-my-work-title">
    <h2 id="download-my-work-title" className="text-lg font-bold text-ink">Your work archive</h2>
    <p className="mt-1 text-sm text-ink-secondary">Save a ZIP of your submissions, uploads, feedback, grades, and course progress.</p>
    <div className="mt-4 flex flex-wrap items-center gap-3">
      <Button variant="secondary" disabled={busy} onClick={() => void download()}><Download size={17} aria-hidden="true" />{busy ? 'Checking…' : queued || ready ? 'Check download' : 'Download my work'}</Button>
      {ready && <Button disabled={busy} onClick={() => void download(true)}>Save ZIP</Button>}
    </div>
    {message && <p role="status" className="mt-3 text-sm text-ink-secondary">{message}</p>}
    {error && <p role="alert" className="mt-3 text-sm text-danger-ink">{error}</p>}
  </section>
}
