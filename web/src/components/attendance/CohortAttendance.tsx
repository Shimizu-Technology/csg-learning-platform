import { useEffect, useState } from 'react'
import { LinkButton, Button } from '../ui/Button'
import { LoadError } from '../shared/LoadError'
import { RecordLink } from '../shared/RecordLink'
import { api } from '../../lib/api'
import { attendanceDate, attendanceSessionPath } from '../../lib/attendance'
import type { AttendanceOccurrence } from '../../types/attendance'
import { AttendanceSummary } from './AttendanceSummary'

type Schedule = { occurrences: AttendanceOccurrence[]; before: string | null }

export function CohortAttendance({ cohortId }: { cohortId: number }) {
  const [summary, setSummary] = useState<Awaited<ReturnType<typeof api.getAttendanceSummary>>>()
  const [schedule, setSchedule] = useState<Schedule>()
  const [summaryAttempt, setSummaryAttempt] = useState(0)
  const [loadingSchedule, setLoadingSchedule] = useState(false)
  const [scheduleError, setScheduleError] = useState<string>()

  useEffect(() => {
    const controller = new AbortController()
    void api.getAttendanceSummary(cohortId, controller.signal).then((result) => {
      if (!controller.signal.aborted) setSummary(result)
    }).catch(() => {
      if (!controller.signal.aborted) setSummary({ data: null, error: 'Attendance summary could not be loaded.' })
    })
    return () => controller.abort()
  }, [cohortId, summaryAttempt])

  async function loadHistory(before?: string) {
    if (loadingSchedule) return
    setLoadingSchedule(true)
    setScheduleError(undefined)
    try {
      const result = await api.getAttendanceSchedule(cohortId, before)
      if (!result.data) throw new Error(result.error || 'Class history could not be loaded.')
      const data = result.data
      setSchedule((current) => ({
        occurrences: [...(before ? current?.occurrences ?? [] : []), ...data.occurrences],
        before: data.before,
      }))
    } catch (error) {
      setScheduleError(error instanceof Error ? error.message : 'Class history could not be loaded.')
    } finally {
      setLoadingSchedule(false)
    }
  }

  return (
    <div className="space-y-4">
      <details className="app-surface px-4 sm:px-5" onToggle={(event) => {
        if (event.currentTarget.open && !schedule && !scheduleError) void loadHistory()
      }}>
        <summary className="min-h-11 cursor-pointer py-3 font-semibold text-ink">Class attendance history</summary>
        <div className="space-y-3 pb-4">
          {loadingSchedule && <p className="text-sm text-ink-secondary" role="status">Loading classes…</p>}
          {scheduleError && <LoadError error={scheduleError} retry={() => void loadHistory(schedule?.before ?? undefined)} />}
          {schedule && (schedule.occurrences.length ? (
            <ul className="divide-y divide-line">
              {schedule.occurrences.map((event) => (
                <li key={`${event.office_hour_id}:${event.starts_at}`} className="flex flex-wrap items-center justify-between gap-2 py-2">
                  <div className="min-w-0 [overflow-wrap:anywhere]">
                    <p className="font-semibold text-ink">{event.title}</p>
                    <p className="text-sm text-ink-secondary">{attendanceDate(event.class_date)}</p>
                  </div>
                  <LinkButton variant="secondary" to={attendanceSessionPath(cohortId, event)}>{event.recorded ? 'Edit attendance' : 'Take attendance'}</LinkButton>
                </li>
              ))}
            </ul>
          ) : <p className="text-sm text-ink-secondary">No classes have started yet.</p>)}
          {schedule?.before && <Button variant="secondary" disabled={loadingSchedule} onClick={() => void loadHistory(schedule.before ?? undefined)}>Load older classes</Button>}
        </div>
      </details>
      <section className="app-surface space-y-2 p-4 sm:p-5">
        <h2 className="text-lg font-bold text-ink">Attendance summary</h2>
        {!summary && <p className="text-sm text-ink-secondary" role="status">Loading attendance…</p>}
        {summary?.data && <AttendanceSummary learners={summary.data.learners} learnerLink={(learner) => (
          <RecordLink record={{ type: 'student', id: learner.user_id, cohortId }} variant="plain" touchTarget returnLabel="Attendance summary">{learner.full_name}</RecordLink>
        )} />}
        {summary && !summary.data && <LoadError error={summary.error || 'Attendance summary could not be loaded.'} retry={() => { setSummary(undefined); setSummaryAttempt((value) => value + 1) }} />}
      </section>
    </div>
  )
}
