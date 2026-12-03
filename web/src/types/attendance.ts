import type { components } from './api.generated'

type AttendanceSchemas = components['schemas']

export type AttendanceSummary = AttendanceSchemas['AttendanceSummary']
export type AttendanceLearner = AttendanceSchemas['AttendanceSummaryResponse']['learners'][number]
export type AttendanceHistory = AttendanceSchemas['AttendanceHistory']
export type AttendanceOccurrence = AttendanceSchemas['AttendanceOccurrence']
export type AttendanceSession = AttendanceSchemas['AttendanceSession']
export type AttendanceMark = Omit<AttendanceSession['roster'][number], 'full_name'>
export type AttendanceStatus = AttendanceMark['status']
export type AttendanceSettings = Pick<AttendanceSchemas['FeatureSettingsData'],
  'attendance_absence_threshold' | 'attendance_absence_threshold_default' | 'attendance_lates_per_absence' |
  'attendance_notify_observers' | 'attendance_inherited'>
