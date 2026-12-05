import { expect, it } from 'vitest'
import { calendarFile, googleCalendarUrl, scheduledSessionEvent } from './calendarEvent'

it('exports one Chicago live class across the March 2027 DST jump', () => {
  const event = scheduledSessionEvent({
    kind: 'live_class', office_hour_id: 12, title: 'Loops, arrays; review',
    starts_at: '2027-03-14T01:45:00-06:00', ends_at: '2027-03-14T03:15:00-05:00',
  }, '/dashboard?cohort_id=8')!
  const school = { slug: 'actualize', name: 'Actualize' }
  const app = 'https://learn.example.test'
  const file = calendarFile(event, school, app, new Date('2027-03-01T12:00:00Z'))!
  expect(file.content).toContain('DTSTART:20270314T074500Z\r\nDTEND:20270314T081500Z\r\n')
  expect(file.content).toContain('SUMMARY:Loops\\, arrays\\; review (Actualize)\r\n')
  expect(file.content).toContain('URL:https://learn.example.test/dashboard?cohort_id=8\r\n')
  expect(file.content.match(/BEGIN:VEVENT/g)).toHaveLength(1)
  expect(file.content).toContain('UID:actualize-live-class-12-20270314T074500Z@learn.example.test\r\n')
  expect(calendarFile({ ...event, startsAt: '2027-03-14T07:45:00Z' }, school, app)?.filename).toBe(file.filename)
})

it('keeps the booking UID when its time changes and folds UTF-8 within 75 bytes', () => {
  const event = {
    kind: 'meeting' as const, id: 44, title: 'Résumé '.repeat(13), path: '/meetings?booking_id=44',
    startsAt: '2027-03-14T07:45:00Z', endsAt: '2027-03-14T08:15:00Z',
  }
  const school = { slug: 'actualize', name: 'Actualize' }
  const app = 'https://learn.example.test'
  const file = calendarFile(event, school, app)!
  expect(file.content.split('\r\n').every((line) => new TextEncoder().encode(line).length <= 75)).toBe(true)
  expect(file.content.replace(/\r\n /g, '')).toContain(`SUMMARY:${event.title} (Actualize)`)
  const moved = calendarFile({ ...event, startsAt: '2027-03-14T08:00:00Z' }, school, app)
  expect(moved?.filename).toBe(file.filename)
  expect(calendarFile({ ...event, endsAt: event.startsAt }, school, app)).toBeNull()
})


it.each([
  ['2027-03-14T01:45:00-06:00', '2027-03-14T03:15:00-05:00', '20270314T074500Z/20270314T081500Z'],
  ['2027-03-14T00:30:00+10:00', '2027-03-14T03:45:00+10:00', '20270313T143000Z/20270313T174500Z'],
])('encodes the calendar export fields and converts %s to UTC', (startsAt, endsAt, dates) => {
  const event = {
    kind: 'office-hours' as const, id: 42, title: 'Résumé & Q+A #1',
    startsAt, endsAt, path: '/dashboard?cohort_id=8&view=schedule',
    meeting_url: 'https://meet.example.test/private-room',
    description: 'Private instructor notes',
    location: 'Private address',
    token: 'private-feed-token',
  }
  const school = { slug: 'demo', name: 'Demo School' }
  const app = 'https://learn.example.test'
  const ics = calendarFile(event, school, app)!.content.replace(/\r\n /g, '')
  const url = googleCalendarUrl(event, school.name, app)!
  expect(url).toContain('text=R%C3%A9sum%C3%A9%20%26%20Q%2BA%20%231')
  expect(url).toContain(`dates=${encodeURIComponent(dates)}`)
  expect(url).toContain('cohort_id%3D8%26view%3Dschedule')
  const parsed = new URL(url)
  expect(parsed.origin + parsed.pathname).toBe('https://calendar.google.com/calendar/render')
  const [start, end] = dates.split('/')
  expect(ics).toContain(`DTSTART:${start}\r\nDTEND:${end}\r\n`)
  expect(ics).toContain(`SUMMARY:${event.title} (Demo School)\r\n`)
  expect(ics).toContain(`URL:${app}${event.path}\r\n`)
  expect(ics).not.toContain('LOCATION:')
  expect(Object.fromEntries(parsed.searchParams)).toEqual({
    action: 'TEMPLATE',
    text: 'Résumé & Q+A #1 (Demo School)',
    dates,
    details: `Open in Hafa Class: ${app}${event.path}`,
    location: '',
  })
  expect(googleCalendarUrl({ ...event, endsAt: startsAt }, school.name, app)).toBeNull()
  expect(googleCalendarUrl({ ...event, startsAt: 'invalid' }, school.name, app)).toBeNull()
})
