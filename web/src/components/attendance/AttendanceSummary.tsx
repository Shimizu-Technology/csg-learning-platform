import type { ReactNode } from 'react'
import type { AttendanceLearner } from '../../types/attendance'
import { AttendanceFlag } from './AttendanceHistory'

export function AttendanceSummary({ learners, learnerLink }: { learners: AttendanceLearner[]; learnerLink?: (learner: AttendanceLearner) => ReactNode }) {
  if (learners.length === 0) return <p className="text-sm text-ink-secondary">No learners enrolled.</p>
  return (
    <ul className="divide-y divide-line">
      {learners.map((learner) => (
        <li key={learner.enrollment_id} className="grid gap-2 py-3 sm:grid-cols-[minmax(0,1fr)_minmax(0,1fr)] sm:items-center">
          <div className="min-w-0 [overflow-wrap:anywhere]">
            <div className="font-semibold text-ink">{learnerLink ? learnerLink(learner) : learner.full_name}</div>
            <AttendanceFlag summary={learner} />
          </div>
          <dl className="grid grid-cols-4 gap-1.5 text-sm tabular-nums">
            {[
              ['Missed', learner.absences],
              ['Late', learner.lates],
              ['Excused', learner.excused],
              ['Recorded', learner.attendance_sessions_taken],
            ].map(([label, count]) => <div key={label}><dt className="text-ink-secondary">{label}</dt><dd className="font-semibold text-ink">{count}</dd></div>)}
          </dl>
        </li>
      ))}
    </ul>
  )
}
