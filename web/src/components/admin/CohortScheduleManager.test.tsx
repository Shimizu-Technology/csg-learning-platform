// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { CohortScheduleManager } from './CohortScheduleManager'
const api = vi.hoisted(() => ({ getOfficeHours: vi.fn(), createOfficeHour: vi.fn() }))
vi.mock('../../lib/api', () => ({ api }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ schoolSlug: 'csg', user: null, enrollments: [] }) }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn() }) }))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => vi.fn() }))
it('saves office hours description and timezone with wall-clock times', async () => {
  api.getOfficeHours.mockResolvedValue({ data: { office_hours: [] } }); api.createOfficeHour.mockResolvedValue({ data: {} })
  const container = document.createElement('div'); document.body.append(container); const root = createRoot(container)
  try {
    await act(async () => root.render(<CohortScheduleManager cohortId={1} canManage canManageLearningSchedule={false} />))
    await act(async () => [...container.querySelectorAll('button')].find(button => button.textContent === 'Add session')!.click())
    const set = async (name: string, value: string) => act(async () => {
      const label = [...container.querySelectorAll('label')].find(label => label.textContent?.startsWith(name))!
      const el = label.querySelector('input,textarea')!
      Object.getOwnPropertyDescriptor(el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype, 'value')!.set!.call(el, value)
      el.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await set('Title', 'Practice help'); await set('Starts', '2026-12-01T10:00'); await set('Ends', '2026-12-01T11:00')
    await set('Description', 'Bring your exercises'); await set('Timezone', 'Asia/Tokyo')
    await act(async () => container.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
    expect(api.createOfficeHour).toHaveBeenCalledWith(1, expect.objectContaining({ description: 'Bring your exercises', timezone: 'Asia/Tokyo', starts_at: '2026-12-01T10:00', ends_at: '2026-12-01T11:00' }))
  } finally { act(() => root.unmount()); container.remove() }
})

it('stacks the session details above all row actions on phones and shows recorded attendance', async () => {
  const starts = '2026-12-02T16:00:00.000Z'
  const ends = '2026-12-02T17:00:00.000Z'
  vi.useFakeTimers()
  vi.setSystemTime(new Date('2026-12-02T15:50:00.000Z'))
  const event = {
    id: 10, title: 'Example live class', starts_at: starts, ends_at: ends, timezone: 'America/Chicago',
    recurrence: 'once', event_kind: 'live_class', meeting_url: 'https://example.test/class',
  }
  api.getOfficeHours.mockResolvedValue({ data: { office_hours: [{ ...event,
    attendance_occurrence: { office_hour_id: event.id, title: event.title, starts_at: starts, class_date: '2026-12-02', recorded: true },
  }] } })
  const host = document.createElement('div')
  const root = createRoot(host)
  try {
    await act(async () => root.render(<MemoryRouter><CohortScheduleManager cohortId={1} canManage canManageLearningSchedule={false} attendanceEnabled /></MemoryRouter>))
    const row = host.querySelector('section > div')!
    const details = row.firstElementChild!
    const actions = row.lastElementChild!
    expect(row.classList.contains('flex-col')).toBe(true)
    expect(details.textContent).toContain('Example live class')
    expect(details.querySelector('p')?.textContent).toContain('Live class')
    expect(actions.classList.contains('flex-wrap')).toBe(true)
    expect([...actions.querySelectorAll('a, button')].map((control) => control.getAttribute('aria-label') || control.textContent)).toEqual([
      'Edit attendance', 'Edit Example live class', 'Delete Example live class', 'Add to calendar', 'Add to Google Calendar',
    ])
    expect(actions.textContent).toContain('Taken')
    expect(actions.querySelector('a')?.search).toContain(encodeURIComponent(starts))
    expect(actions.querySelector('a')?.dataset.variant).toBe('secondary')
  } finally {
    act(() => root.unmount())
    vi.useRealTimers()
  }
})

it('switches the attendance link and refreshes when the next weekly class enters the window', async () => {
  vi.useFakeTimers()
  const date = '2026-12-02T16:00:00.000Z'
  const previous = '2026-11-25T16:00:00.000Z'
  vi.setSystemTime(new Date('2026-12-02T15:44:45.000Z'))
  const event = {
    id: 10, office_hour_id: 10, title: 'Example live class', starts_at: previous, ends_at: '2026-11-25T17:00:00.000Z',
    timezone: 'America/Chicago', recurrence: 'weekly', event_kind: 'live_class',
  }
  const occurrence = { ...event, starts_at: date, ends_at: '2026-12-02T17:00:00.000Z' }
  api.getOfficeHours.mockClear().mockResolvedValue({ data: { office_hours: [{ ...event,
    attendance_occurrence: { ...event, class_date: '2026-11-25' }, occurrences: [occurrence] }] } })
  const host = document.createElement('div')
  const root = createRoot(host)
  const attendanceLink = () => [...host.querySelectorAll('a')].find((link) => link.textContent === 'Take attendance')
  try {
    await act(async () => root.render(<MemoryRouter><CohortScheduleManager cohortId={1} canManage canManageLearningSchedule={false} attendanceEnabled /></MemoryRouter>))
    expect(attendanceLink()?.search).toContain(encodeURIComponent(previous))
    await act(async () => vi.advanceTimersByTimeAsync(30_000))
    expect(attendanceLink()?.search).toContain(encodeURIComponent(date))
    expect(api.getOfficeHours).toHaveBeenCalledTimes(2)
  } finally {
    act(() => root.unmount())
    vi.useRealTimers()
  }
})
