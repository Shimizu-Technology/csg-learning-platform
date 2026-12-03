// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { Layout } from './Layout'

const keyboard = vi.hoisted(() => vi.fn())
const schoolSession = vi.hoisted(() => ({ schools: [] as { slug: string; name: string }[] }))
vi.mock('../../lib/visualViewport', () => ({ useKeyboardAwareViewport: keyboard }))
vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => ({
    user: { id: 1, role: 'admin', is_staff: true, is_admin: true },
    enrollments: [],
    schoolSlug: 'actualize',
    schools: schoolSession.schools,
  }),
}))
vi.mock('../../contexts/CohortContext', () => ({ useCohortContext: () => ({ cohorts: [] }) }))
vi.mock('../../lib/api', () => ({
  api: {
    getNotifications: async () => ({ data: { unread_count: 0 } }),
    getChannels: async () => ({ data: { channels: [] } }),
    getDirectConversations: async () => ({ data: { direct_conversations: [] } }),
    updatePresence: vi.fn(),
  },
}))
vi.mock('../../lib/realtime', () => ({ subscribeToUserMessages: async () => () => {} }))
vi.mock('./CommandPalette', () => ({ CommandPalette: () => null }))
vi.mock('./AccountMenu', () => ({ AccountMenu: () => null }))
vi.mock('../../lib/routePreload', () => ({ preloadPrimaryRoutes: vi.fn(), preloadRoute: vi.fn() }))
;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

it.each([
  ['/admin/cohorts/1?tab=settings', true],
  ['/admin/cohorts/1/students/3/access', true],
  ['/admin/cohorts/1/students/3/learning', true],
  ['/admin/grading', true],
  ['/admin/submissions/42', true],
  ['/messages/dm/1', true],
  ['/admin/cohorts', false],
  ['/admin/students', false],
])('keyboard viewport detection on %s is %s', async (url, enabled) => {
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  try {
    await act(async () =>
      root.render(
        <MemoryRouter initialEntries={[url]}>
          <Layout />
        </MemoryRouter>,
      ),
    )
    expect(keyboard).toHaveBeenLastCalledWith(enabled)
  } finally {
    await act(async () => root.unmount())
    host.remove()
  }
})

it.each([
  { fromToday: true, activePath: '/admin' },
  { fromToday: undefined, activePath: '/admin/cohorts' },
])('highlights $activePath for attendance with fromToday=$fromToday', async ({ fromToday, activePath }) => {
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  try {
    await act(async () => root.render(
      <MemoryRouter initialEntries={[{
        pathname: '/admin/cohorts/5/attendance/7',
        search: '?occurrence=2026-12-03T05%3A30%3A00.000000Z',
        state: fromToday ? { fromToday } : null,
      }]}>
        <Layout />
      </MemoryRouter>,
    ))

    const currentSidebarLinks = [...host.querySelectorAll('aside a[aria-current="page"]')]
    expect(currentSidebarLinks.map((link) => link.getAttribute('href'))).toEqual([activePath])
    expect(currentSidebarLinks[0].classList.contains('nav-selected')).toBe(true)
    const currentBottomLinks = [...host.querySelectorAll('nav[aria-label="Primary navigation"] a[aria-current="page"]')]
    expect(currentBottomLinks.map((link) => link.getAttribute('href'))).toEqual(fromToday ? ['/admin'] : [])

    await act(async () => host.querySelector<HTMLButtonElement>('button[aria-label="More navigation"]')!.click())
    const drawer = host.querySelector('[role="dialog"][aria-label="Site navigation"]')!
    expect(drawer.getAttribute('aria-hidden')).toBe('false')
    const currentDrawerLinks = [...drawer.querySelectorAll('a[aria-current="page"]')]
    expect(currentDrawerLinks.map((link) => link.getAttribute('href'))).toEqual([activePath])
    expect(currentDrawerLinks[0].classList.contains('nav-selected')).toBe(true)
  } finally {
    await act(async () => root.unmount())
    host.remove()
  }
})

it('shows an accessible, truncating school pill only for multiple schools', async () => {
  const name = 'Actualize School of Software Development'
  schoolSession.schools = [{ slug: 'actualize', name }, { slug: 'csg', name: 'Code School of Guam' }]
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  try {
    await act(async () => root.render(<MemoryRouter><Layout /></MemoryRouter>))
    const headerPill = host.querySelector(`header [title="${name}"]`)!
    expect(headerPill.classList.contains('truncate')).toBe(true)
    expect(headerPill.hasAttribute('aria-label')).toBe(false)
    expect(headerPill.querySelector('.sr-only')).toBeNull()
    expect(headerPill.closest('a')?.getAttribute('aria-label')).toContain(name)
    await act(async () => host.querySelector<HTMLButtonElement>('button[aria-label="Collapse sidebar"]')!.click())
    const sidebarPill = host.querySelector(`aside span[title="${name}"]`)!
    expect(sidebarPill.textContent).toBe(`Active school: ${name}`)
    expect(sidebarPill.classList.contains('truncate')).toBe(true)
    expect(sidebarPill.hasAttribute('aria-label')).toBe(false)
    schoolSession.schools = [{ slug: 'actualize', name }]
    await act(async () => root.render(<MemoryRouter><Layout /></MemoryRouter>))
    expect(host.querySelector(`span[title="${name}"]`)).toBeNull()
  } finally {
    schoolSession.schools = []
    localStorage.removeItem('sidebar-collapsed')
    await act(async () => root.unmount())
    host.remove()
  }
})
