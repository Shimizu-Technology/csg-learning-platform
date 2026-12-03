import type { AttendanceOccurrence, AttendanceStatus } from '../types/attendance'

export const attendanceStatuses: AttendanceStatus[] = ['present', 'late', 'absent', 'excused']

export const attendanceStatusLabels: Record<AttendanceStatus, string> = {
  present: 'Present',
  late: 'Late',
  absent: 'Absent',
  excused: 'Excused',
}

export function attendanceSessionPath(cohortId: number, session: Pick<AttendanceOccurrence, 'office_hour_id' | 'starts_at'>) {
  return `/admin/cohorts/${cohortId}/attendance/${session.office_hour_id}?occurrence=${encodeURIComponent(session.starts_at)}`
}

export function attendanceDate(date: string) {
  return new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeZone: 'UTC' }).format(new Date(`${date}T12:00:00Z`))
}
