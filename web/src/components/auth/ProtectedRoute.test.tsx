// @vitest-environment jsdom
import { act, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import type { components } from '../../types/api.generated'
type FixtureUser = { role: string; email: string; is_staff: boolean; is_admin: boolean; community_policy?: null | { version: string; accepted: boolean }; observer_acknowledgement?: components['schemas']['ObserverAcknowledgement'] }
const clerkSignOut = vi.hoisted(() => vi.fn())
const acceptObserverAcknowledgement = vi.hoisted(() => vi.fn())
const auth = vi.hoisted(() => ({
  isSignedIn: false,
  isLoading: false,
  user: { role: 'student', email: 'student@example.com', is_staff: false, is_admin: false, community_policy: null } as FixtureUser | null,
  accessDenied: false,
  sessionError: null as string | null,
  sessionErrorCode: null as string | null,
  syncSession: vi.fn(),
  signOut: vi.fn(),
}))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => auth }))
vi.mock('../../lib/api', { spy: true })
import { api } from '../../lib/api'
import ProtectedRoute from './ProtectedRoute'
import { HINT_HANDOFF_GLOBAL, handoffMemory, takeHintHandoff } from '../../lib/hintHandoff'
import { SignInPage } from '../../pages/SignIn'
vi.mock('@clerk/clerk-react', () => ({
  SignIn: () => null, SignUp: () => null, useClerk: () => ({ signOut: clerkSignOut }), useUser: () => ({}), ClerkLoading: () => null, ClerkFailed: () => null,
}))
it('keeps an email DM path, query and hash through sign-in and post-sign-in navigation', async () => {
  const destination = '/messages/dm/6?message_id=42#message-42'
  const container = document.createElement('div'); const root = createRoot(container)
  const router = createMemoryRouter([
    { path: '/messages/dm/:id', element: <ProtectedRoute><p>DM destination</p></ProtectedRoute> },
    { path: '/sign-in', element: <SignInPage /> },
  ], { initialEntries: [destination] })
  try {
    auth.isSignedIn = false
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(router.state.location.pathname).toBe('/sign-in')
    expect(new URLSearchParams(router.state.location.search).get('redirect_url')).toBe(destination)
    expect(router.state.location.search).toContain('redirect_url=%2Fmessages%2Fdm%2F6%3Fmessage_id%3D42%23message-42')
    auth.isSignedIn = true
    await act(async () => { await router.navigate(router.state.location.pathname + router.state.location.search) })
    expect(router.state.location.pathname + router.state.location.search + router.state.location.hash).toBe(destination)
    expect(container.textContent).toContain('DM destination')
  } finally { act(() => root.unmount()); container.remove(); auth.isSignedIn = false }
})
it('gives account-load failures Try again, Sign out, and Contact support actions', async () => {
  const prevUser = auth.user
  auth.isSignedIn = true
  auth.user = null
  const container = document.createElement('div'); const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/dashboard', element: <ProtectedRoute><p>Today</p></ProtectedRoute> }], { initialEntries: ['/dashboard'] })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).toContain('Could not connect to your account')
    expect(container.textContent).toContain('Try again')
    expect(container.textContent).toContain('Sign out')
    expect(container.querySelector('a[href^="mailto:"]')?.textContent).toContain('Contact support')
  } finally { act(() => root.unmount()); container.remove(); auth.isSignedIn = false; auth.user = prevUser }
})
it('sends a signed-in person with no course to the catalog', async () => {
  const prevUser = auth.user
  auth.isSignedIn = true
  auth.user = null
  auth.sessionError = 'School access required'
  auth.sessionErrorCode = 'school_access_required'
  const container = document.createElement('div'); const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/dashboard', element: <ProtectedRoute><p>Today</p></ProtectedRoute> }], { initialEntries: ['/dashboard'] })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.querySelector('h1')?.textContent).toBe('You’re not in a course yet')
    expect(container.querySelector('a[href="/courses"]')?.textContent).toBe('See courses')
    expect(container.textContent).toContain('sign in with the email on the invitation')
    expect(container.textContent).not.toContain('School access required')
  } finally { act(() => root.unmount()); container.remove(); auth.isSignedIn = false; auth.user = prevUser; auth.sessionError = null; auth.sessionErrorCode = null }
})
it('passes signed-in email and sign-out action to CommunityStandardsGate', async () => {
  const prevUser = auth.user
  auth.isSignedIn = true
  auth.user = { role: 'student', email: 'maria@example.com', is_staff: false, is_admin: false, community_policy: { version: '2026-08-17', accepted: false } }
  const container = document.createElement('div'); const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/dashboard', element: <ProtectedRoute><p>Today</p></ProtectedRoute> }], { initialEntries: ['/dashboard'] })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).toContain('Signed in as')
    expect(container.textContent).toContain('maria@example.com')
    expect(container.textContent).toContain('Use a different account')
    expect(container.textContent).not.toContain('Today')
  } finally { act(() => root.unmount()); container.remove(); auth.isSignedIn = false; auth.user = prevUser }
})
it('holds the observer deep link until the current acknowledgement is accepted', async () => {
  const previousUser = auth.user
  auth.isSignedIn = true
  const acknowledgement = { version: 'fixture-2', statements: ['Fixture acknowledgement for this school.'], accepted: false, accepted_at: null }
  auth.user = { role: 'observer', email: 'observer@example.test', is_staff: false, is_admin: false, observer_acknowledgement: acknowledgement }
  vi.mocked(api.acceptObserverAcknowledgement).mockImplementation(acceptObserverAcknowledgement)
  acceptObserverAcknowledgement
    .mockResolvedValueOnce({ data: null, error: 'Could not connect' })
    .mockResolvedValueOnce({ data: { observer_acknowledgement: { ...acknowledgement, accepted: true } } })
  const openRecords = vi.fn()
  function Records() {
    openRecords()
    return <p>Observer records</p>
  }
  const container = document.createElement('div')
  const root = createRoot(container)
  const destination = '/cohorts/6/roster'
  const router = createMemoryRouter([{ path: destination, element: <ProtectedRoute><Records /></ProtectedRoute> }], { initialEntries: [destination] })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.querySelector('h1')?.textContent).toBe('Student records access')
    expect(container.textContent).toContain(acknowledgement.statements[0])
    expect(openRecords).not.toHaveBeenCalled()
    const agree = [...container.querySelectorAll('button')].find((button) => button.textContent === 'Agree and continue')
    expect(agree).toBeDefined()
    await act(async () => agree?.click())
    expect(container.querySelector('[role="alert"]')?.textContent).toBe('Could not connect')
    expect(openRecords).not.toHaveBeenCalled()

    auth.syncSession.mockImplementationOnce(async () => {
      auth.user = { ...auth.user!, observer_acknowledgement: { ...acknowledgement, accepted: true } }
      await router.navigate(destination, { replace: true })
    })
    await act(async () => agree?.click())
    expect(acceptObserverAcknowledgement).toHaveBeenNthCalledWith(2, acknowledgement.version)
    expect(container.textContent).toContain('Observer records')
    expect(router.state.location.pathname).toBe(destination)
  } finally {
    act(() => root.unmount())
    auth.isSignedIn = false
    auth.user = previousUser
    vi.mocked(api.acceptObserverAcknowledgement).mockRestore()
  }
})
it('shows No access at the original URL for the wrong role, with Today and Back actions', async () => {
  auth.isSignedIn = true
  const container = document.createElement('div'); const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/team', element: <ProtectedRoute requiredRole="admin"><p>Secret</p></ProtectedRoute> }], { initialEntries: ['/admin/team'] })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).toContain('No access')
    expect(container.textContent).not.toContain('Secret')
    expect(container.querySelector('a')?.getAttribute('href')).toBe('/dashboard')
    expect(container.querySelector('button')?.textContent).toBe('Back')
    expect(router.state.location.pathname).toBe('/admin/team')
  } finally { act(() => root.unmount()); container.remove(); auth.isSignedIn = false }
})
it('remounts the signed-in pages when another account takes over in place', async () => {
  const prevUser = auth.user
  auth.isSignedIn = true
  auth.user = { ...prevUser!, role: 'instructor', is_staff: true, id: 41 } as never
  const mounts: number[] = []
  function Editor() {
    const [id] = useState(() => {
      mounts.push(mounts.length + 1)
      return mounts.length
    })
    return <p>Editor {id}</p>
  }
  const container = document.createElement('div'); const root = createRoot(container)
  const router = createMemoryRouter([{ element: <ProtectedRoute />, children: [{ path: '/admin/grading', element: <Editor /> }] }], { initialEntries: ['/admin/grading'] })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    await act(async () => { await router.navigate('/admin/grading?same=1') })
    expect(mounts).toEqual([1])
    auth.user = { ...prevUser!, role: 'instructor', is_staff: true, id: 42 } as never
    await act(async () => { await router.navigate('/admin/grading?same=2') })
    expect(mounts).toEqual([1, 2])
    expect(container.textContent).toContain('Editor 2')
  } finally { act(() => root.unmount()); container.remove(); auth.isSignedIn = false; auth.user = prevUser }
})

it('opens a school-tagged link in a flag-off session and retains the target anchor', async () => {
  const container = document.createElement('div')
  const root = createRoot(container)
  const router = createMemoryRouter([
    { path: '/messages/dm/:id', element: <ProtectedRoute><p>DM destination</p></ProtectedRoute> },
  ], { initialEntries: ['/messages/dm/6?message_id=42&school_slug=actualize#message-42'] })
  try {
    auth.isSignedIn = true
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(router.state.location.search).toBe('?message_id=42')
    expect(router.state.location.hash).toBe('#message-42')
    expect(container.textContent).toContain('DM destination')
  } finally {
    act(() => root.unmount())
    auth.isSignedIn = false
  }
})

it('opens the owner\'s alert and weekly review at any school: no school in the link, or one the owner has no membership at', async () => {
  const prevUser = auth.user
  const session = auth as typeof auth & { schoolSlug?: string; schools?: Array<{ slug: string }> }
  auth.user = { role: 'admin', email: 'owner@example.com', is_staff: true, is_admin: true, community_policy: null }
  session.schoolSlug = 'csg'
  session.schools = [{ slug: 'csg' }]
  for (const entry of ['/hint-helper/alerts/9', '/hint-helper/alerts/9?school_slug=other-school', '/hint-helper/review?school_slug=other-school',
    '/hint-helper/review/4?school_slug=other-school']) {
    const container = document.createElement('div')
    const root = createRoot(container)
    const router = createMemoryRouter([
      { path: '/hint-helper/alerts/:flagId', element: <ProtectedRoute><p>Alerted conversation</p></ProtectedRoute> },
      { path: '/hint-helper/review', element: <ProtectedRoute><p>Alerted conversation</p></ProtectedRoute> },
      { path: '/hint-helper/review/:markId', element: <ProtectedRoute><p>Alerted conversation</p></ProtectedRoute> },
    ], { initialEntries: [entry] })
    try {
      auth.isSignedIn = true
      await act(async () => root.render(<RouterProvider router={router} />))
      expect(container.textContent, entry).toContain('Alerted conversation')
      expect(container.textContent, entry).not.toContain('No access')
      expect(router.state.location.search, entry).toBe('')
    } finally {
      act(() => root.unmount())
      container.remove()
      auth.isSignedIn = false
    }
  }
  // Any other page still checks the school in its link.
  const container = document.createElement('div')
  const root = createRoot(container)
  const router = createMemoryRouter([
    { path: '/messages/dm/:id', element: <ProtectedRoute><p>DM destination</p></ProtectedRoute> },
  ], { initialEntries: ['/messages/dm/6?school_slug=other-school'] })
  try {
    auth.isSignedIn = true
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).not.toContain('DM destination')
  } finally {
    act(() => root.unmount())
    container.remove()
    auth.isSignedIn = false
    auth.user = prevUser
    delete session.schoolSlug
    delete session.schools
  }
})

it('sends a signed-out learner from Get a hint to sign in without the code, then back to the exercise', async () => {
  ;(window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL] = { lesson: '42', block: '8', payload: 'z.CANARY7f3a', loadedAt: Date.now() }
  takeHintHandoff()
  const container = document.createElement('div'); const root = createRoot(container)
  const router = createMemoryRouter([
    { path: '/lessons/:id', element: <ProtectedRoute><p>Exercise</p></ProtectedRoute> },
    { path: '/sign-in', element: <SignInPage /> },
  ], { initialEntries: ['/lessons/42?cohort_id=2&hint=1#block-8'] })
  try {
    auth.isSignedIn = false
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(router.state.location.pathname).toBe('/sign-in')
    expect(new URLSearchParams(router.state.location.search).get('redirect_url')).toBe('/lessons/42?cohort_id=2&hint=signin#block-8')
    expect(router.state.location.search + router.state.location.hash).not.toContain('CANARY')
    expect(handoffMemory.holding()).toBe(false)
  } finally { act(() => root.unmount()); container.remove() }
})
it('drops held code for an observer, who never reaches an exercise', async () => {
  const prevUser = auth.user
  auth.isSignedIn = true
  auth.user = { role: 'observer', email: 'observer@example.com', is_staff: false, is_admin: false, community_policy: null, observer_acknowledgement: { accepted: true } as never }
  ;(window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL] = { lesson: '42', block: '8', payload: 'z.CANARY7f3a', loadedAt: Date.now() }
  takeHintHandoff()
  const container = document.createElement('div'); const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/lessons/:id', element: <ProtectedRoute><p>Exercise</p></ProtectedRoute> }], { initialEntries: ['/lessons/42?cohort_id=2&hint=1#block-8'] })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(handoffMemory.holding()).toBe(false)
  } finally { act(() => root.unmount()); container.remove(); auth.user = prevUser; auth.isSignedIn = false }
})
