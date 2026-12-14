// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { api } from '../../lib/api'
import type { OfficeHour } from '../../types/api'
import { CohortWorkspace } from './CohortWorkspace'
const state = vi.hoisted(() => ({ admin: false, owner: false, role: undefined as string | undefined, schoolSlug: undefined as string | undefined, features: {} as Record<string, boolean> }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 1, role: state.role, is_staff: true, is_admin: state.admin, is_platform_owner: state.owner }, schoolSlug: state.schoolSlug, schoolFeatures: state.features }) }))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => vi.fn() }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn() }) }))
vi.mock('../../lib/api', () => ({ api: {
  getCohort: async () => ({ data: { cohort: { id: 4, name: 'Cohort', status: 'active', modules: [], students: [], curriculum_name: 'Python', features: state.features } } }),
  getCohortEmailHistory: vi.fn(async () => ({ data: null, error: "Unavailable", status: 403 })),
  getCohortEmailAttention: vi.fn(async () => ({ data: { actionable: false, paused_at: null, school_time_zone: 'America/Chicago', items: [] }, error: null })),
  getCohortEmailTimeline: vi.fn(async () => ({ data: null, error: 'Timeline unavailable' })),
  getCohortEmailConfiguration: vi.fn(async () => ({ data: null, error: 'Configuration unavailable' })),
  getCohortEmailOneOffs: vi.fn(async () => ({ data: null, error: 'Composer unavailable' })),
  resolveCohortEmailAttention: vi.fn(),
  getCohortHome: vi.fn(async () => ({ data: { home: { cohort: { id: 4, name: 'Cohort', workspace_id: 7 }, upcoming_events: [], recent_announcements: [], permissions: { can_manage_schedule: true, can_manage_learning_schedule: true } } } })),
  getCohortQuietWindow: async () => ({ data: { time_zone: 'America/Chicago', quiet_window: null } }),
  getFeatureSettings: async () => ({ data: { defaults: { voice_dictation: true }, features: { voice_dictation: false } } }),
  getAttendanceSummary: vi.fn(async () => ({ data: { learners: [] }, error: null })),
  getChannels: async () => ({ data: { channels: [{ id: 21, cohort_id: 4, name: 'Class Chat', visibility: 'cohort' }, { id: 22, cohort_id: 5, name: 'Elsewhere', visibility: 'cohort' }] } }),
  getOfficeHours: vi.fn(async () => ({ data: { office_hours: [], upcoming: [] }, error: null })),
  getLearningSkipDates: vi.fn(),
  getCohortScheduleSetup: vi.fn(),
  activateCohortSetupSession: vi.fn(),
  getCalendarSubscription: vi.fn(),
} }))
vi.mock('../../components/admin/RecordingUploadManager', () => ({ RecordingUploadManager: ({ cohortId }: { cohortId: number }) => <p>Recording manager for {cohortId}</p> }))
vi.mock('./PrivateMeetings', () => ({ StaffPrivateMeetings: ({ cohortId }: { cohortId: number }) => <p>Private meetings for {cohortId}</p> }))

it.each([true, false])('makes the Schedule tab available for skip-date management only to admins (%s)', async (admin) => {
  state.admin = admin
  state.schoolSlug = 'sample'
  state.features = { office_hours: false, private_meetings: false, learning_skip_dates: true }
  vi.mocked(api.getLearningSkipDates).mockResolvedValue({
    data: { feature_enabled: true, school_time_zone: 'America/Chicago', today: '2027-03-01', evaluated_at: '2027-03-01T18:00:00Z', skip_dates: [], cohorts: [] },
    error: null,
  })
  const container = document.createElement('div')
  const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], {
    initialEntries: ['/admin/cohorts/4?tab=schedule'],
  })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(Boolean(container.querySelector('a[aria-current=page][href$="tab=schedule"]'))).toBe(admin)
    expect(Boolean(container.querySelector('[aria-label="Cohort skip dates"]'))).toBe(admin)
  } finally {
    await act(async () => root.unmount())
    state.admin = false
    state.schoolSlug = undefined
    state.features = {}
  }
})

it.each([
  { label: 'a paused teaching link', status: { available: false, active: true, paused: true as const, generation: 'g1' }, visible: true },
  { label: 'no link', status: { available: false, active: false, generation: null }, visible: false },
])('keeps the Schedule tab for staff with calendars off only when they hold $label', async ({ status, visible }) => {
  state.role = 'instructor'
  state.schoolSlug = 'sample'
  state.features = { office_hours: false, private_meetings: false, calendar_subscriptions: false }
  const getStatus = vi.mocked(api.getCalendarSubscription)
  getStatus.mockReset().mockResolvedValue({ data: status, error: null, status: 200 })
  const container = document.createElement('div')
  const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], {
    initialEntries: ['/admin/cohorts/4?tab=schedule'],
  })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(getStatus).toHaveBeenCalledWith(expect.any(AbortSignal), 4)
    expect(Boolean(container.querySelector('a[aria-current=page][href$="tab=schedule"]'))).toBe(visible)
    const revoke = [...container.querySelectorAll('button')].some((button) => button.textContent?.includes('Revoke link'))
    expect(revoke).toBe(visible)
  } finally {
    await act(async () => root.unmount())
    state.role = undefined
    state.schoolSlug = undefined
    state.features = {}
  }
})

it('shows attendance access loading, then retries a home error before opening attendance', async () => {
  state.features = { attendance: true, private_meetings: false }
  const getHome = vi.mocked(api.getCohortHome)
  const getSummary = vi.mocked(api.getAttendanceSummary)
  getHome.mockClear()
  getSummary.mockClear()
  let resolveHome!: (result: Awaited<ReturnType<typeof api.getCohortHome>>) => void
  getHome.mockReturnValueOnce(new Promise((resolve) => { resolveHome = resolve }))

  const container = document.createElement('div')
  const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], {
    initialEntries: ['/admin/cohorts/4?tab=schedule'],
  })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.querySelector('[role="status"][aria-busy="true"]')?.textContent).toContain('Checking attendance access…')
    expect(getSummary).not.toHaveBeenCalled()

    await act(async () => resolveHome({ data: null, error: 'Cohort updates unavailable', status: 503 }))
    expect(container.textContent).not.toContain('Checking attendance access…')
    const alert = container.querySelector('[role="alert"]')
    expect(alert?.textContent).toContain('Cohort updates unavailable')
    const retry = alert?.querySelector('button')
    expect(retry?.textContent).toBe('Retry')
    expect(getSummary).not.toHaveBeenCalled()

    await act(async () => retry!.click())
    expect(getHome.mock.calls).toEqual([[4], [4]])
    expect(container.querySelector('[role="alert"]')).toBeNull()
    expect(container.textContent).toContain('Attendance summary')
    expect(getSummary).toHaveBeenCalledWith(4, expect.any(AbortSignal))
  } finally {
    act(() => root.unmount())
    state.features = {}
  }
})

it('retains teacher recording/session operations while administrative learning settings stay admin-only', async () => {
  const container = document.createElement('div'); document.body.append(container); const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=learning'] })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).not.toContain('Configure learning')
    expect(container.textContent).not.toContain('Manage cohort')
    expect(container.textContent).toContain('Insights')
    await act(async () => router.navigate('/admin/cohorts/4?tab=recordings&settings_notice=1'))
    expect(container.textContent).toContain('Recording manager for 4')
    expect(container.textContent).toContain('Cohort settings are managed by admins.')
    await act(async () => router.navigate('/admin/cohorts/4?tab=schedule'))
    expect(container.textContent).toContain('Classes & office hours')
    expect(container.textContent).toContain('Add session')
    expect(container.textContent).not.toContain('Lesson releases')
    expect(container.textContent).toContain('Private meetings for 4')
    state.admin = true
    await act(async () => router.navigate('/admin/cohorts/4?tab=learning'))
    expect(container.textContent).toContain('Configure learning')
  } finally { act(() => root.unmount()); container.remove(); state.admin = false }
})

it('refreshes sessions after activation and keeps unsaved edits in the schedule editor', async () => {
  state.features = { class_templates: true, private_meetings: false }
  const session: OfficeHour = {
    id: 11, cohort_id: 4, title: 'Existing session', starts_at: '2027-01-04T15:00:00Z', ends_at: '2027-01-04T16:00:00Z',
    description: null, meeting_url: 'https://meet.example.test/old', timezone: 'America/Chicago',
    event_kind: 'office_hours', recurrence: 'once', active: true, occurrences: [],
  }
  const newSession = { ...session, id: 12, title: 'Activated session' }
  const list = vi.mocked(api.getOfficeHours).mockClear()
  list.mockResolvedValueOnce({ data: { office_hours: [session], upcoming: [] }, error: null })
  list.mockResolvedValueOnce({ data: { office_hours: [session, newSession], upcoming: [] }, error: null })
  vi.mocked(api.getCohortScheduleSetup).mockResolvedValueOnce({
    data: {
      time_zone: session.timezone,
      sessions: [{
        id: 21, title: newSession.title, description: null, starts_at: session.starts_at, ends_at: session.ends_at,
        event_kind: session.event_kind, recurrence: session.recurrence, activated_event_id: null,
      }],
      meetings: null,
    },
    error: null,
  })
  vi.mocked(api.activateCohortSetupSession).mockResolvedValueOnce({ data: { office_hour_id: newSession.id }, error: null })

  await withScheduleWorkspace(async container => {
    const button = (label: string) => [...container.querySelectorAll('button')].find(element => element.textContent === label)!
    const fill = (input: HTMLInputElement, value: string) => act(async () => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
      input.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => container.querySelector<HTMLButtonElement>('[aria-label="Edit Existing session"]')!.click())
    const title = container.querySelector<HTMLInputElement>('form input[type="text"], form input:not([type])')!
    await fill(title, 'Unsaved title')
    await act(async () => button('Set up session').click())
    await fill(container.querySelector<HTMLInputElement>('article input[type="url"]')!, 'https://meet.example.test/new')
    await act(async () => container.querySelector<HTMLInputElement>('article input[type="checkbox"]')!.click())
    await act(async () => button('Activate session').click())

    expect(api.activateCohortSetupSession).toHaveBeenCalledWith(4, 21, {
      meeting_url: 'https://meet.example.test/new', verified: true,
    })
    expect(list.mock.calls).toEqual([[4], [4]])
    expect(container.querySelector('[aria-label="Edit Activated session"]')).not.toBeNull()
    expect(container.textContent).toContain('Edit session')
    expect(title.isConnected).toBe(true)
    expect(title.value).toBe('Unsaved title')
  })
})

it('shows an empty state when Schedule setup is the only enabled section and has no drafts or Meetings', async () => {
  state.features = { class_templates: true, office_hours: false, private_meetings: false }
  vi.mocked(api.getCohortScheduleSetup).mockResolvedValueOnce({
    data: { time_zone: null, sessions: [], meetings: null }, error: null,
  })

  await withScheduleWorkspace(container => {
    expect(container.querySelector('nav[aria-label="Cohort sections"] a[aria-current="page"]')?.textContent).toBe('Schedule')
    expect(container.textContent).toContain('No schedule setup needed')
  })
})

async function withScheduleWorkspace(check: (container: HTMLDivElement) => void | Promise<void>) {
  state.schoolSlug = 'example-school'
  const container = document.createElement('div')
  document.body.append(container)
  const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], {
    initialEntries: ['/admin/cohorts/4?tab=schedule'],
  })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    await check(container)
  } finally {
    await act(async () => root.unmount())
    container.remove()
    state.schoolSlug = undefined
    state.features = {}
  }
}

it.each(['team', 'settings'])('instructor forbidden tab %s renders overview and no editor', async tab => {
  const container = document.createElement('div'); const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: [`/admin/cohorts/4?tab=${tab}`] })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.querySelector('nav[aria-label="Cohort sections"] a[aria-current="page"]')?.textContent).toBe('Overview')
    expect(container.querySelector('a[href="/admin/cohorts/4?tab=settings"]')).toBeNull()
    expect(container.textContent).not.toContain('Save settings')
  } finally { act(() => root.unmount()) }
})

it('keeps communication scope and hides disabled cohort tabs', async () => {
 const container = document.createElement('div'); const root = createRoot(container)
 const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], { initialEntries: ['/admin/cohorts/4?tab=communication'] })
 try {
  await act(async () => root.render(<RouterProvider router={router} />))
  expect(container.querySelector('a[href="/messages?workspace_id=7&cohort_id=4"]')).not.toBeNull()
  // L-5.2: this cohort's group conversations open their own page; other cohorts' aren't listed.
  await act(async () => new Promise<void>((resolve) => setTimeout(resolve, 0)))
  expect(container.querySelector('a[href^="/admin/channels/21"]')?.textContent).toBe('Class Chat')
  expect(container.textContent).not.toContain('Elsewhere')
  state.features = { recordings: false, private_meetings: false, office_hours: false, class_channels: false, announcements: false }
  await act(async () => router.navigate('/admin/cohorts/4?tab=recordings'))
  const nav = container.querySelector('nav[aria-label="Cohort sections"]')!
  expect(nav.textContent).not.toContain('Recordings'); expect(nav.textContent).not.toContain('Schedule'); expect(nav.textContent).not.toContain('Communication')
  expect(nav.querySelector('[aria-current="page"]')?.textContent).toBe('Overview')
 } finally { act(() => root.unmount()); state.features = {} }
})


it.each([false, true])('hides email preview in a disabled school when platform owner is %s', async (owner) => {
  state.admin = true
  state.owner = owner
  state.schoolSlug = 'example-school'
  state.features = { class_channels: false, announcements: false, cohort_emails: false }
  const container = document.createElement('div')
  const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], {
    initialEntries: ['/admin/cohorts/4?tab=communication'],
  })

  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    const nav = container.querySelector('nav[aria-label="Cohort sections"]')
    expect(nav?.querySelector('[aria-current="page"]')?.textContent).toBe('Overview')
    expect(nav?.textContent).not.toContain('Communication')
    expect(container.textContent).not.toContain('Preview email')
  } finally {
    act(() => root.unmount())
    state.admin = false
    state.owner = false
    state.schoolSlug = undefined
    state.features = {}
  }
})

it('renders both instructor settings panels without duplicate keys', async () => {
  state.role = 'instructor'
  state.schoolSlug = 'sample'
  const errors = vi.spyOn(console, 'error')
  const container = document.createElement('div')
  const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], {
    initialEntries: ['/admin/cohorts/4?tab=settings'],
  })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.textContent).toContain('Use a quiet window')
    expect(container.textContent).toContain('Voice dictation')
    expect(errors).not.toHaveBeenCalledWith(expect.stringContaining('same key'), expect.anything())
  } finally {
    await act(async () => root.unmount())
    errors.mockRestore()
    state.role = undefined
    state.schoolSlug = undefined
  }
})

it.each([true, false])('mounts disabled-school history on Communication only for a school admin (%s)', async (admin) => {
  state.admin = admin
  state.role = admin ? 'admin' : 'instructor'
  state.schoolSlug = 'example-school'
  state.features = { class_channels: false, announcements: false, cohort_emails: false }
  const history = vi.mocked(api.getCohortEmailHistory)
  history.mockClear()
  history.mockResolvedValue({ data: { deliveries: [], next_cursor: null }, error: null })
  const container = document.createElement('div')
  const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], {
    initialEntries: ['/admin/cohorts/4?tab=communication'],
  })

  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(container.querySelector('nav[aria-label="Cohort sections"] [aria-current="page"]')?.textContent)
      .toBe(admin ? 'Communication' : 'Overview')
    expect(Boolean(container.querySelector('#cohort-email-history'))).toBe(admin)
    expect(history).toHaveBeenCalledTimes(admin ? 2 : 0)
    if (admin) expect(container.textContent).toContain('Cohort email is off. History is read-only.')
  } finally {
    await act(async () => root.unmount())
    history.mockResolvedValue({ data: null, error: 'Unavailable', status: 403 })
    state.admin = false
    state.role = undefined
    state.schoolSlug = undefined
    state.features = {}
  }
})

it('refreshes history and the timeline after saving an outside resolution', async () => {
  state.admin = true
  state.role = 'admin'
  state.schoolSlug = 'example-school'
  state.features = { cohort_emails: true }
  const item = {
    id: 9, reason_code: 'required_mail_held', cutoff_at: null, resolved_at: null, resolution_code: null,
    delivery_id: 5, prior_state: 'held', recipient_name: 'Sample Learner', template_name: 'Class access',
    requires_duplicate_ack: false, can_reapprove: false, can_reconfirm_one_off: false, can_reconfirm_update: false, announcement_id: null, can_resolve_separately: true, can_record_replacement: false,
    outcome_version: 'prior-outcome', update_email: null,
  }
  const history = vi.mocked(api.getCohortEmailHistory).mockClear()
  const timeline = vi.mocked(api.getCohortEmailTimeline).mockClear()
  const attention = vi.mocked(api.getCohortEmailAttention)
  history.mockResolvedValue({ data: { deliveries: [], next_cursor: null }, error: null })
  attention.mockResolvedValueOnce({ data: { actionable: true, paused_at: null, school_time_zone: 'America/Chicago', items: [item] }, error: null })
  vi.mocked(api.resolveCohortEmailAttention).mockResolvedValueOnce({
    data: { ...item, resolved_at: '2027-03-15T09:00:00Z', resolution_code: 'resolved_separately' }, error: null,
  })
  const container = document.createElement('div')
  const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], {
    initialEntries: ['/admin/cohorts/4?tab=communication'],
  })
  const button = (label: string) => [...container.querySelectorAll('button')].find((node) => node.textContent === label)!
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(history).toHaveBeenCalledTimes(1)
    expect(timeline).toHaveBeenCalledTimes(1)
    await act(async () => button('Save outside resolution').click())
    await act(async () => button('Confirm resolution').click())
    expect(history).toHaveBeenCalledTimes(2)
    expect(timeline).toHaveBeenCalledTimes(2)
  } finally {
    await act(async () => root.unmount())
    history.mockResolvedValue({ data: null, error: 'Unavailable', status: 403 })
    state.admin = false
    state.role = undefined
    state.schoolSlug = undefined
    state.features = {}
  }
})

it.each([200, 403])('retries a transient email history error without mounting history before authorization (%s)', async (status) => {
  state.admin = true
  state.role = 'admin'
  state.schoolSlug = 'example-school'
  state.features = { class_channels: false, announcements: false, cohort_emails: false }
  const history = vi.mocked(api.getCohortEmailHistory)
  const allowed = status === 200
  history.mockClear()
  history.mockResolvedValue(allowed
    ? { data: { deliveries: [], next_cursor: null }, error: null }
    : { data: null, error: 'Unavailable', status })
  history.mockResolvedValueOnce({ data: null, error: 'Temporarily unavailable', status: 503 })
  const container = document.createElement('div')
  const root = createRoot(container)
  const router = createMemoryRouter([{ path: '/admin/cohorts/:id', element: <CohortWorkspace /> }], {
    initialEntries: ['/admin/cohorts/4?tab=communication'],
  })

  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    expect(history).toHaveBeenCalledTimes(1)
    expect(container.querySelector('section[aria-labelledby="cohort-email-history-load-error"] [role="alert"]')?.textContent)
      .toContain('Could not load cohort email history.')
    expect(container.querySelector('#cohort-email-history')).toBeNull()

    const retry = Array.from(container.querySelectorAll('button')).find((button) => button.textContent === 'Retry email history')
    expect(retry).toBeDefined()
    await act(async () => retry?.click())

    expect(history).toHaveBeenCalledTimes(allowed ? 3 : 2)
    expect(Boolean(container.querySelector('#cohort-email-history'))).toBe(allowed)
    expect(container.textContent).not.toContain('Retry email history')
    expect(container.querySelector('nav[aria-label="Cohort sections"] [aria-current="page"]')?.textContent)
      .toBe(allowed ? 'Communication' : 'Overview')
  } finally {
    await act(async () => root.unmount())
    history.mockResolvedValue({ data: null, error: 'Unavailable', status: 403 })
    state.admin = false
    state.role = undefined
    state.schoolSlug = undefined
    state.features = {}
  }
})
