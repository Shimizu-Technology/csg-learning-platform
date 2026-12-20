// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { Profile } from './Profile'
import { api } from '../../lib/api'
import { resolveClassTimeZone } from '../../lib/schoolTime'

const toast = vi.hoisted(() => ({ success: vi.fn(), error: vi.fn() }))
vi.mock('../../lib/api', () => ({ api: Object.fromEntries(['getProfile', 'getBlockedUsers', 'getPushConfig', 'getNudgePreference', 'updateNudgePreference', 'getCohortEmailPreference', 'getLearnerWorkExport', 'requestLearnerWorkExport'].map(key => [key, vi.fn()])) }))
vi.mock('@clerk/clerk-react', () => ({ useClerk: () => ({ openUserProfile: vi.fn(), signOut: vi.fn() }) }))
const session = vi.hoisted(() => ({ deviceZone: undefined as string | undefined, schoolSlug: null as string | null, savedZone: undefined as string | undefined, schoolFeatures: undefined as { cohort_emails: boolean } | undefined, enrollments: undefined as object[] | undefined }))
vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => ({
    ...session,
    user: { id: 3, role: 'student', time_zone: session.savedZone ?? resolveClassTimeZone(), time_zone_source: 'auto' },
    updateTimeZone: vi.fn(),
  }),
}))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => toast }))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => vi.fn() }))
vi.mock('../../lib/studentExperience', () => ({ useStudentExperience: () => ({ v2: true }) }))
vi.mock('../../components/shared/ActivityTimeline', () => ({ ActivityTimeline: () => null }))
vi.mock('../../components/shared/ThemeChoice', () => ({ ThemeChoice: () => null }))
;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true
let container: HTMLDivElement, root: Root
const enrollment = { id: 1, cohort_id: 1, cohort_name: 'Python pilot', curriculum_name: 'Python', status: 'active', enrolled_at: null, can_open: true }
beforeEach(() => {
  vi.clearAllMocks()
  session.deviceZone = undefined
  session.schoolSlug = null
  session.savedZone = undefined
  session.schoolFeatures = undefined
  session.enrollments = undefined
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
  vi.mocked(api.getBlockedUsers).mockResolvedValue({ data: { blocked_users: [] }, error: null })
  vi.mocked(api.getPushConfig).mockResolvedValue({ data: { notifications_enabled: true }, error: null } as never)
})
afterEach(() => { act(() => root.unmount()); container.remove() })

async function mount(enrollments: object[]) {
  vi.mocked(api.getProfile).mockResolvedValue({ data: { user: { id: 3, full_name: 'Learner', github_username: null }, enrollments }, error: null } as never)
  await act(async () => root.render(<MemoryRouter><Profile /></MemoryRouter>))
}
const reminderSwitch = () => container.querySelector<HTMLButtonElement>('button[aria-label="Course reminders"]')

it('hides course reminders unless an active enrollment sends them', async () => {
  await mount([enrollment, { ...enrollment, id: 2, status: 'dropped', learner_nudges_enabled: true }])
  expect(container.textContent).not.toContain('Course reminders')
  expect(api.getNudgePreference).not.toHaveBeenCalled()
})

it('turns optional reminders off and explains that access reminders always arrive', async () => {
  vi.mocked(api.getNudgePreference).mockResolvedValue({ data: { learner_nudges_enabled: true }, error: null })
  vi.mocked(api.updateNudgePreference).mockResolvedValue({ data: { learner_nudges_enabled: false }, error: null })
  await mount([{ ...enrollment, learner_nudges_enabled: true }])
  expect(container.textContent).toContain('Reminders that your course access is ending always arrive.')
  expect(reminderSwitch()!.getAttribute('aria-checked')).toBe('true')
  await act(async () => reminderSwitch()!.click())
  expect(api.updateNudgePreference).toHaveBeenCalledWith(false)
  expect(reminderSwitch()!.getAttribute('aria-checked')).toBe('false')
  expect(toast.success).toHaveBeenCalledWith('Course reminders turned off')
})

it('refreshes the inherited school preference after saving Course reminders', async () => {
  session.schoolSlug = 'west'
  session.schoolFeatures = { cohort_emails: true }
  const inherited = { optional_cohort_email_enabled: null, effective_enabled: false, inherited_from_account: true, school_name: 'West School' }
  vi.mocked(api.getCohortEmailPreference)
    .mockResolvedValueOnce({ data: inherited, error: null })
    .mockResolvedValueOnce({ data: { ...inherited, effective_enabled: true }, error: null })
  vi.mocked(api.getNudgePreference).mockResolvedValue({ data: { learner_nudges_enabled: false }, error: null })
  vi.mocked(api.updateNudgePreference).mockResolvedValue({ data: { learner_nudges_enabled: true }, error: null })
  await mount([{ ...enrollment, learner_nudges_enabled: true }])
  const cohortSwitch = () => container.querySelector('button[aria-label="Optional cohort emails from West School"]')
  expect(cohortSwitch()?.getAttribute('aria-checked')).toBe('false')
  await act(async () => reminderSwitch()!.click())
  expect(cohortSwitch()?.getAttribute('aria-checked')).toBe('true')
  expect(api.getCohortEmailPreference).toHaveBeenCalledTimes(2)
})

it('offers a retry when the preference does not load, and keeps the switch on a failed save', async () => {
  vi.mocked(api.getNudgePreference).mockResolvedValueOnce({ data: null, error: 'Offline' }).mockResolvedValueOnce({ data: { learner_nudges_enabled: true }, error: null })
  vi.mocked(api.updateNudgePreference).mockResolvedValue({ data: null, error: 'Server error' })
  await mount([{ ...enrollment, learner_nudges_enabled: true }])
  expect(reminderSwitch()).toBeNull()
  const retry = [...container.querySelectorAll('button')].find(button => button.textContent === 'Retry')!
  await act(async () => retry.click())
  await act(async () => reminderSwitch()!.click())
  expect(reminderSwitch()!.getAttribute('aria-checked')).toBe('true')
  expect(toast.error).toHaveBeenCalledWith('Server error')
})


it.each([1280, 390])('queues and downloads work from the mocked Profile at %ipx', async width => {
  vi.stubGlobal('innerWidth', width)
  container.style.width = `${width}px`
  try {
    vi.mocked(api.getLearnerWorkExport)
      .mockReset()
      .mockResolvedValueOnce({ data: { download_url: null, pending: false }, error: null })
      .mockResolvedValueOnce({ data: { download_url: null, pending: true }, error: null })
      .mockResolvedValueOnce({ data: { download_url: 'https://storage.example.test/archive.zip', pending: false }, error: null })
      .mockResolvedValueOnce({ data: { download_url: 'https://storage.example.test/fresh.zip', pending: false }, error: null })
    vi.mocked(api.requestLearnerWorkExport).mockResolvedValue({ data: { status: 'queued' }, error: null })
    await mount([{ ...enrollment, status: 'completed', can_open: false }])
    const archive = container.querySelector('#download-my-work')!
    await act(async () => archive.querySelector('button')!.click())
    expect(api.requestLearnerWorkExport).toHaveBeenCalledTimes(1)
    expect(archive.querySelector('[role="status"]')?.textContent).toBe('We’ll let you know in Notifications when your ZIP is ready.')
    await act(async () => archive.querySelector('button')!.click())
    expect(archive.querySelector('[role="status"]')?.textContent).toContain('Check Notifications')
    expect(api.requestLearnerWorkExport).toHaveBeenCalledTimes(1)
    await act(async () => archive.querySelector('button')!.click())
    const save = [...archive.querySelectorAll('button')].find(button => button.textContent === 'Save ZIP')!
    const opened: string[] = []
    const click = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) { opened.push(this.href) })
    try {
      await act(async () => save.click())
      expect(opened).toEqual(['https://storage.example.test/fresh.zip'])
    } finally {
      click.mockRestore()
    }
  } finally {
    vi.unstubAllGlobals()
  }
})

it('shows the export access denial without requesting an archive', async () => {
  vi.mocked(api.getLearnerWorkExport).mockResolvedValue({ data: null, error: 'No course work is available to export.' })
  await mount([{ ...enrollment, status: 'completed', can_open: false }])
  const archive = container.querySelector('#download-my-work')!
  await act(async () => archive.querySelector('button')!.click())
  expect(archive.querySelector('[role="alert"]')?.textContent).toBe('No course work is available to export.')
  expect(api.requestLearnerWorkExport).not.toHaveBeenCalled()
})


it.each([
  ['matching clock with activation off', null, undefined, false],
  ['Chicago device with activation off', null, 'America/Chicago', true],
  ['matching clock with activation on', 'csg', undefined, true],
])('sets Profile time zone visibility for %s', async (_case, schoolSlug, deviceZone, visible) => {
  session.schoolSlug = schoolSlug
  session.deviceZone = deviceZone ?? resolveClassTimeZone()
  await mount([])
  expect(Boolean(container.querySelector('section[aria-label="Time zone"]'))).toBe(visible)
})


it('shows the active automatic zone separately from the detected device zone', async () => {
  session.savedZone = 'America/Chicago'
  session.deviceZone = resolveClassTimeZone()
  await mount([])
  expect(container.textContent).toContain('Automatic (Central Time)')
  expect(container.textContent).toContain('Detected device zone · Guam time')
})

const alertsStatus = () => container.querySelector('button[aria-label="Browser alerts"]')?.closest('.border-t')?.querySelector('p[role="status"]')

function mockBrowserSubscription(getSubscription: () => Promise<unknown>, permission: NotificationPermission = 'granted') {
  vi.stubGlobal('PushManager', vi.fn())
  vi.stubGlobal('Notification', Object.assign(vi.fn(), { permission }))
  Object.defineProperty(navigator, 'serviceWorker', {
    configurable: true,
    value: { ready: Promise.resolve({ pushManager: { getSubscription } }) },
  })
}

it.each(['pending', 'resolved', 'late'])('keeps Profile usable with a %s browser subscription lookup', async (status) => {
  vi.useFakeTimers({ toFake: ['requestAnimationFrame', 'cancelAnimationFrame', 'setTimeout', 'clearTimeout'] })
  let resolveLookup!: (subscription: object) => void
  const pendingLookup = new Promise<object>((resolve) => { resolveLookup = resolve })
  const getSubscription = vi.fn(() => status === 'resolved' ? Promise.resolve({}) : pendingLookup)
  mockBrowserSubscription(getSubscription)
  try {
    vi.mocked(api.getNudgePreference).mockResolvedValue({ data: { learner_nudges_enabled: true }, error: null })
    vi.mocked(api.updateNudgePreference)
      .mockResolvedValueOnce({ data: { learner_nudges_enabled: false }, error: null })
      .mockResolvedValueOnce({ data: { learner_nudges_enabled: true }, error: null })
    await mount([{ ...enrollment, learner_nudges_enabled: true }])
    expect(getSubscription).not.toHaveBeenCalled()
    const alerts = container.querySelector('button[aria-label="Browser alerts"]')
    expect(alerts?.getAttribute('aria-checked')).toBe('false')

    await act(async () => vi.advanceTimersByTimeAsync(50))
    expect(getSubscription).toHaveBeenCalledTimes(1)
    if (status === 'resolved') {
      expect(alerts?.getAttribute('aria-checked')).toBe('true')
      await act(async () => vi.advanceTimersByTimeAsync(3000))
      expect(alerts?.getAttribute('aria-checked')).toBe('true')
      expect(container.textContent).not.toContain('Browser alert status couldn’t be checked.')
      return
    }

    const statusLine = alertsStatus()
    expect(statusLine?.textContent).toBe('')
    expect(statusLine?.className).toContain('min-h-6')
    await act(async () => reminderSwitch()!.click())
    expect(reminderSwitch()?.getAttribute('aria-checked')).toBe('false')
    await act(async () => vi.advanceTimersByTimeAsync(3000))
    expect(container.textContent).toContain('Browser alert status couldn’t be checked.')
    // The late status fills the line that was already there instead of adding one.
    expect(alertsStatus()).toBe(statusLine)
    expect(statusLine?.textContent).toBe('Browser alert status couldn’t be checked.')
    if (status === 'late') {
      await act(async () => resolveLookup({}))
      expect(alerts?.getAttribute('aria-checked')).toBe('false')
      expect(container.textContent).toContain('Browser alert status couldn’t be checked.')
    }
    await act(async () => reminderSwitch()!.click())
    expect(reminderSwitch()?.getAttribute('aria-checked')).toBe('true')
    expect(getSubscription).toHaveBeenCalledTimes(1)
  } finally {
    Reflect.deleteProperty(navigator, 'serviceWorker')
    vi.unstubAllGlobals()
    vi.useRealTimers()
  }
})

it.each<NotificationPermission>(['default', 'denied'])('skips the browser subscription lookup when notification permission is %s', async (permission) => {
  vi.useFakeTimers({ toFake: ['requestAnimationFrame', 'cancelAnimationFrame', 'setTimeout', 'clearTimeout'] })
  const getSubscription = vi.fn(() => new Promise(() => {}))
  mockBrowserSubscription(getSubscription, permission)
  try {
    vi.mocked(api.getNudgePreference).mockResolvedValue({ data: { learner_nudges_enabled: true }, error: null })
    vi.mocked(api.updateNudgePreference).mockReset().mockResolvedValue({ data: { learner_nudges_enabled: false }, error: null })
    await mount([{ ...enrollment, learner_nudges_enabled: true }])
    await act(async () => vi.advanceTimersByTimeAsync(5000))
    expect(getSubscription).not.toHaveBeenCalled()
    expect(container.querySelector('button[aria-label="Browser alerts"]')?.getAttribute('aria-checked')).toBe('false')
    expect(alertsStatus()?.textContent).toBe('')
    await act(async () => reminderSwitch()!.click())
    expect(reminderSwitch()?.getAttribute('aria-checked')).toBe('false')
  } finally {
    Reflect.deleteProperty(navigator, 'serviceWorker')
    vi.unstubAllGlobals()
    vi.useRealTimers()
  }
})

it('promises an instructor check of finished work only for courses without a review offer', async () => {
  const finished = { ...enrollment, course_completion: { all_work_handed_in: true, course_completed: false } }
  session.enrollments = [{ cohort: { id: 1, review_offer: 'none' } }]
  await mount([finished])
  expect(container.textContent).toContain('All work handed in')
  expect(container.textContent).not.toContain('after reviewing your work')
  act(() => root.unmount()); root = createRoot(container)
  session.enrollments = [{ cohort: { id: 1 } }]
  await mount([finished])
  expect(container.textContent).toContain('Your instructor will confirm completion after reviewing your work.')
})
