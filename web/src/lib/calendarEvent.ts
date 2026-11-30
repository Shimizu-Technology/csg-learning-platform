export type CalendarEvent = {
  kind: 'meeting' | 'live-class'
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

export function liveClassEvent(session: ClassOccurrence, path: string): CalendarEvent | null {
  const id = session.office_hour_id ?? session.id
  if ((session.kind ?? session.event_kind) !== 'live_class' || id == null || !session.starts_at || !session.ends_at) return null
  return { kind: 'live-class', id, title: session.title || 'Live class', startsAt: session.starts_at, endsAt: session.ends_at, path }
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

export function calendarFile(event: CalendarEvent, school: { slug: string; name: string }, appUrl: string, now = new Date()) {
  const start = new Date(event.startsAt)
  const end = new Date(event.endsAt)
  if (!Number.isFinite(start.getTime()) || !Number.isFinite(end.getTime()) || end <= start) return null
  // Recurring classes share an ID. The UTC start identifies one occurrence.
  const occurrence = event.kind === 'live-class' ? `-${utc(start)}` : ''
  const key = `${school.slug}-${event.kind}-${encodeURIComponent(event.id)}${occurrence}`
  const url = new URL(event.path, appUrl)
  const content = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Shimizu Technology//Hafa Class//EN',
    'BEGIN:VEVENT',
    `UID:${key}@${url.host}`,
    `DTSTAMP:${utc(now)}`,
    `DTSTART:${utc(start)}`,
    `DTEND:${utc(end)}`,
    `SUMMARY:${escapeText(`${event.title} (${school.name})`)}`,
    `URL:${url.href}`,
    'END:VEVENT',
    'END:VCALENDAR',
    '',
  ].map(foldLine).join('\r\n')
  return { filename: `${key}.ics`, content }
}
