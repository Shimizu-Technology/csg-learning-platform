// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { resolveClassTimeZone } from '../../lib/schoolTime'
import { ObserverWorkspace } from './ObserverWorkspace'

const session = vi.hoisted(() => ({ schoolSlug: null as string | null, deviceZone: undefined as string | undefined }))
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
