import { useEffect, useState } from 'react'
import { Check, ClipboardCheck, Clock, ShieldCheck, X } from 'lucide-react'
import { useLocation, useParams } from 'react-router-dom'
import { LoadError } from '../../components/shared/LoadError'
import { LoadingSpinner } from '../../components/shared/LoadingSpinner'
import { UnsavedChangesGuard } from '../../components/shared/UnsavedChangesGuard'
import { Button, LinkButton } from '../../components/ui/Button'
import { api } from '../../lib/api'
import { attendanceDate, attendanceStatusLabels, attendanceStatuses } from '../../lib/attendance'
import type { AttendanceMark, AttendanceSession } from '../../types/attendance'
import { cohortPath } from '../../lib/routes'

const selectedStatus = {
  present: { Icon: Check, colors: 'border-success-line bg-success-soft text-success-ink' },
  late: { Icon: Clock, colors: 'border-warning-line bg-warning-soft text-warning-ink' },
  absent: { Icon: X, colors: 'border-danger-line bg-danger-soft text-danger-ink' },
  excused: { Icon: ShieldCheck, colors: 'border-info-line bg-info-soft text-info-ink' },
}

export function TakeAttendance() {
  const { cohortId, officeHourId } = useParams()
  const { search, state } = useLocation()
  const occurrence = new URLSearchParams(search).get('occurrence') || ''
  const returnTo = state?.fromToday === true ? '/admin' : cohortPath(Number(cohortId), 'schedule')
  return <AttendanceEditor key={`${cohortId}:${officeHourId}:${occurrence}`} cohortId={Number(cohortId)} officeHourId={Number(officeHourId)} occurrence={occurrence} returnTo={returnTo} />
}

function AttendanceEditor({ cohortId, officeHourId, occurrence, returnTo }: { cohortId: number; officeHourId: number; occurrence: string; returnTo: string }) {
  const [data, setData] = useState<AttendanceSession>()
  const [loadError, setLoadError] = useState('')
  const [loadAttempt, setLoadAttempt] = useState(0)
  const [saveError, setSaveError] = useState('')
  const [conflict, setConflict] = useState(false)
  const [saving, setSaving] = useState(false)
  const [saved, setSaved] = useState(false)
  const [dirty, setDirty] = useState(false)

  useEffect(() => {
    const controller = new AbortController()
    void api.getAttendanceSession(cohortId, officeHourId, occurrence, controller.signal).then((result) => {
      if (controller.signal.aborted) return
      if (result.data) setData(result.data)
      else setLoadError(result.error || 'This class could not be opened.')
    }).catch(() => {
      if (!controller.signal.aborted) setLoadError('This class could not be opened.')
    })
    return () => controller.abort()
  }, [cohortId, officeHourId, occurrence, loadAttempt])

  function updateMark(rowId: number, patch: Partial<AttendanceMark>) {
    setSaved(false)
    setDirty(true)
    setData((current) => current && { ...current, roster: current.roster.map((row) => row.enrollment_id === rowId ? { ...row, ...patch } : row) })
  }

  async function save() {
    if (!data || saving || conflict) return
    setSaveError('')
    setSaved(false)
    setSaving(true)
    try {
      const records = data.roster.map(({ enrollment_id, status, note }) => ({ enrollment_id, status, note }))
      const result = await api.saveAttendance(cohortId, officeHourId, occurrence, data.revision, records)
      if (!result.data) {
        setConflict(result.status === 409)
        throw new Error(result.error || 'Attendance could not be saved.')
      }
      setData(result.data)
      setSaved(true)
      setDirty(false)
    } catch (error) {
      setSaveError(error instanceof Error ? error.message : 'Attendance could not be saved.')
    } finally {
      setSaving(false)
    }
  }

  function reload() {
    setData(undefined)
    setDirty(false)
    setLoadError('')
    setSaveError('')
    setConflict(false)
    setLoadAttempt((value) => value + 1)
  }

  return (
    <div className="app-page space-y-5">
      <UnsavedChangesGuard dirty={dirty} pathnameOnly={false} />
      <LinkButton to={returnTo} variant="secondary">{returnTo === '/admin' ? 'Back to Today' : 'Back to schedule'}</LinkButton>
      <header>
        <h1 className="app-title">{data?.recorded ? 'Edit attendance' : 'Take attendance'}</h1>
        {data && <p className="app-description mt-2 [overflow-wrap:anywhere]">{data.session.title} · {attendanceDate(data.session.class_date)}</p>}
      </header>
      {loadError && <LoadError error={loadError} retry={reload} />}
      {!data && !loadError && <LoadingSpinner message="Loading roster…" fullScreen={false} />}
      {data && (data.roster.length > 0 ? (
        <form className="space-y-4" onSubmit={(event) => { event.preventDefault(); void save() }}>
          <ul className="app-surface divide-y divide-line">
            {data.roster.map((row) => (
              <li key={row.enrollment_id} className="grid gap-3 p-4 sm:grid-cols-[minmax(0,1fr)_minmax(0,1fr)] sm:items-end">
                <div className="@container min-w-0 space-y-2">
                  <p className="font-semibold text-ink [overflow-wrap:anywhere]">{row.full_name}</p>
                  <div role="group" aria-label={`Attendance for ${row.full_name}`} className="grid grid-cols-2 gap-1.5 @min-[25rem]:grid-cols-4">
                    {attendanceStatuses.map((status) => {
                      const selected = status === row.status
                      const { Icon, colors } = selectedStatus[status]
                      return (
                        <button key={status} type="button" disabled={saving} aria-pressed={selected}
                          onClick={() => updateMark(row.enrollment_id, { status })}
                          className={`inline-flex min-h-11 items-center justify-center gap-1.5 rounded-xl border px-1.5 text-sm font-semibold ${selected ? colors : 'border-line text-ink-secondary hover:border-line-strong'}`}>
                          {selected && <Icon className="size-4 shrink-0" aria-hidden="true" />}
                          {attendanceStatusLabels[status]}
                        </button>
                      )
                    })}
                  </div>
                </div>
                <label className="min-w-0 text-sm text-ink-secondary">
                  <span>Note <span className="text-ink-muted">(optional)</span></span>
                  <input aria-label={`Note for ${row.full_name} (optional)`} className="app-control mt-1 min-h-11 w-full text-base" maxLength={280}
                    value={row.note ?? ''} disabled={saving} onChange={(event) => updateMark(row.enrollment_id, { note: event.target.value })} />
                </label>
              </li>
            ))}
          </ul>
          {saveError && <p role="alert" className="text-sm text-danger-ink">{saveError}</p>}
          {saved && <p role="status" className="text-sm text-ink-secondary">Attendance saved.</p>}
          <div className="flex flex-wrap gap-2">
            {conflict && <Button variant="secondary" onClick={reload}>Reload attendance</Button>}
            <Button type="submit" disabled={saving || saved || conflict}><ClipboardCheck className="size-4" aria-hidden="true" />{saving ? 'Saving…' : 'Save attendance'}</Button>
          </div>
        </form>
      ) : <section className="app-surface p-4 text-ink-secondary">No learners were enrolled for this class.</section>)}
    </div>
  )
}
