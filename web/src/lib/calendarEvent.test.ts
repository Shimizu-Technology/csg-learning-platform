import { expect, it } from 'vitest'
import { calendarFile, liveClassEvent } from './calendarEvent'

it('exports one Chicago live class across the March 2027 DST jump', () => {
  const event = liveClassEvent({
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
