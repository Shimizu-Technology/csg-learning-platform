// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { TakeAttendance } from './TakeAttendance'
import type { AttendanceSession } from '../../types/attendance'
import { withLeaveGuard } from '../../test/TestRouter'

const api = vi.hoisted(() => ({ getAttendanceSession: vi.fn(), saveAttendance: vi.fn() }))
vi.mock('../../lib/api', () => ({ api }))

const occurrence = '2026-12-03T05:30:00.000000Z'
const fixture: AttendanceSession = {
  session: { office_hour_id: 7, title: 'Synthetic Web Class', starts_at: occurrence, class_date: '2026-12-02' },
  recorded: false,
  revision: 'initial-revision',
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
  const router = createMemoryRouter(withLeaveGuard([
    { path: '/admin/cohorts/:cohortId/attendance/:officeHourId', element: <TakeAttendance /> },
    { path: '/admin/cohorts/:cohortId', element: <p>Schedule page</p> },
  ]), { initialEntries: [`/admin/cohorts/5/attendance/7?occurrence=${encodeURIComponent(occurrence)}`] })
  await act(async () => root.render(<RouterProvider router={router} />))
}

function statusButton(name: string, status: string) {
  const row = host.querySelector(`[aria-label="Attendance for ${name}"]`)!
  return Array.from(row.querySelectorAll('button')).find((button) => button.textContent === status)!
}

async function save() {
  await act(async () => host.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
}

it.each([
  ['Present', 'success', 'check'],
  ['Late', 'warning', 'clock'],
  ['Absent', 'danger', 'x'],
  ['Excused', 'info', 'shield-check'],
])('shows the %s colors and icon only when selected', async (label, color, icon) => {
  await render()
  const selected = statusButton('Rowan Example', label)
  if (label === 'Present') {
    await act(async () => statusButton('Rowan Example', 'Absent').click())
  }
  expect(selected.getAttribute('aria-pressed')).toBe('false')
  await act(async () => selected.click())

  expect(selected.getAttribute('aria-pressed')).toBe('true')
  expect([...selected.classList]).toEqual(expect.arrayContaining([
    `border-${color}-line`, `bg-${color}-soft`, `text-${color}-ink`,
  ]))
  expect(selected.querySelector(`svg.lucide-${icon}[aria-hidden="true"]`)).not.toBeNull()

  const unselected = Array.from(selected.parentElement!.querySelectorAll('button[aria-pressed="false"]'))
  expect(unselected).toHaveLength(3)
  for (const button of unselected) {
    expect(button.classList.contains('border-line')).toBe(true)
    expect(button.querySelector('svg')).toBeNull()
  }
})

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
  api.saveAttendance.mockResolvedValue({ data: { ...fixture, revision: 'after-save', recorded: true, roster } })
  await save()
  expect(api.saveAttendance).toHaveBeenCalledWith(5, 7, occurrence, fixture.revision,
    roster.map(({ enrollment_id, status, note }) => ({ enrollment_id, status, note })))
  expect(host.querySelector('[role="status"]')?.textContent).toBe('Attendance saved.')
  expect(statusButton('Rowan Example', 'Absent').getAttribute('aria-pressed')).toBe('true')
  expect(host.querySelector('h1')?.textContent).toBe('Edit attendance')
  expect(window.dispatchEvent(new Event('beforeunload', { cancelable: true }))).toBe(true)
})

it('reloads the latest marks and revision after a conflict', async () => {
  await render()
  await act(async () => statusButton('Rowan Example', 'Excused').click())
  api.saveAttendance.mockResolvedValueOnce({ data: null, status: 409, error: 'Attendance changed. Reload before saving.' })
  await save()
  expect(host.querySelector('[role="alert"]')?.textContent).toMatch(/Attendance changed/)
  const submit = host.querySelector<HTMLButtonElement>('button[type="submit"]')!
  const reload = [...host.querySelectorAll('button')].find((button) => button.textContent === 'Reload attendance')!
  expect(submit.disabled).toBe(true)
  expect(reload.parentElement).toBe(submit.parentElement)
  expect(submit.parentElement?.classList.contains('gap-2')).toBe(true)
  api.getAttendanceSession.mockResolvedValueOnce({ data: { ...fixture, recorded: true, revision: 'new-revision',
    roster: [{ ...fixture.roster[0], status: 'absent' }, fixture.roster[1]] } })
  await act(async () => [...host.querySelectorAll('button')].find((button) => button.textContent === 'Reload attendance')?.click())
  expect(statusButton('Rowan Example', 'Absent').getAttribute('aria-pressed')).toBe('true')
  expect(window.dispatchEvent(new Event('beforeunload', { cancelable: true }))).toBe(true)
  await act(async () => statusButton('Taylor Example', 'Late').click())
  await save()
  expect(api.saveAttendance).toHaveBeenLastCalledWith(5, 7, occurrence, 'new-revision', [
    { enrollment_id: 21, status: 'absent', note: null },
    { enrollment_id: 22, status: 'late', note: null },
  ])
})

it('warns on browser unload and asks before leaving unsaved marks', async () => {
  await render()
  await act(async () => statusButton('Rowan Example', 'Absent').click())
  expect(window.dispatchEvent(new Event('beforeunload', { cancelable: true }))).toBe(false)
  await act(async () => host.querySelector('a')?.click())
  const button = (name: string) => [...document.querySelectorAll<HTMLButtonElement>('[role="dialog"] button')].find((item) => item.textContent === name)
  expect(button('Keep editing')).toBeDefined()
  expect(document.querySelector('[role="dialog"]')?.closest('.space-y-5')).toBeNull()
  await act(async () => button('Keep editing')?.click())
  expect(statusButton('Rowan Example', 'Absent').getAttribute('aria-pressed')).toBe('true')
  await act(async () => host.querySelector('a')?.click())
  await act(async () => button('Discard changes and leave')?.click())
  expect(host.textContent).toBe('Schedule page')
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
