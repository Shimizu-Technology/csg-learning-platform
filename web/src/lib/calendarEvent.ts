export type CalendarEvent = {
  kind: 'meeting' | 'live-class' | 'office-hours'
  id: number | string
  title: string
  startsAt: string
  endsAt: string
  path: string
}

export type ClassOccurrence = {
  office_hour_id?: number
  id?: number | string
  kind?: string
  event_kind?: string
  title?: string
  starts_at?: string | null
  ends_at?: string | null
}

export function scheduledSessionEvent(session: ClassOccurrence, path: string): CalendarEvent | null {
  const id = session.office_hour_id ?? session.id
  const kind = session.kind ?? session.event_kind
  if ((kind !== 'live_class' && kind !== 'office_hours') || id == null || !session.starts_at || !session.ends_at) return null
  const isLiveClass = kind === 'live_class'
  return {
    kind: isLiveClass ? 'live-class' : 'office-hours',
    id,
    title: session.title || (isLiveClass ? 'Live class' : 'Office hours'),
    startsAt: session.starts_at,
    endsAt: session.ends_at,
    path,
  }
}

const escapeText = (value: string) => value.replace(/\\/g, '\\\\').replace(/\r\n|\r|\n/g, '\\n').replace(/([,;])/g, '\\$1')
const utc = (date: Date) => date.toISOString().replace(/[-:]|\.\d{3}/g, '')

function foldLine(line: string): string {
  let folded = ''
  let bytes = 0
  for (const character of line) {
    const code = character.codePointAt(0)!
    const size = code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4
    if (bytes + size > 75) {
      folded += '\r\n '
      bytes = 1
    }
    folded += character
    bytes += size
  }
  return folded
}

// Both calendar formats use the same export fields.
function calendarFields(event: CalendarEvent, schoolName: string, appUrl: string) {
  const start = new Date(event.startsAt)
  const end = new Date(event.endsAt)
  if (!Number.isFinite(start.getTime()) || !Number.isFinite(end.getTime()) || end <= start) return null
  return {
    start: utc(start),
    end: utc(end),
    summary: `${event.title} (${schoolName})`,
    url: new URL(event.path, appUrl),
  }
}

export function googleCalendarUrl(event: CalendarEvent, schoolName: string, appUrl: string): string | null {
  const fields = calendarFields(event, schoolName, appUrl)
  if (!fields) return null
  const params = {
    action: 'TEMPLATE',
    text: fields.summary,
    dates: `${fields.start}/${fields.end}`,
    details: `Open in Hafa Class: ${fields.url.href}`,
    location: '',
  }
  const query = Object.entries(params).map(([key, value]) => `${key}=${encodeURIComponent(value)}`).join('&')
  return `https://calendar.google.com/calendar/render?${query}`
}

export function calendarFile(event: CalendarEvent, school: { slug: string; name: string }, appUrl: string, now = new Date()) {
  const fields = calendarFields(event, school.name, appUrl)
  if (!fields) return null
  // Recurring sessions share an ID. The UTC start identifies one occurrence.
  const occurrence = event.kind === 'meeting' ? '' : `-${fields.start}`
  const key = `${school.slug}-${event.kind}-${encodeURIComponent(event.id)}${occurrence}`
  const content = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Shimizu Technology//Hafa Class//EN',
    'BEGIN:VEVENT',
    `UID:${key}@${fields.url.host}`,
    `DTSTAMP:${utc(now)}`,
    `DTSTART:${fields.start}`,
    `DTEND:${fields.end}`,
    `SUMMARY:${escapeText(fields.summary)}`,
    `URL:${fields.url.href}`,
    'END:VEVENT',
    'END:VCALENDAR',
    '',
  ].map(foldLine).join('\r\n')
  return { filename: `${key}.ics`, content }
}
