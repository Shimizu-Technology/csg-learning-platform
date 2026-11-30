import { useState } from 'react'
import { Download } from 'lucide-react'
import { api } from '../../lib/api'
import { AnchorButton, Button } from '../ui/Button'

export function DownloadMyWork() {
  const [busy, setBusy] = useState(false)
  const [queued, setQueued] = useState(false)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const [url, setUrl] = useState<string | null>(null)

  async function download() {
    setBusy(true)
    setError('')
    setMessage('')
    setUrl(null)
    try {
      const current = await api.getLearnerWorkExport()
      if (current.error) {
        setError(current.error)
      } else if (current.data?.download_url) {
        setUrl(current.data.download_url)
        setQueued(false)
      } else if (current.data?.pending) {
        setQueued(true)
        setMessage('Check Notifications for an update on your archive.')
      } else {
        const request = await api.requestLearnerWorkExport()
        if (request.error) {
          setError(request.error)
        } else {
          setQueued(true)
          setMessage('We’ll notify you in Learn when your ZIP is ready.')
        }
      }
    } catch {
      setError('Could not check your archive. Try again.')
    } finally {
      setBusy(false)
    }
  }

  return <section id="download-my-work" className="app-surface scroll-mt-24 p-5 sm:p-6" aria-labelledby="download-my-work-title">
    <h2 id="download-my-work-title" className="text-lg font-bold text-ink">Your work archive</h2>
    <p className="mt-1 text-sm text-ink-secondary">Save a ZIP of your submissions, uploads, feedback, grades, and course progress.</p>
    <div className="mt-4 flex flex-wrap items-center gap-3">
      <Button variant="secondary" disabled={busy} onClick={() => void download()}><Download size={17} aria-hidden="true" />{busy ? 'Checking…' : queued || url ? 'Check download' : 'Download my work'}</Button>
      {url && <AnchorButton href={url} referrerPolicy="no-referrer">Save ZIP</AnchorButton>}
    </div>
    {message && <p role="status" className="mt-3 text-sm text-ink-secondary">{message}</p>}
    {error && <p role="alert" className="mt-3 text-sm text-danger-ink">{error}</p>}
  </section>
}
