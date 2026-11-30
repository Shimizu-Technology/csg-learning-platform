import { formatForViewer, preservesLegacyViewerTime, resolveTimeZone, resolveViewerZone, schoolTimeZone as COURSE_TIME_ZONE } from './schoolTime'
export { schoolTimeZone as COURSE_TIME_ZONE } from './schoolTime'

const ZONE_LABELS: Record<string, string> = {
  'Pacific/Guam': 'ChST',
  'Pacific/Saipan': 'ChST',
}

const DATE_ONLY = /^\d{4}-\d{2}-\d{2}$/

function toDate(value: string | Date | null | undefined): Date | null {
  if (!value) return null
  const date = value instanceof Date ? value : new Date(value)
  return Number.isNaN(date.getTime()) ? null : date
}

/** "ChST" for Guam; otherwise the platform's short zone name (for example "HST"). */
export function timeZoneLabel(timeZone: string = COURSE_TIME_ZONE, at: Date = new Date()): string {
  if (ZONE_LABELS[timeZone]) return ZONE_LABELS[timeZone]
  try {
    const part = new Intl.DateTimeFormat('en-US', { timeZone, timeZoneName: 'short' })
      .formatToParts(at)
      .find((item) => item.type === 'timeZoneName')
    return part?.value || timeZone
  } catch {
    return timeZone
  }
}

function safeZone(timeZone: string | null | undefined) {
  if (!timeZone) return COURSE_TIME_ZONE
  try {
    new Intl.DateTimeFormat('en-US', { timeZone })
    return timeZone
  } catch {
    return COURSE_TIME_ZONE
  }
}

/** "Oct 21, 2026, 6:00 PM ChST" — a course time with its zone. */
export function formatShortDateTime(
  value: string | Date | null | undefined,
  fallback = 'TBD',
  timeZone?: string | null,
): string {
  const date = toDate(value)
  if (!date) return fallback
  const zone = safeZone(timeZone)
  const formatted = date.toLocaleString('en-US', {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
    timeZone: zone,
  })
  return `${formatted} ${timeZoneLabel(zone, date)}`
}

export function formatViewerDateTime(
  value: string | Date | null | undefined,
  fallback = 'TBD',
  timeZone?: string | null,
  legacy = () => formatShortDateTime(value, fallback, timeZone),
): string {
  const date = toDate(value)
  if (!date) return fallback
  const classZone = resolveTimeZone(timeZone)
  const viewerZone = resolveViewerZone() ?? classZone
  if (preservesLegacyViewerTime(classZone, viewerZone)) return legacy()
  return formatForViewer(date, { classZone, viewerZone })
}

/** Official or personally extended submission deadline formatted in the cohort/school time zone; hidden once closed. */
export function formatSubmissionDeadline(
  window: { submissions_close_at?: string | null; submissions_closed?: boolean; extended?: boolean } | null | undefined,
  timeZone?: string | null,
): string | null {
  if (!window?.submissions_close_at || window.submissions_closed) return null
  const date = toDate(window.submissions_close_at)
  if (!date) return null
  const classZone = resolveTimeZone(timeZone)
  const viewerZone = resolveViewerZone() ?? classZone
  const formatted = preservesLegacyViewerTime(classZone, viewerZone)
    ? `Submission deadline: ${formatShortDateTime(date, '', classZone)}`
    : `Due ${formatForViewer(date, { classZone, viewerZone })}`
  return `${formatted}${window.extended ? ' (personal extension)' : ''}`
}

/** "6:00 PM ChST" */
export function formatTime(value: string | Date | null | undefined, fallback = 'TBD', timeZone?: string | null): string {
  const date = toDate(value)
  if (!date) return fallback
  const zone = safeZone(timeZone)
  return `${date.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit', timeZone: zone })} ${timeZoneLabel(zone, date)}`
}

/** "Oct 21, 2026, 6:00 – 7:30 PM ChST", or both full times across a day or offset change. */
export function formatDateTimeRange(
  start: string | Date | null | undefined,
  end: string | Date | null | undefined,
  fallback = 'TBD',
  timeZone?: string | null,
): string {
  const startDate = toDate(start)
  if (!startDate) return fallback
  const endDate = toDate(end)
  if (!endDate) return formatShortDateTime(startDate, fallback, timeZone)
  const zone = safeZone(timeZone)
  const day = (date: Date) => date.toLocaleDateString('en-CA', { timeZone: zone })
  const startLabel = timeZoneLabel(zone, startDate)
  if (day(startDate) !== day(endDate) || startLabel !== timeZoneLabel(zone, endDate)) {
    return `${formatShortDateTime(startDate, fallback, zone)} – ${formatShortDateTime(endDate, fallback, zone)}`
  }
  const datePart = startDate.toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric', timeZone: zone })
  const time = (date: Date) => date.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit', timeZone: zone })
  return `${datePart}, ${time(startDate)} – ${time(endDate)} ${startLabel}`
}

/** Show the meeting start in each relevant zone and retain the scheduled duration. */
export function formatViewerDateTimeRange(
  start: string | Date | null | undefined,
  end: string | Date | null | undefined,
  fallback: string,
  timeZone?: string | null,
): string {
  const date = toDate(start)
  if (!date) return fallback
  const classZone = resolveTimeZone(timeZone)
  const viewerZone = resolveViewerZone() ?? classZone
  if (preservesLegacyViewerTime(classZone, viewerZone)) return formatDateTimeRange(start, end, fallback, classZone)

  const formatted = formatForViewer(date, { classZone, viewerZone })
  const endDate = toDate(end)
  const minutes = endDate ? Math.round((endDate.getTime() - date.getTime()) / 60_000) : 0
  return minutes > 0 ? `${formatted} · ${minutes} min` : formatted
}

/**
 * A course calendar date ("Oct 21, 2026"; `withYear: false` gives "Oct 21").
 * Plain "YYYY-MM-DD" values are calendar dates and are never shifted by a
 * time zone; timestamps are shown as their school date.
 */
export function formatShortDate(
  value: string | Date | null | undefined,
  fallback = '—',
  { withYear = true, weekday = false, timeZone }: { withYear?: boolean; weekday?: boolean; timeZone?: string | null } = {},
): string {
  if (!value) return fallback
  const dateOnly = typeof value === 'string' && DATE_ONLY.test(value)
  const date = dateOnly ? new Date(`${value}T00:00:00Z`) : toDate(value)
  if (!date || Number.isNaN(date.getTime())) return fallback
  return date.toLocaleDateString('en-US', {
    month: 'short',
    day: 'numeric',
    ...(withYear ? { year: 'numeric' } : {}),
    ...(weekday ? { weekday: 'short' } : {}),
    timeZone: dateOnly ? 'UTC' : safeZone(timeZone),
  })
}

/** "Friday, Nov 14" for page-header context lines, in school time; the year only when it isn't this year (spec §2). */
export function formatHeaderDate(at: Date = new Date(), now: Date = new Date()): string {
  const year = (date: Date) => new Intl.DateTimeFormat('en-US', { timeZone: COURSE_TIME_ZONE, year: 'numeric' }).format(date)
  return new Intl.DateTimeFormat('en-US', { timeZone: COURSE_TIME_ZONE, weekday: 'long', month: 'short', day: 'numeric', ...(year(at) === year(now) ? {} : { year: 'numeric' }) }).format(at)
}
