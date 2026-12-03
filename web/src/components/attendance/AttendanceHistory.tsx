import { useEffect, useId, useState } from 'react'
import { Badge } from '../ui/Badge'
import { LoadError } from '../shared/LoadError'
import { RecordLink } from '../shared/RecordLink'
import { api } from '../../lib/api'
import { attendanceDate, attendanceStatusLabels } from '../../lib/attendance'
import type { AttendanceHistory as History, AttendanceSummary } from '../../types/attendance'

export function AttendanceFlag({ summary }: { summary?: AttendanceSummary }) {
  if (!summary?.at_or_over_attendance_threshold) return null
  return <Badge tone="warning">Attendance: {summary.absences} missed (limit {summary.absence_threshold})</Badge>
}

export function AttendanceHistory({ data, cohortId, showFlag = false }: { data: History; cohortId?: number; showFlag?: boolean }) {
  const { summary, history } = data
  const headingId = useId()
  return (
    <section className="app-surface space-y-3 p-4 sm:p-5" aria-labelledby={headingId}>
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 id={headingId} className="text-lg font-bold text-ink">Attendance{cohortId && <> · <RecordLink record={{ type: 'cohort', id: cohortId }} touchTarget>{data.cohort_name}</RecordLink></>}</h2>
        {showFlag && <AttendanceFlag summary={summary} />}
      </div>
      <p className="text-sm text-ink-secondary">
        {summary.attendance_sessions_taken} recorded · {summary.absences} missed · {summary.lates} late · {summary.excused} excused
      </p>
      {!showFlag && summary.at_or_over_attendance_threshold && summary.absence_threshold !== undefined && <p className="text-sm text-ink-secondary">Attendance limit reached ({summary.absence_threshold} missed classes).</p>}
      {history.length > 0 ? (
        <ul className="divide-y divide-line">
          {history.map((mark) => (
            <li key={mark.id} className="flex min-h-11 flex-wrap items-center justify-between gap-x-4 gap-y-1 py-2 text-sm">
              <div className="min-w-0 [overflow-wrap:anywhere]">
                <span className="font-medium text-ink">{mark.title}</span>
                {' · '}
                <time dateTime={mark.class_date} className="text-ink-secondary">{attendanceDate(mark.class_date)}</time>
              </div>
              <span className="font-medium text-ink">{attendanceStatusLabels[mark.status]}</span>
            </li>
          ))}
        </ul>
      ) : <p className="text-sm text-ink-secondary">No attendance has been recorded yet.</p>}
    </section>
  )
}

export function LearnerAttendance({ enabled, cohortId, enrollmentId, showCohort }: {
  enabled: boolean
  cohortId: number
  enrollmentId?: number
  showCohort?: boolean
}) {
  if (!enabled) return null
  return <AttendanceResource key={`${cohortId}:${enrollmentId ?? 'me'}`} cohortId={cohortId} enrollmentId={enrollmentId} showCohort={showCohort} />
}

function AttendanceResource({ cohortId, enrollmentId, showCohort }: { cohortId: number; enrollmentId?: number; showCohort?: boolean }) {
  const [response, setResponse] = useState<Awaited<ReturnType<typeof api.getMyAttendance>>>()
  const [attempt, setAttempt] = useState(0)
  useEffect(() => {
    const controller = new AbortController()
    const request = enrollmentId ? api.getLearnerAttendance(cohortId, enrollmentId, controller.signal) : api.getMyAttendance(cohortId, controller.signal)
    void request.then((result) => {
      if (!controller.signal.aborted) setResponse(result)
    }).catch(() => {
      if (!controller.signal.aborted) setResponse({ data: null, error: 'Attendance could not be loaded.' })
    })
    return () => controller.abort()
  }, [cohortId, enrollmentId, attempt])
  if (!response) return <p className="text-sm text-ink-secondary" role="status">Loading attendance…</p>
  if (response.errorCode === 'feature_disabled') return null
  if (!response.data) return <LoadError error={response.error || 'Attendance could not be loaded.'} retry={() => { setResponse(undefined); setAttempt((value) => value + 1) }} />
  return <AttendanceHistory data={response.data} cohortId={showCohort ? cohortId : undefined} showFlag={Boolean(enrollmentId)} />
}
