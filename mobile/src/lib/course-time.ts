import { formatForViewer, isValidTimeZone, preservesLegacyViewerTime, resolveClassTimeZone, resolveTimeZone, resolveViewerZone, schoolTimeLabel } from './school-time';
export { schoolTimeZone as COURSE_TIME_ZONE, schoolTimeZoneLabel as COURSE_TIME_ZONE_LABEL } from './school-time';

const DATE_ONLY = /^\d{4}-\d{2}-\d{2}$/;

function toDate(value: string | Date | null | undefined): Date | null {
  if (!value) return null;
  const date = value instanceof Date ? value : new Date(value);
  return Number.isNaN(date.getTime()) ? null : date;
}

function format(date: Date, options: Intl.DateTimeFormatOptions, timeZone: string) {
  return new Intl.DateTimeFormat('en-US', { ...options, timeZone }).format(date);
}

/** "Oct 21, 6:00 PM ChST" (add `withYear` for "Oct 21, 2026, 6:00 PM ChST"). */
export function formatCourseDateTime(value: string | Date | null | undefined, { fallback = 'TBD', withYear = false, weekday = false, timeZone }: { fallback?: string; withYear?: boolean; weekday?: boolean; timeZone?: string | null } = {}) {
  const date = toDate(value);
  if (!date) return fallback;
  const zone = resolveTimeZone(timeZone);
  const formatted = format(date, {
    ...(weekday ? { weekday: 'short' } : {}),
    month: 'short',
    day: 'numeric',
    ...(withYear ? { year: 'numeric' } : {}),
    hour: 'numeric',
    minute: '2-digit',
  }, zone);
  return `${formatted} ${schoolTimeLabel(date, zone)}`;
}

export function formatViewerDateTime(
  value: string | Date | null | undefined,
  options: Parameters<typeof formatCourseDateTime>[1] = {},
  legacy = (zone: string) => formatCourseDateTime(value, { ...options, timeZone: zone }),
  includeDateOutsideWeek = true,
): string {
  const date = toDate(value);
  if (!date) return options.fallback ?? 'TBD';
  const classZone = resolveClassTimeZone(options.timeZone);
  const viewerZone = resolveViewerZone() ?? classZone;
  if (preservesLegacyViewerTime(classZone, viewerZone)) return legacy(classZone);
  return formatForViewer(date, { classZone, viewerZone, includeDateOutsideWeek });
}

/** Official or personally extended submission deadline formatted in the cohort/school time zone; hidden once closed. */
export function formatSubmissionDeadline(
  window: { submissions_close_at?: string | null; submissions_closed?: boolean; extended?: boolean } | null | undefined,
  timeZone?: string | null,
): string | null {
  if (!window?.submissions_close_at || window.submissions_closed) return null;
  const date = toDate(window.submissions_close_at);
  if (!date) return null;
  const classZone = resolveClassTimeZone(timeZone);
  const viewerZone = resolveViewerZone() ?? classZone;
  const formatted = preservesLegacyViewerTime(classZone, viewerZone)
    ? `Submission deadline: ${formatCourseDateTime(date, { withYear: true, timeZone: classZone })}`
    : `Due ${formatForViewer(date, { classZone, viewerZone })}`;
  return `${formatted}${window.extended ? ' (personal extension)' : ''}`;
}

/** "Wed 6:00 PM ChST" — a time this week. */
export function formatCourseWeekdayTime(value: string | Date | null | undefined, fallback = 'TBD', timeZone?: string | null) {
  const date = toDate(value);
  if (!date) return fallback;
  const zone = resolveTimeZone(timeZone);
  return `${format(date, { weekday: 'short', hour: 'numeric', minute: '2-digit' }, zone)} ${schoolTimeLabel(date, zone)}`;
}

/** "6:00 PM ChST" */
export function formatCourseTime(value: string | Date | null | undefined, fallback = 'TBD', timeZone?: string | null) {
  const date = toDate(value);
  if (!date) return fallback;
  const zone = resolveTimeZone(timeZone);
  return `${format(date, { hour: 'numeric', minute: '2-digit' }, zone)} ${schoolTimeLabel(date, zone)}`;
}

/** "Wed, Oct 21, 6:00 – 7:30 PM ChST", or two full times across a day or offset change. */
export function formatCourseTimeRange(start: string | Date | null | undefined, end: string | Date | null | undefined, fallback = 'TBD', timeZone?: string | null) {
  const startDate = toDate(start);
  if (!startDate) return fallback;
  const zone = resolveTimeZone(timeZone);
  const endDate = toDate(end);
  if (!endDate) return formatCourseDateTime(startDate, { fallback, weekday: true, timeZone: zone });
  const day = (date: Date) => format(date, { year: 'numeric', month: '2-digit', day: '2-digit' }, zone);
  const startLabel = schoolTimeLabel(startDate, zone);
  if (day(startDate) !== day(endDate) || startLabel !== schoolTimeLabel(endDate, zone)) return `${formatCourseDateTime(startDate, { weekday: true, timeZone: zone })} – ${formatCourseDateTime(endDate, { weekday: true, timeZone: zone })}`;
  const time = (date: Date) => format(date, { hour: 'numeric', minute: '2-digit' }, zone);
  return `${format(startDate, { weekday: 'short', month: 'short', day: 'numeric' }, zone)}, ${time(startDate)} – ${time(endDate)} ${startLabel}`;
}

export function formatViewerTimeRange(start: string, end: string, fallback: string, timeZone?: string | null, host?: { instructor_time_zone?: string | null; instructor_name: string }) {
  const date = toDate(start);
  if (!date) return fallback;
  const instructorZone = isValidTimeZone(host?.instructor_time_zone) ? host.instructor_time_zone : undefined;
  const classZone = resolveClassTimeZone(instructorZone ?? timeZone);
  const viewerZone = resolveViewerZone();
  if (preservesLegacyViewerTime(classZone, viewerZone)) return formatCourseTimeRange(start, end, fallback, classZone);

  const secondaryName = instructorZone ? host?.instructor_name.split(' ')[0] : undefined;
  const formatted = formatForViewer(date, { classZone, viewerZone, secondaryName });
  const endDate = toDate(end);
  const minutes = endDate ? Math.round((endDate.getTime() - date.getTime()) / 60_000) : 0;
  return minutes > 0 ? `${formatted} · ${minutes} min` : formatted;
}

/**
 * A course calendar date ("Wed, Oct 21"). Plain "YYYY-MM-DD" values are
 * calendar dates and are never shifted by a time zone; timestamps are shown
 * as their school or cohort date.
 */
export function formatCourseDate(value: string | Date | null | undefined, { fallback = '—', withYear = false, weekday = false, timeZone }: { fallback?: string; withYear?: boolean; weekday?: boolean; timeZone?: string | null } = {}) {
  if (!value) return fallback;
  const dateOnly = typeof value === 'string' && DATE_ONLY.test(value);
  const date = dateOnly ? new Date(`${value}T00:00:00Z`) : toDate(value);
  if (!date || Number.isNaN(date.getTime())) return fallback;
  // Reject impossible calendar dates such as 2026-02-31 instead of rolling them over.
  if (dateOnly && date.toISOString().slice(0, 10) !== value) return fallback;
  return format(date, {
    ...(weekday ? { weekday: 'short' } : {}),
    month: 'short',
    day: 'numeric',
    ...(withYear ? { year: 'numeric' } : {}),
  }, dateOnly ? 'UTC' : resolveTimeZone(timeZone));
}

