// @vitest-environment jsdom

import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { CohortSwitcher } from '../components/shared/CohortSwitcher'
import { api } from '../lib/api'
import { CohortProvider, useCohortContext } from './CohortContext'
import type { User } from '../types/api'

const auth = vi.hoisted(() => ({ user: { id: 7, is_staff: true, is_admin: true, role: 'admin' } as Pick<User, 'id' | 'is_staff' | 'is_admin' | 'role' | 'observer_acknowledgement'> }))
vi.mock('./AuthContext', () => ({ useAuthContext: () => auth }))

const cohorts = [
  { id: 1, name: 'Cohort One', status: 'active', cohort_type: 'bootcamp', curriculum_name: 'Web', workspace_id: 11, enrollment_status: null },
  { id: 2, name: 'Cohort Two', status: 'active', cohort_type: 'workshop', curriculum_name: 'AI', workspace_id: 22, enrollment_status: null },
]

function TestSurface() {
  const { selectedCohort, selectedCohortId, setSelectedCohort } = useCohortContext()
  const location = useLocation()
  return <>
    <CohortSwitcher />
    <button onClick={() => setSelectedCohort(1)}>Set cohort one scope</button>
    <button onClick={() => setSelectedCohort(1, { searchParams: new URLSearchParams('cohort_id=1&page=1&source=notification') })}>Set cohort and query</button>
    <button onClick={() => setSelectedCohort(null)}>Clear cohort scope</button>
    <output>{location.pathname}{location.search} · {selectedCohort?.name || 'All cohorts'} · {selectedCohortId ?? 'none'}</output>
  </>
}

;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true

describe('cohort selection', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    localStorage.clear()
    auth.user = { id: 7, is_staff: true, is_admin: true, role: 'admin' }
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })
  afterEach(() => {
    act(() => root.unmount())
    container.remove()
    vi.restoreAllMocks()
    localStorage.clear()
  })

  it('defers the cohort request and refreshes until the observer accepts the notice', async () => {
    const getCohorts = vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts }, error: null, status: 200 })
    auth.user = { id: 7, is_staff: false, is_admin: false, role: 'observer' }
    function Controls() {
      const { refreshCohorts } = useCohortContext()
      return <button onClick={() => void refreshCohorts()}>Refresh</button>
    }
    const router = createMemoryRouter([{ path: '*', element: <CohortProvider><Controls /><TestSurface /></CohortProvider> }])
    await act(async () => root.render(<RouterProvider router={router} />))
    await act(async () => {
      window.dispatchEvent(new Event('focus'))
      container.querySelector<HTMLButtonElement>('button')?.click()
    })
    expect(getCohorts).not.toHaveBeenCalled()

    auth.user = { ...auth.user, observer_acknowledgement: { version: 'v1', accepted: true, statements: [], accepted_at: '2026-12-02T15:00:00Z' } }
    await act(async () => router.navigate('/?after=acknowledgement'))
    expect(getCohorts).toHaveBeenCalledTimes(1)
    expect(container.textContent).toContain('Cohort One')
  })

  it('uses an authorized deep link and switches from a stale detail route to the new cohort home', async () => {
    vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts }, error: null, status: 200 })
    const router = createMemoryRouter([{ path: '*', element: <CohortProvider><TestSurface /></CohortProvider> }], { initialEntries: ['/admin/cohorts/2/students/99'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    expect(container.textContent).toContain('Cohort Two')

    const select = container.querySelector('select')!
    await act(async () => { select.value = '1'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    expect(container.textContent).toContain('/admin/cohorts/1 · Cohort One')
    expect(localStorage.getItem('csg-selected-cohort:7')).toBeNull()
  })

  it('does not use a stale cached access list to restore a cohort', async () => {
    vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts }, error: 'Network unavailable', status: 503, fromCache: true })
    localStorage.setItem('csg-selected-cohort:7', '2')
    const router = createMemoryRouter([{ path: '*', element: <CohortProvider><TestSurface /></CohortProvider> }], { initialEntries: ['/admin'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    expect(container.textContent).toContain('All cohorts')
    expect(container.querySelectorAll('option').length).toBe(1)
  })

  it('staff selection is explicit in the URL without saving a preference', async () => {
    vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts }, error: null, status: 200 })
    const router = createMemoryRouter([{ path: '*', element: <CohortProvider><TestSurface /></CohortProvider> }], { initialEntries: ['/messages'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })

    const button = Array.from(container.querySelectorAll('button')).find((item) => item.textContent === 'Set cohort one scope')!
    await act(async () => { button.click() })

    expect(container.textContent).toContain('/messages?cohort_id=1 · Cohort One · 1')
    expect(localStorage.getItem('csg-selected-cohort:7')).toBeNull()
  })

  it('keeps an explicit cohort query aligned with the global selection', async () => {
    vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts }, error: null, status: 200 })
    const router = createMemoryRouter([{ path: '*', element: <CohortProvider><TestSurface /></CohortProvider> }], { initialEntries: ['/messages?cohort_id=2&source=notification'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })

    const setButton = Array.from(container.querySelectorAll('button')).find((item) => item.textContent === 'Set cohort one scope')!
    await act(async () => { setButton.click() })
    expect(container.textContent).toContain('/messages?cohort_id=1&source=notification · Cohort One · 1')

    const clearButton = Array.from(container.querySelectorAll('button')).find((item) => item.textContent === 'Clear cohort scope')!
    await act(async () => { clearButton.click() })
    expect(container.textContent).toContain('/messages?source=notification · All cohorts · none')
  })

  it('applies a supplied query atomically with the global selection', async () => {
    vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts }, error: null, status: 200 })
    const router = createMemoryRouter([{ path: '*', element: <CohortProvider><TestSurface /></CohortProvider> }], { initialEntries: ['/announcements?cohort_id=2&page=7&source=notification'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })

    const button = Array.from(container.querySelectorAll('button')).find((item) => item.textContent === 'Set cohort and query')!
    await act(async () => { button.click() })

    expect(container.textContent).toContain('/announcements?cohort_id=1&page=1&source=notification · Cohort One · 1')
  })

  it('clears stale staff preferences and never carries a cohort visit into Today or Updates', async () => {
    vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts }, error: null, status: 200 })
    localStorage.setItem('csg-selected-cohort:7', '2')
    const router = createMemoryRouter([{ path: '*', element: <CohortProvider><TestSurface /></CohortProvider> }], { initialEntries: ['/admin/cohorts/2'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    expect(container.textContent).toContain('Cohort Two · 2')
    expect(localStorage.getItem('csg-selected-cohort:7')).toBeNull()
    for (const route of ['/admin', '/announcements']) {
      await act(async () => { await router.navigate(route) })
      expect(container.textContent).toContain(`${route} · All cohorts · none`)
    }
  })

  it('preserves an inaccessible explicit cohort for the API to reject', async () => {
    auth.user.is_staff = false
    vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts }, error: null, status: 200 })
    localStorage.setItem('csg-selected-cohort:7', '1')
    const router = createMemoryRouter([{ path: '*', element: <CohortProvider><TestSurface /></CohortProvider> }], { initialEntries: ['/lessons/42?cohort_id=99'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    expect(container.textContent).toContain('All cohorts · 99')
    expect(localStorage.getItem('csg-selected-cohort:7')).toBe('1')
  })
  it('persists the explicit learner cohort in memory through Back and subsequent unscoped navigation', async () => {
    auth.user.is_staff = false
    vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts }, error: null, status: 200 })
    localStorage.setItem('csg-selected-cohort:7', '2')
    const router = createMemoryRouter([{ path: '*', element: <CohortProvider><TestSurface /></CohortProvider> }], { initialEntries: ['/messages'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    await act(async () => { await router.navigate('/lessons/42?cohort_id=1') })
    expect(localStorage.getItem('csg-selected-cohort:7')).toBe('1')
    await act(async () => { await router.navigate(-1) })
    expect(container.textContent).toContain('/messages · Cohort One · 1')
    await act(async () => { await router.navigate('/recordings') })
    expect(container.textContent).toContain('/recordings · Cohort One · 1')
  })

  it.each([
    { stored: '99', destination: 1, notice: null },
    { stored: null, destination: 2, notice: 'Switched to Cohort Two' },
  ])('compares link $destination against the resolved learner fallback with preference $stored', async ({ stored, destination, notice }) => {
    auth.user.is_staff = false
    vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts }, error: null, status: 200 })
    if (stored) localStorage.setItem('csg-selected-cohort:7', stored)
    const router = createMemoryRouter([{ path: '*', element: <CohortProvider><TestSurface /></CohortProvider> }], { initialEntries: ['/messages'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    expect(container.textContent).toContain('/messages · Cohort One · 1')
    await act(async () => { await router.navigate(`/lessons/42?cohort_id=${destination}`) })
    expect(container.querySelector('[role="status"]')?.textContent ?? null).toBe(notice)
    expect(localStorage.getItem('csg-selected-cohort:7')).toBe(String(destination))
  })

  it.each([true, false])('learner switching lands on Today only when explicitly On: %s', v2 => {
    return (async () => {
      auth.user.is_staff = false
      auth.user.is_admin = false
      const items = cohorts.map(item => ({ ...item, features: { student_experience_v2: v2 } }))
      vi.spyOn(api, 'getAccessibleCohorts').mockResolvedValue({ data: { cohorts: items }, error: null, status: 200 })
      const router = createMemoryRouter([{ path: '*', element: <CohortProvider><TestSurface /></CohortProvider> }], { initialEntries: ['/dashboard?cohort_id=1'] })
      await act(async () => { root.render(<RouterProvider router={router} />) })
      const select = container.querySelector('select')!
      await act(async () => { select.value = '2'; select.dispatchEvent(new Event('change', { bubbles: true })) })
      expect(router.state.location.pathname + router.state.location.search).toBe(v2 ? '/dashboard?cohort_id=2' : '/cohorts/2')
    })()
  })

})
