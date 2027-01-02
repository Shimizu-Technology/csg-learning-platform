import { useEffect, useState } from 'react'
import { Copy, Link2, RefreshCw } from 'lucide-react'
import { useAuthContext } from '../../../contexts/AuthContext'
import { api, type RecordingSharing } from '../../../lib/api'
import type { RecordingDetail } from '../../../types/api'
import { Button } from '../../../components/ui/Button'
import { Modal } from '../../../components/shared/Modal'
import { RecordLink } from '../../../components/shared/RecordLink'
import { formatShortDate } from '../../../lib/format'
import { Section } from './RecordParts'

export function RecordingSharingPanel({ detail }: { detail: RecordingDetail }) {
  const { schoolFeatures } = useAuthContext()
  if (!schoolFeatures?.public_recording_links) return null
  return <Sharing detail={detail} />
}

function Sharing({ detail }: { detail: RecordingDetail }) {
  const { cohort: { id: cohort }, id, source, status } = detail
  const [data, setData] = useState<RecordingSharing>()
  const [message, setMessage] = useState('')
  const [busy, setBusy] = useState(false)
  const [confirm, setConfirm] = useState<'enable' | 'replace' | null>(null)
  const [manual, setManual] = useState(false)
  const [refresh, setRefresh] = useState(0)
  useEffect(() => {
    let active = true
    api.recordingSharing(cohort, id).then(result => {
      if (!active) return
      if (!result.data) return setMessage('Could not load sharing settings.')
      setData(result.data)
      setMessage(refresh ? 'Sharing changed. Showing the latest settings.' : '')
    })
    return () => { active = false }
  }, [cohort, id, refresh])

  async function change(operation: 'enable' | 'replace' | 'revoke') {
    if (!data) return
    setBusy(true)
    setConfirm(null)
    setManual(false)
    const result = await api.changeRecordingLink(cohort, id, data.revision, operation)
    setBusy(false)
    if (!result.data) {
      setMessage(result.error || 'Could not save sharing settings.')
      if (result.status === 409) setRefresh(n => n + 1)
      return
    }
    setData(result.data)
    setMessage(result.data.token ? 'Guest link ready to copy.' : 'Link turned off.')
  }
  const link = data?.token ? `${window.location.origin}/watch#${data.token}` : ''
  async function copy() {
    try {
      await navigator.clipboard.writeText(link)
      setMessage('Guest link copied.')
    } catch {
      setManual(true)
      setMessage('Select the link below to copy it.')
    }
  }
  async function more() {
    if (!data?.stats.next_after) return
    setBusy(true)
    const { data: page } = await api.recordingSharing(cohort, id, data.stats.next_after)
    setBusy(false)
    if (!page) return setMessage('Could not load more. Try again.')
    if (page.revision !== data.revision) return setRefresh(n => n + 1)
    setData({ ...page, stats: { ...page.stats, students: [...data.stats.students, ...page.stats.students] } })
  }
  const stats = data?.stats
  return <Section id="sharing" title="Sharing and web plays">
    <div className="ph-no-capture space-y-3 p-4 text-sm sm:p-5">
      {data?.eligible && <div className="flex flex-wrap items-center gap-2">
        <Button role="switch" aria-checked={!!link} aria-label="Share with a link" disabled={busy}
          variant={link ? 'primary' : 'secondary'} onClick={() => link ? void change('revoke') : setConfirm('enable')}>
          <Link2 className="size-4" />Share with a link · {link ? 'On' : 'Off'}
        </Button>
        {link && <>
          <Button disabled={busy} variant="secondary" onClick={copy}><Copy className="size-4" />Copy guest link</Button>
          <Button disabled={busy} variant="quiet" onClick={() => setConfirm('replace')}>Replace link</Button>
        </>}
      </div>}
      {message && <p role="status">{message}</p>}
      {!data && (message ? <Button onClick={() => setRefresh(n => n + 1)}>Retry</Button> : 'Loading…')}
      {manual && link && <input readOnly aria-label="Public recording link" className="min-h-11 w-full" value={link} onFocus={event => event.target.select()} />}
      {data && !data.eligible && <p>{status === 'draft' ? 'Publish this recording before sharing.' : 'Sharing and play count unavailable for this source.'}</p>}
      {stats && (data.eligible || stats.total > 0) && <>
        <div className="flex items-center justify-between gap-3 border-t border-line pt-3">
          <p><strong>{stats.total} web plays</strong> · {stats.total - stats.anonymous} by students · {stats.anonymous} anonymous</p>
          <Button variant="quiet" disabled={busy} onClick={() => setRefresh(n => n + 1)}><RefreshCw className="size-4" />Refresh</Button>
        </div>
        <p className="text-ink-secondary">Five seconds of playback or a whole shorter clip. Replays count.{stats.since && ` First play on ${formatShortDate(stats.since)}.`}</p>
        <ul className="divide-y divide-line">
          {stats.students.map(row => <li className="flex items-center justify-between gap-3 py-2" key={row.id}>
            <RecordLink record={{ type: 'student', id: row.id, cohortId: cohort, tab: 'learning' }}
              variant="plain" touchTarget className="min-w-0 [overflow-wrap:anywhere]">{row.name}</RecordLink>
            <strong>{row.plays}</strong>
          </li>)}
        </ul>
        {stats.former > 0 && <p>Former students · {stats.former}</p>}
        {stats.next_after && <Button disabled={busy} onClick={more}>Show more</Button>}
      </>}
    </div>
    <Modal open={!!confirm} title={confirm === 'replace' ? 'Replace this link?' : 'Share this recording?'} onClose={() => setConfirm(null)}
      footer={<><Button variant="quiet" onClick={() => setConfirm(null)}>Cancel</Button><Button onClick={() => confirm && change(confirm)}>{confirm === 'replace' ? 'Replace link' : 'I have permission. Share'}</Button></>}>
      <p>Anyone with the link can watch and forward this video. Guests see “Class recording” and the video, including any people, names or screens in it.</p>
      {source === 'youtube' ? <p>YouTube controls access to the original video.</p>
        : <p>The video URL includes the upload filename and class number. It can work for up to five minutes after you turn off sharing.</p>}
      {confirm === 'replace' && <p>The old link will stop working.</p>}
    </Modal>
  </Section>
}
