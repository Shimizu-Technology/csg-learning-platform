// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { resolveClassTimeZone } from '../../lib/schoolTime'
import { ObserverWorkspace } from './ObserverWorkspace'

const session = vi.hoisted(() => ({ schoolSlug: null as string | null, deviceZone: undefined as string | undefined }))
const getObserverData = vi.hoisted(() => vi.fn())
vi.mock('../../lib/api', () => ({ api: { getObserverData } }))
vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => ({ ...session, user: { id: 1, time_zone: resolveClassTimeZone(), time_zone_source: 'auto' }, updateTimeZone: vi.fn() }),
}))
vi.mock('../../lib/schoolBrand', () => ({ useSchoolBrand: () => ({ schoolName: 'Code School of Guam' }) }))

it.each([
  ['matching clocks with activation off', null, undefined, false],
  ['activation on', 'csg', undefined, true],
  ['a mismatching device clock', null, 'America/Chicago', true],
])('renders observer Profile navigation and content for %s', async (_case, schoolSlug, deviceZone, visible) => {
  session.schoolSlug = schoolSlug
  session.deviceZone = deviceZone ?? resolveClassTimeZone()
  const container = document.createElement('div')
  const root = createRoot(container)
  try {
    await act(async () => root.render(<MemoryRouter initialEntries={['/profile']}><ObserverWorkspace /></MemoryRouter>))
    expect(Boolean(container.querySelector('a[href="/profile"]'))).toBe(visible)
    expect(Boolean(container.querySelector('section[aria-label="Time zone"]'))).toBe(visible)
    expect(container.querySelector('main')?.textContent).toContain(visible ? 'Time zone' : "This page isn't available with observer access.")
  } finally {
    act(() => root.unmount())
  }
})

it('offers a retry for an attendance notification failure and hides a successful empty result', async () => {
  session.schoolSlug = 'test-school'
  getObserverData.mockImplementation(async (endpoint: string) => {
    if (endpoint === '/dashboard') return { data: { cohort_count: 1, learner_count: 1 } }
    if (endpoint === '/cohorts') return { data: { cohorts: [{ id: 1, name: 'Example cohort', attendance_available: true }] } }
    if (endpoint === '/observer/attendance/notifications') {
      if (getObserverData.mock.calls.filter(([path]) => path === endpoint).length === 1) throw new Error('Offline')
      return { data: { notifications: [] } }
    }
  })
  const host = document.createElement('div')
  const root = createRoot(host)
  try {
    await act(async () => root.render(<MemoryRouter initialEntries={['/dashboard']}><ObserverWorkspace /></MemoryRouter>))
    expect(host.textContent).toContain('Attendance notifications could not be loaded.')
    await act(async () => [...host.querySelectorAll('button')].find((button) => button.textContent?.includes('Retry'))?.click())
    expect(host.textContent).not.toContain('Attendance notifications')
    expect(getObserverData.mock.calls.filter(([path]) => path === '/observer/attendance/notifications')).toHaveLength(2)
  } finally {
    act(() => root.unmount())
    getObserverData.mockReset()
  }
})
