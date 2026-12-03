// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { TakeAttendance } from './TakeAttendance'
import type { AttendanceSession } from '../../types/attendance'

const api = vi.hoisted(() => ({ getAttendanceSession: vi.fn(), saveAttendance: vi.fn() }))
vi.mock('../../lib/api', () => ({ api }))

const occurrence = '2026-12-03T05:30:00.000000Z'
const fixture: AttendanceSession = {
  session: { office_hour_id: 7, title: 'Synthetic Web Class', starts_at: occurrence, class_date: '2026-12-02' },
  recorded: false,
  roster: [
    { enrollment_id: 21, full_name: 'Rowan Example', status: 'present', note: null },
    { enrollment_id: 22, full_name: 'Taylor Example', status: 'present', note: null },
  ],
}

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>

beforeEach(() => {
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
  vi.resetAllMocks()
  api.getAttendanceSession.mockResolvedValue({ data: fixture })
})

afterEach(() => {
  act(() => root.unmount())
  host.remove()
})

async function render() {
  await act(async () => root.render(
    <MemoryRouter initialEntries={[`/admin/cohorts/5/attendance/7?occurrence=${encodeURIComponent(occurrence)}`]}>
      <Routes><Route path="/admin/cohorts/:cohortId/attendance/:officeHourId" element={<TakeAttendance />} /></Routes>
    </MemoryRouter>,
  ))
}

function statusButton(name: string, status: string) {
  const row = host.querySelector(`[aria-label="Attendance for ${name}"]`)!
  return Array.from(row.querySelectorAll('button')).find((button) => button.textContent === status)!
}

async function save() {
  await act(async () => host.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
}

it('starts present, saves the full roster, and shows the stored status on reopen', async () => {
  await render()
  expect(statusButton('Rowan Example', 'Present').getAttribute('aria-pressed')).toBe('true')
  expect(statusButton('Taylor Example', 'Present').getAttribute('aria-pressed')).toBe('true')
  await act(async () => statusButton('Rowan Example', 'Absent').click())
  const note = host.querySelector<HTMLInputElement>('[aria-label="Note for Rowan Example (optional)"]')!
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(note, 'Approved makeup')
    note.dispatchEvent(new Event('input', { bubbles: true }))
  })
  const roster = [{ ...fixture.roster[0], status: 'absent', note: 'Approved makeup' }, fixture.roster[1]]
  api.saveAttendance.mockResolvedValue({ data: { ...fixture, recorded: true, roster } })
  await save()
  expect(api.saveAttendance).toHaveBeenCalledWith(5, 7, occurrence,
    roster.map(({ enrollment_id, status, note }) => ({ enrollment_id, status, note })))
  expect(host.querySelector('[role="status"]')?.textContent).toBe('Attendance saved.')
  expect(statusButton('Rowan Example', 'Absent').getAttribute('aria-pressed')).toBe('true')
  expect(host.querySelector('h1')?.textContent).toBe('Edit attendance')
})

it('keeps edited marks available after a save fails', async () => {
  await render()
  await act(async () => statusButton('Rowan Example', 'Excused').click())
  api.saveAttendance.mockResolvedValue({ data: null, error: 'Try saving again.' })
  await save()
  expect(host.querySelector('[role="alert"]')?.textContent).toBe('Try saving again.')
  expect(statusButton('Rowan Example', 'Excused').getAttribute('aria-pressed')).toBe('true')
  expect(host.querySelector<HTMLButtonElement>('button[type="submit"]')?.disabled).toBe(false)
})
