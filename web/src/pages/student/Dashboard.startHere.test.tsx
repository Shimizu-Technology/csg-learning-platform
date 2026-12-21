// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { Dashboard } from './Dashboard'
const state = vi.hoisted(() => ({ cohortId: 1, user: { id: 7, full_name: 'Learner', is_staff: false }, api: { getDashboard: vi.fn(), getWeeklyPlan: vi.fn(), dismissStartHere: vi.fn() } }))
vi.mock('../../lib/api', () => ({ api: state.api }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: state.user, enrollments: [] }) }))
vi.mock('../../contexts/CohortContext', () => ({ useCohortContext: () => ({ selectedCohortId: state.cohortId }) }))
it('keeps B’s Start here card when A’s dismissal resolves after switching courses', async () => {
  let resolve!: (result: unknown) => void
  state.api.dismissStartHere.mockReturnValue(new Promise(done => { resolve = done }))
  state.api.getWeeklyPlan.mockResolvedValue({ data: { weekly_plan: { enrolled: false } } })
  state.api.getDashboard.mockImplementation(async (id: number) => ({ data: { dashboard: { enrolled: true, start_here: true, review_offer: id === 1 ? 'project' : 'none', instructor_response_target: id === 1 ? '2 days' : null, user: state.user, cohort: { id, name: `Course ${id}` }, modules: [], action_items: [] } } }))
  const host = document.createElement('div'); document.body.append(host); const root = createRoot(host)
  const render = () => act(async () => root.render(<MemoryRouter><Dashboard /></MemoryRouter>))
  try {
    await render()
    expect(host.textContent).toContain('will review your project within 2 days.')
    await act(async () => [...host.querySelectorAll('button')].find(x => x.textContent === 'Got it, let’s start')!.click())
    state.cohortId = 2; await render()
    expect(host.textContent).toContain('Course 2')
    await act(async () => resolve({ data: { dismissed: true } }))
    expect(state.api.dismissStartHere).toHaveBeenCalledWith(1)
    expect(host.textContent).not.toMatch(/review|within 2 days/i)
    expect(host.querySelector('#start-here-title')?.textContent).toBe('Start here')
  } finally { act(() => root.unmount()); host.remove(); state.cohortId = 1 }
})

it('keeps the help period on Today when a self-paced course has no lessons for its plan card', async () => {
  const capabilities = { live_support: false, features: { help_requests: true }, support_expires_at: new Date(Date.now() + 30 * 86_400_000).toISOString() }
  state.api.getWeeklyPlan.mockResolvedValue({ data: { weekly_plan: { enrolled: true, plan_kind: 'self_paced' } } })
  state.api.getDashboard.mockResolvedValue({ data: { dashboard: { enrolled: true, start_here: false, user: state.user, cohort: { id: 1, name: 'Course 1' }, modules: [], action_items: [], capabilities } } })
  const host = document.createElement('div'); document.body.append(host); const root = createRoot(host)
  try {
    await act(async () => root.render(<MemoryRouter><Dashboard /></MemoryRouter>))
    expect(host.textContent).toContain('Your help period ends on')
  } finally { act(() => root.unmount()); host.remove() }
})

it('never shows an "if you open it now" date from a saved copy of Today', async () => {
  const capabilities = { live_support: false, features: { help_requests: true }, support_expires_if_opened_now: '2027-03-01T10:00:00Z' }
  state.api.getWeeklyPlan.mockResolvedValue({ data: { weekly_plan: { enrolled: false } } })
  const dashboard = { enrolled: true, start_here: false, user: state.user, cohort: { id: 1, name: 'Course 1' }, modules: [], action_items: [], capabilities }
  const host = document.createElement('div'); document.body.append(host); const root = createRoot(host)
  try {
    state.api.getDashboard.mockResolvedValue({ data: { dashboard }, fromCache: true, error: 'Offline' })
    await act(async () => root.render(<MemoryRouter><Dashboard /></MemoryRouter>))
    expect(host.textContent).toContain('Course 1')
    expect(host.textContent).not.toContain('If you open it now')
  } finally { act(() => root.unmount()); host.remove() }
})
