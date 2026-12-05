// @vitest-environment jsdom

import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { api } from '../../lib/api'
import type { CohortDetail, CohortHome } from '../../types/api'
import { CohortWorkspace } from './CohortWorkspace'

const auth = vi.hoisted(() => ({ isAdmin: true }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 1, is_admin: auth.isAdmin } }) }))
vi.mock('./CohortDetail', () => ({
  CohortSettings: ({ onSaved }: { onSaved: () => Promise<unknown> }) => (
    <button onClick={() => { void onSaved() }}>Save test settings</button>
  ),
}))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ error: vi.fn(), success: vi.fn() }) }))
vi.mock('../../lib/realtime', () => ({ subscribeToStaffPresence: async () => () => {} }))

const cohort = {
  id: 4,
  name: 'CSG Alumni',
  cohort_type: 'alumni',
  curriculum_id: 2,
  curriculum_name: 'Alumni Library',
  start_date: '2026-09-26',
  end_date: null,
  github_organization_name: 'Code-School-of-Guam-Alumni',
  repository_name: null,
  requires_github: false,
  status: 'active',
  settings: {},
  enrolled_count: 2,
  active_count: 2,
  announcements: [],
  modules: [],
  students: [
    { enrollment_id: 1, user_id: 10, full_name: 'Joined Alum', email: 'joined@example.com', github_username: 'joined', status: 'active', enrolled_at: null, invited_at: '2026-09-26T00:00:00Z', joined_at: '2026-09-27T00:00:00Z', last_sign_in_at: '2026-09-27T00:00:00Z', invite_pending: false, invite_delivery_status: 'accepted', module_assignments: [] },
    { enrollment_id: 2, user_id: 11, full_name: 'Invited Alum', email: 'invited@example.com', github_username: 'invited', status: 'active', enrolled_at: null, invited_at: '2026-09-26T00:00:00Z', joined_at: null, last_sign_in_at: null, invite_pending: true, invite_delivery_status: 'sent', module_assignments: [] },
  ],
} satisfies CohortDetail

describe('cohort access roster', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
    vi.spyOn(api, 'getCohort').mockResolvedValue({ data: { cohort }, error: null, status: 200 })
    vi.spyOn(api, 'getCohortGithubAccess').mockResolvedValue({ data: { organization: 'Code-School-of-Guam-Alumni', checked_at: '2026-09-27T00:00:00Z', statuses: { '10': 'member', '11': 'invited' } }, error: null, status: 200 })
  })

  afterEach(() => {
    act(() => root.unmount())
    container.remove()
    vi.restoreAllMocks()
    auth.isAdmin = true
  })

  it('tells an instructor who can resend an invite instead of hiding the next step', async () => {
    auth.isAdmin = false
    vi.mocked(api.getCohort).mockResolvedValue({ data: { cohort: { ...cohort, students: [{ ...cohort.students[1], invite_delivery_status: 'failed', invite_last_error: 'Delivery rejected' }] } }, error: null })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=students'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).toContain('Not delivered: Delivery rejected')
    expect([...container.querySelectorAll('button')].some(button => button.textContent === 'Retry invite')).toBe(false)
    expect(container.textContent).toContain('Ask an admin to resend')
  })

  it.each([
    { outcome: '503', status: 'failed', action: 'Resend', label: 'Invite email send unconfirmed' },
    { outcome: 'success', status: 'sent', action: 'Send new invite', label: 'Invite email sent' },
  ] as const)('refreshes checklist and roster from the cohort GET after $outcome', async ({ outcome, status, action, label }) => {
    const success = outcome === 'success'
    const now = new Date()
    const expires = new Date(now.getTime() + 86_400_000).toISOString()
    const original = {
      ...cohort.students[1],
      invite_state: success ? 'expired' as const : 'sent' as const,
      invite_sent_at: '2020-01-01T00:00:00Z',
      invite_expires_at: success ? '2020-01-31T00:00:00Z' : expires,
    }
    const refreshed = {
      ...original,
      invite_state: status,
      invite_delivery_status: status,
      invite_sent_at: success ? now.toISOString() : null,
      invite_expires_at: success ? expires : null,
    }
    const getCohort = vi.mocked(api.getCohort)
    getCohort
      .mockResolvedValueOnce({ data: { cohort: { ...cohort, students: [original] } }, error: null })
      .mockResolvedValue({ data: { cohort: { ...cohort, students: [refreshed] } }, error: null })
    const resend = vi.spyOn(api, 'resendInvite').mockResolvedValue(success
      ? { data: { message: 'School invitation sent', invitation: { status: 'sent', sent_at: now.toISOString(), error: null } }, error: null }
      : { data: null, error: 'The school invitation could not be sent. Try again.', status: 503 })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=students'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).toContain(success ? 'Invite link expired' : 'link works until')
    await act(async () => [...container.querySelectorAll('button')].find(button => button.textContent === action)!.click())
    expect(resend).toHaveBeenCalledWith(11)
    expect(getCohort).toHaveBeenCalledTimes(2)
    expect(container.textContent).toContain(success ? 'School invitation sent' : 'Could not confirm the invitation was sent.')
    expect(container.textContent).toContain(label)
    if (!success) expect(container.textContent).not.toContain('link works until')

    await act(async () => { await router.navigate('/admin/cohorts/4') })
    expect(container.textContent).toContain(`${label} (1)`)
    expect(container.textContent).toContain(success ? 'Ready: Student access' : 'Needed: Student access')

    await act(async () => { await router.navigate('/admin/cohorts/4?tab=students') })
    expect(container.textContent).toContain(label)
    expect(container.textContent).toContain(success ? 'link works until' : 'Retry invite')
    expect(getCohort).toHaveBeenCalledTimes(2)
  })

  it.each(['settings', 'resend'] as const)('discards a superseded %s refresh without reporting it as applied', async (older) => {
    const now = new Date()
    const expired = {
      ...cohort.students[1],
      invite_state: 'expired' as const,
      invite_sent_at: '2020-01-01T00:00:00Z',
      invite_expires_at: '2020-01-31T00:00:00Z',
    }
    const sent = {
      ...expired,
      invite_state: 'sent' as const,
      invite_sent_at: now.toISOString(),
      invite_expires_at: new Date(now.getTime() + 86_400_000).toISOString(),
    }
    const expiredResponse = { data: { cohort: { ...cohort, students: [expired] } }, error: null }
    const sentResponse = { data: { cohort: { ...cohort, students: [sent] } }, error: null }
    let finishOlder!: (result: Awaited<ReturnType<typeof api.getCohort>>) => void
    const pendingRefresh = new Promise<Awaited<ReturnType<typeof api.getCohort>>>((resolve) => {
      finishOlder = resolve
    })
    const getCohort = vi.mocked(api.getCohort)
      .mockResolvedValueOnce(expiredResponse)
      .mockReturnValueOnce(pendingRefresh)
      .mockResolvedValueOnce(older === 'settings' ? sentResponse : { data: null, error: 'Temporary outage', status: 503 })
    vi.spyOn(api, 'resendInvite').mockResolvedValue({
      data: { message: 'School invitation sent', invitation: { status: 'sent', sent_at: now.toISOString(), error: null } },
      error: null,
    })
    const tabs = { settings: '/admin/cohorts/4?tab=settings', resend: '/admin/cohorts/4?tab=students' }
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: [tabs[older]] })
    const click = async (label: string) => {
      await act(async () => [...container.querySelectorAll('button')].find(button => button.textContent === label)!.click())
    }

    await act(async () => root.render(<RouterProvider router={router} />))
    await click(older === 'settings' ? 'Save test settings' : 'Send new invite')
    expect(getCohort).toHaveBeenCalledTimes(2)
    await act(async () => { await router.navigate(tabs[older === 'settings' ? 'resend' : 'settings']) })
    await click(older === 'settings' ? 'Send new invite' : 'Save test settings')
    expect(getCohort).toHaveBeenCalledTimes(3)
    await act(async () => finishOlder(older === 'settings' ? expiredResponse : sentResponse))

    if (older === 'resend') {
      await act(async () => { await router.navigate(tabs.resend) })
      expect(container.textContent).toContain('Invite link expired')
    } else {
      expect(container.textContent).toContain('Invite email sent')
      expect(container.textContent).not.toContain('Invite link expired')
    }
  })

  it.each(['single', 'bulk'])('refreshes home counts after %s enrollment', async (mode) => {
    const ready = {
      ...cohort.students[0],
      enrollment_id: 3,
      user_id: 12,
      full_name: 'New enrollment',
      email: 'new-enrollment@example.test',
      invite_sent_at: null,
      joined_at: null,
      last_sign_in_at: null,
    }
    const home: CohortHome = {
      cohort: { ...cohort, workspace_id: null },
      upcoming_events: [],
      recent_announcements: [],
      counts: { active_students: 2, joined: 1, invited: 1, ungraded: 0, redos: 0, open_help: 0 },
    }
    vi.spyOn(api, 'getCohortHome')
      .mockResolvedValueOnce({ data: { home }, error: null })
      .mockResolvedValue({ data: { home: { ...home, counts: { ...home.counts!, active_students: 3, invited: 2 } } }, error: null })
    vi.mocked(api.getCohort)
      .mockResolvedValueOnce({ data: { cohort }, error: null })
      .mockResolvedValue({ data: { cohort: { ...cohort, students: [...cohort.students, ready] } }, error: null })

    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).toContain('1 joined cohort · 1 not yet joined')
    await act(async () => { await router.navigate('/admin/cohorts/4?tab=students') })
    const button = (label: string) => [...container.querySelectorAll('button')].find(control => control.textContent === label)!
    if (mode === 'single') {
      vi.spyOn(api, 'createUser').mockResolvedValue({ data: { user: { id: ready.user_id } } as Awaited<ReturnType<typeof api.createUser>>['data'], error: null })
      const enroll = vi.spyOn(api, 'createEnrollment').mockResolvedValue({ data: null, error: null, status: 201 })
      await act(async () => button('Add student').click())
      const email = container.querySelector<HTMLInputElement>('#add-student-email')!
      await act(async () => {
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(email, ready.email)
        email.dispatchEvent(new Event('input', { bubbles: true }))
        email.form!.querySelector<HTMLInputElement>('[type="checkbox"]')!.click()
      })
      await act(async () => email.form!.requestSubmit())
      expect(enroll).toHaveBeenCalledWith(cohort.id, ready.user_id, false)
    } else {
      const enroll = vi.spyOn(api, 'bulkEnroll').mockResolvedValue({
        data: { results: [{ row: 1, email: ready.email, user_id: ready.user_id, status: 'enrolled' }] },
        error: null,
      })
      const emails = container.querySelector('textarea')!
      await act(async () => {
        Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(emails, ready.email)
        emails.dispatchEvent(new Event('input', { bubbles: true }))
      })
      await act(async () => button('Preview students').click())
      await act(async () => {
        emails.closest('details')!.querySelector<HTMLInputElement>('[type="checkbox"]')!.click()
      })
      await act(async () => button('Add 1 students').click())
      expect(enroll).toHaveBeenCalledWith(cohort.id, [expect.objectContaining({ email: ready.email })], false, expect.any(Function), undefined)
    }
    expect(container.textContent).toContain('New enrollment')
    expect(container.textContent).toContain('Account access ready')
    expect(container.textContent).toContain('No invite email recorded')
    await act(async () => { await router.navigate('/admin/cohorts/4') })
    expect(container.textContent).toContain('1 joined cohort · 2 not yet joined')
    expect(container.textContent).toContain('Accounts ready (2 of 3)')
  })

  it('shows load errors and retries the cohort without a blank page', async () => {
    vi.mocked(api.getCohort).mockResolvedValueOnce({ data: null, error: 'Temporary outage', status: 503 })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=settings'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('Temporary outage')
    await act(async () => [...container.querySelectorAll('button')].find(button => button.textContent === 'Retry cohort')!.click())
    expect(container.textContent).toContain('CSG Alumni')
  })

  it.each([403, 404])('renders shared No access for cohort status %s', async status => {
    vi.mocked(api.getCohort).mockResolvedValue({ data: null, error: 'Private server detail', status })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).toContain('No access')
    expect(container.textContent).not.toContain('Private server detail')
  })

  it('shows separate app and GitHub invitation states and filters pending invites', async () => {
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=students'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    await act(async () => { await Promise.resolve() })

    expect(container.textContent).toContain('Account access ready')
    expect(container.textContent).toContain('Invite email sent')
    expect(container.textContent).toContain('Joined cohort')
    expect(container.textContent).toContain('Not yet joined')
    expect(container.textContent).toContain('Joined GitHub org')
    expect(container.textContent).toContain('GitHub invite pending')

    const select = container.querySelector('select')!
    await act(async () => { select.value = 'github_invited'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    expect(container.textContent).toContain('Showing 1 of 2 enrolled')
    expect(container.textContent).toContain('Invited Alum')
    expect(container.textContent).not.toContain('Joined Alum')
  })

  it('filters cohort entry independently of app and GitHub status', async () => {
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=students'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    const select = container.querySelector('select')!
    await act(async () => { select.value = 'cohort_not_opened'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    expect(container.textContent).toContain('Showing 1 of 2 enrolled')
    expect(container.textContent).toContain('Invited Alum')
    expect(container.textContent).not.toContain('Joined Alum')
  })

  it('clears a GitHub filter and cached statuses when refresh fails', async () => {
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=students'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    await act(async () => { await Promise.resolve() })

    const select = container.querySelector('select')!
    await act(async () => { select.value = 'github_invited'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    expect(container.textContent).toContain('Showing 1 of 2 enrolled')

    vi.mocked(api.getCohortGithubAccess).mockResolvedValueOnce({ data: { organization: 'Code-School-of-Guam-Alumni', checked_at: '2026-09-27T00:00:00Z', statuses: { '10': 'member', '11': 'invited' } }, error: 'GitHub is unavailable', status: 502, fromCache: true })
    const refresh = Array.from(container.querySelectorAll('button')).find((button) => button.textContent?.includes('Refresh GitHub'))!
    await act(async () => { refresh.click() })

    expect(select.value).toBe('all')
    expect(container.textContent).toContain('Showing 2 of 2 enrolled')
    expect(container.textContent).toContain('Account access ready')
    expect(container.textContent).toContain('Invite email sent')
    expect(container.textContent).toContain('GitHub status unavailable')
    expect(Array.from(container.querySelectorAll('span')).some((span) => span.textContent === 'Joined GitHub org')).toBe(false)
    expect(container.textContent).not.toContain('GitHub checked')
  })

  it('does not present an initial cached GitHub response as current', async () => {
    vi.mocked(api.getCohortGithubAccess).mockResolvedValueOnce({ data: { organization: 'Code-School-of-Guam-Alumni', checked_at: '2026-09-27T00:00:00Z', statuses: { '10': 'member', '11': 'invited' } }, error: 'GitHub is unavailable', status: 502, fromCache: true })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=students'] })
    await act(async () => { root.render(<RouterProvider router={router} />) })
    await act(async () => { await Promise.resolve() })

    expect(container.textContent).toContain('GitHub status unavailable')
    expect(container.textContent).not.toContain('GitHub checked')
    expect(container.querySelector<HTMLSelectElement>('select')!.querySelector<HTMLOptionElement>('option[value="github_member"]')!.disabled).toBe(true)
  })
})

describe('cohort evidence request lifecycle', () => {
  let container: HTMLDivElement
  let root: Root
  beforeEach(() => {
    container = document.createElement('div'); document.body.append(container); root = createRoot(container)
    vi.spyOn(api, 'getCohort').mockImplementation(async (id) => ({ data: { cohort: { ...cohort, id, name: `Cohort ${id}` } }, error: null, status: 200 }))
    vi.spyOn(api, 'getCohortHome').mockResolvedValue({ data: null, error: 'Unavailable', status: 503 })
  })
  afterEach(() => { act(() => root.unmount()); container.remove(); vi.restoreAllMocks() })
  it('opens objective evidence lessons on the staff record page with its cohort and return path', async () => {
    vi.spyOn(api, 'getLearningInsights').mockResolvedValue({ data: { learning_insights: {
      rule: {}, summary: {}, revision_patterns: [], objectives: [{ id: 1, title: 'Explain a loop', status_counts: { demonstrated: 1, developing: 0, needs_revision: 0, not_evidenced: 0 }, students: [{
        enrollment_id: 1, user: { id: 10, full_name: 'Joined Alum' }, status: 'demonstrated', evidence: [{
          id: 1, kind: 'submission', label: 'Graded work', value: 'A', module_id: 9, module_name: 'Loops', lesson_id: 12, lesson_title: 'Counting loops', submission_id: 14,
        }],
      }] }],
    } }, error: null } as never)
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=insights'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    const lesson = container.querySelector('a[data-record-link="lesson"]')!
    expect(lesson.getAttribute('href')).toBe('/admin/lessons/12?cohort_id=4&return_to=%2Fadmin%2Fcohorts%2F4%3Ftab%3Dinsights')
  })
  it('keeps empty learning insights collapsed', async () => {
    vi.spyOn(api, 'getLearningInsights').mockResolvedValue({ data: { learning_insights: { objectives: [], revision_patterns: [] } }, error: null, status: 200 } as never)
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=insights'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    const details = container.querySelector('details')!
    expect(details.open).toBe(false)
    expect(details.querySelector('summary')?.textContent).toBe('No learning evidence yet')
    details.open = true
    expect(details.textContent).toContain('Nothing to show for this cohort yet')
  })
  it('settles a failure and makes exactly one request per explicit retry' , async () => {
    const insights = vi.spyOn(api, 'getLearningInsights').mockResolvedValue({ data: null, error: 'Evidence unavailable', status: 503 })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=insights'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).toContain('Evidence unavailable')
    expect(insights).toHaveBeenCalledTimes(1)
    await act(async () => Array.from(container.querySelectorAll('button')).find((button) => button.textContent?.includes('Try again'))!.click())
    expect(insights).toHaveBeenCalledTimes(2)
    expect(container.querySelector('nav[aria-label="Cohort sections"] a[aria-current="page"]')?.textContent).toBe('Insights')
    expect(container.querySelector('nav[aria-label="Cohort sections"]')?.textContent).not.toContain('Evidence')
  })
  it('ignores a delayed result from the previous cohort and resets its failure state', async () => {
    let resolve!: (value: Awaited<ReturnType<typeof api.getLearningInsights>>) => void
    const insights = vi.spyOn(api, 'getLearningInsights').mockImplementationOnce(() => new Promise((done) => { resolve = done })).mockResolvedValue({ data: null, error: 'B evidence unavailable', status: 503 })
    const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=insights'] })
    await act(async () => root.render(<RouterProvider router={router} />))
    await act(async () => router.navigate('/admin/cohorts/9?tab=insights'))
    expect(insights).toHaveBeenLastCalledWith(9)
    await act(async () => resolve({ data: null, error: 'A stale evidence', status: 503 }))
    expect(container.textContent).toContain('Cohort 9')
    expect(container.textContent).toContain('B evidence unavailable')
    expect(container.textContent).not.toContain('A stale evidence')
    expect(insights).toHaveBeenCalledTimes(2)
  })
})

it('makes module progress and Grade, Lessons and assigned students actionable', async () => {
  const element = document.createElement('div'); document.body.appendChild(element); const view = createRoot(element)
  vi.spyOn(api, 'getCohort').mockResolvedValue({ data: { cohort: { ...cohort, modules: [{ id: 9, name: 'First module', module_type: 'prework', position: 0, lessons_count: 3, assigned_count: 1, assigned: true, unlocked_count: 1, accessible_count: 1, module_start_date: '2026-01-01', uses_default_start_date: true, assigned_enrollment_ids: [1], completed_lessons: 2, total_lessons: 3, progress_percentage: 66.7 }] } }, error: null })
  vi.spyOn(api, 'getCohortGithubAccess').mockResolvedValue({ data: null, error: 'Offline' })
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=learning'] })
  await act(async () => view.render(<RouterProvider router={router} />))
  expect(element.querySelector('[aria-label="First module"]')?.textContent).toContain('2 of 3 assigned lessons done or submitted · 66.7%')
  expect(element.querySelector('a[href^="/admin/cohorts/4/modules/9/grading"]')?.textContent).toContain('Grade')
  expect([...element.querySelectorAll('a')].some(link => link.textContent?.includes('Lessons') && link.getAttribute('href')?.startsWith('/admin/modules/9?cohort_id=4'))).toBe(true)
  const assigned = element.querySelector<HTMLAnchorElement>('a[href="/admin/cohorts/4?tab=students&module_id=9"]')!
  expect(assigned.textContent).toBe('1 student assigned')
  await act(async () => assigned.click())
  expect(element.textContent).toContain('Joined Alum')
  expect(element.textContent).not.toContain('Invited Alum')
  expect([...element.querySelectorAll('a')].filter(link => /student-view/.test(link.getAttribute('href') || ''))).toHaveLength(1)
  await act(async () => view.unmount()); element.remove(); vi.restoreAllMocks()
})
