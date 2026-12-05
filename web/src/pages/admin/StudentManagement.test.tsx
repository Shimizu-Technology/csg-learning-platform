// @vitest-environment jsdom
import { act, useEffect } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const { student } = vi.hoisted(() => ({ student: (id: number, name: string, extra: Record<string, unknown> = {}) => ({
  user_id: id, full_name: name, email: `${name.split(' ')[0].toLowerCase()}@example.com`, github_username: null, progress_percentage: 10,
  completed_blocks: 1, total_blocks: 10, last_sign_in_at: '2026-10-19T00:00:00Z', last_seen_at: null, last_activity_at: '2026-10-19T00:00:00Z',
  blocks_this_week: 2, submissions_this_week: 1, enrollment_status: 'active', ...extra,
}) }))

vi.mock('../../lib/api', () => ({
  api: {
    getUsers: vi.fn().mockResolvedValue({ data: { users: [] }, error: null }),
    createDirectConversation: vi.fn(async ({ user_ids }: { user_ids: number[] }) => ({ data: { direct_conversation: { id: 100 + user_ids[0] } }, error: null, status: 201 })),
    createDirectMessage: vi.fn(async (conversationId: number) => (conversationId === 106
      ? { data: null, error: 'Couldn’t send.', status: 500 }
      : { data: {}, error: null, status: 201 })),
    getDashboard: vi.fn().mockResolvedValue({
      data: { dashboard: { cohorts: [{ cohort: { id: 2, name: 'Pilot', start_date: '2026-10-10', status: 'active', enrolled_count: 2, active_count: 2 }, ungraded_count: 0, students: [student(5, 'Maria Santos'), student(6, 'Bartholomew Fitzgerald', { last_sign_in_at: null, last_activity_at: null })] }] } },
      error: null,
    }),
  },
}))
// A plain textarea stands in for the rich editor in the message composer.
vi.mock('../../components/shared/MarkdownEditor', () => ({
  MarkdownEditor: ({ id, value, onChange }: { id: string; value: string; onChange: (value: string) => void }) => (
    <textarea id={id} value={value} onChange={(event) => onChange(event.target.value)} />
  ),
}))
vi.mock('../../lib/realtime', () => ({ subscribeToStaffPresence: () => Promise.resolve(() => undefined) }))

import { api } from '../../lib/api'
import { StudentManagement } from './StudentManagement'
import { ToastProvider } from '../../contexts/ToastContext'

const probe = { search: '' }
function LocationProbe() {
  const { search } = useLocation()
  useEffect(() => {
    probe.search = search
  }, [search])
  return null
}

async function mount(url: string) {
  const container = document.createElement('div')
  document.body.appendChild(container)
  const root: Root = createRoot(container)
  await act(async () => root.render(
    <MemoryRouter initialEntries={[url]}>
      <Routes><Route path="/admin/students" element={<ToastProvider><StudentManagement /><LocationProbe /></ToastProvider>} /></Routes>
    </MemoryRouter>,
  ))
  await act(async () => { await Promise.resolve() })
  return { container, cleanup: () => { act(() => root.unmount()); container.remove() } }
}

describe('student list keeps its search and filter in the URL', () => {
  beforeEach(() => { probe.search = '' })
  afterEach(() => vi.clearAllMocks())

  it('filters by enrollment pace independently of support attention', async () => {
    const cohort = { id: 2, name: 'Pilot', start_date: '2026-10-10', status: 'active', enrolled_count: 2, active_count: 2 }
    const joined_at = '2026-10-19T00:00:00Z'
    vi.mocked(api.getDashboard).mockResolvedValueOnce({ data: { dashboard: {
      student_paces: { 15: { behind: true, weeks_behind: 4, overdue_count: 8 }, 16: null },
      cohorts: [{ cohort, ungraded_count: 0, students: [
        student(5, 'Recent Joiner', { enrollment_id: 15, joined_at, status_label: 'On track', needs_attention: false }),
        student(6, 'Self Paced', { enrollment_id: 16, joined_at, status_label: 'Redo open', needs_attention: true }),
      ] }],
    } }, error: null } as any)
    const { container, cleanup } = await mount('/admin/students?cohort_id=2')
    expect(container.textContent).toContain('About 4 weeks behind')
    expect(container.textContent).toContain('No support action')
    expect(container.textContent).toContain('No pace target')
    expect(container.textContent).toContain('Redo open')
    expect(container.textContent).not.toContain('On track')
    const last7Header = [...container.querySelectorAll('th')].find((th) => th.textContent === 'Last 7 days')
    expect(last7Header?.classList.contains('2xl:table-cell')).toBe(true)
    expect(last7Header?.classList.contains('xl:table-cell')).toBe(false)
    const attentionBadge = [...container.querySelectorAll('td span')].find((el) => el.textContent === 'Redo open')
    expect(attentionBadge?.classList.contains('md:whitespace-nowrap')).toBe(true)
    const noSupportAction = [...container.querySelectorAll('td span')].find((el) => el.textContent === 'No support action')
    expect(noSupportAction?.classList.contains('md:whitespace-nowrap')).toBe(true)
    const chip = [...container.querySelectorAll<HTMLButtonElement>('button[aria-pressed]')]
      .find((button) => button.textContent?.startsWith('Behind on planned work'))!
    act(() => chip.click())
    expect(container.textContent).toContain('Recent Joiner')
    expect(container.textContent).not.toContain('Self Paced')
    expect(new URLSearchParams(probe.search).get('filter')).toBe('behind')
    expect(new URLSearchParams(probe.search).get('cohort_id')).toBe('2')
    cleanup()
  })

  it('restores search and filter from the URL and keeps unrelated params', async () => {
    const { container, cleanup } = await mount('/admin/students?q=bart&filter=never-signed-in&cohort_id=2')
    const input = container.querySelector<HTMLInputElement>('input[placeholder^="Search students"]')!
    expect(input.value).toBe('bart')
    expect(container.textContent).toContain('Bartholomew Fitzgerald')
    expect(container.textContent).not.toContain('Maria Santos')
    const neverChip = Array.from(container.querySelectorAll('button[aria-pressed]')).find((b) => b.getAttribute('aria-pressed') === 'true')!
    expect(neverChip.textContent).toMatch(/Never signed in/i)

    // Clearing the search and the filter removes those params but keeps cohort_id.
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!
    act(() => { setter.call(input, ''); input.dispatchEvent(new Event('input', { bubbles: true })) })
    act(() => (neverChip as HTMLButtonElement).click())
    expect(probe.search).toBe('?cohort_id=2')
    cleanup()
  })

  // U-0.5, T-3, U-4.3: status, "needs attention" and last active come from the
  // server's one source; the scope always shows and comes only from the URL.
  it('shows the server status, attention list, last active and URL scope', async () => {
    const payload = { data: { dashboard: { cohorts: [
      { cohort: { id: 2, name: 'Pilot', start_date: '2026-10-10', status: 'active', enrolled_count: 2, active_count: 2 }, ungraded_count: 0, students: [
        student(5, 'Maria Santos', { needs_attention: true, status_label: 'Going quiet', completed_lessons: 25, total_lessons: 40, last_seen_at: null }),
        student(6, 'Bartholomew Fitzgerald', { needs_attention: false, status_label: 'On track', completed_lessons: 3, total_lessons: 40, last_activity_at: new Date().toISOString() }),
      ] },
      { cohort: { id: 3, name: 'Cohort 3', start_date: '2026-10-10', status: 'active', enrolled_count: 1, active_count: 1 }, ungraded_count: 0, students: [student(7, 'Casey Lim', { needs_attention: false, status_label: 'On track' })] },
    ] } }, error: null } as any
    vi.mocked(api.getDashboard).mockResolvedValueOnce(payload).mockResolvedValueOnce(payload)
    const all = await mount('/admin/students')
    const scope = all.container.querySelector('[data-scope-control]')!
    expect(scope.getAttribute('data-scope-control')).toBe('all')
    expect(scope.textContent).toContain('Showing:All cohorts')
    expect(all.container.textContent).not.toMatch(/Not started|Quiet \(2-7|7\+ days quiet|at risk/i)
    expect(all.container.textContent).toContain('25 of 40 lessons')
    expect(all.container.textContent).toContain('Going quiet')
    // "Last active" is learning activity, never the app heartbeat (which is null here).
    expect(all.container.textContent).not.toContain('Last active: Never')
    const chip = [...all.container.querySelectorAll('button[aria-pressed]')].find((button) => button.textContent?.startsWith('Needs attention'))!
    expect(chip.textContent).toContain('1')
    all.cleanup()

    // Old "at risk" links open the attention filter; a cohort in the URL tints the scope.
    const filtered = await mount('/admin/students?filter=at-risk&cohort_id=2')
    const filteredScope = filtered.container.querySelector('[data-scope-control]')!
    expect(filteredScope.getAttribute('data-scope-control')).toBe('filtered')
    expect(filteredScope.textContent).toContain('Pilot')
    expect(filtered.container.textContent).toContain('Maria Santos')
    expect(filtered.container.textContent).not.toContain('Bartholomew Fitzgerald')
    expect(filtered.container.textContent).not.toContain('Casey Lim')
    filtered.cleanup()
  })

  it('messages selected students through a composer', async () => {
    const { container, cleanup } = await mount('/admin/students')
    expect(container.querySelector('button[aria-label="Message Maria Santos"]')).toBeTruthy()
    for (const name of ['Maria Santos', 'Bartholomew Fitzgerald']) {
      await act(async () => { container.querySelector<HTMLInputElement>(`input[aria-label="Select ${name}"]`)!.click() })
    }
    expect(container.textContent).toContain('2 selected')
    const open = [...container.querySelectorAll('button')].find((button) => button.textContent === 'Message selected')!
    await act(async () => { open.click() })
    const dialog = document.querySelector('[role="dialog"]')!
    expect(dialog.textContent).toContain('Message 2 students')
    expect(dialog.textContent).toContain('Maria Santos, Bartholomew Fitzgerald')
    expect([...dialog.querySelectorAll('button')].find((button) => button.textContent?.includes('Send to 2 students'))?.hasAttribute('disabled')).toBe(true)
    cleanup()
  })

  it('keeps a student selected when their message did not send', async () => {
    const { container, cleanup } = await mount('/admin/students')
    for (const name of ['Maria Santos', 'Bartholomew Fitzgerald']) {
      await act(async () => { container.querySelector<HTMLInputElement>(`input[aria-label="Select ${name}"]`)!.click() })
    }
    await act(async () => { [...container.querySelectorAll('button')].find((button) => button.textContent === 'Message selected')!.click() })
    const textarea = document.querySelector<HTMLTextAreaElement>('[role="dialog"] textarea')!
    act(() => {
      Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(textarea, 'Checking in')
      textarea.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => { document.querySelector<HTMLFormElement>('[role="dialog"] form')!.requestSubmit() })
    const done = [...document.querySelectorAll('[role="dialog"] button')].find((button) => button.textContent === 'Done') as HTMLButtonElement
    await act(async () => { done.click() })

    // Maria got the message and leaves the selection; Bartholomew's failed, so he stays for the next batch.
    expect(container.textContent).toContain('1 selected')
    expect(container.querySelector<HTMLInputElement>('input[aria-label="Select Maria Santos"]')!.checked).toBe(false)
    expect(container.querySelector<HTMLInputElement>('input[aria-label="Select Bartholomew Fitzgerald"]')!.checked).toBe(true)
    cleanup()
  })

  it('falls back to all students for an unknown filter', async () => {
    const { container, cleanup } = await mount('/admin/students?filter=nonsense')
    expect(container.textContent).toContain('Maria Santos')
    expect(container.textContent).toContain('Bartholomew Fitzgerald')
    cleanup()
  })
  it('includes omitted enrollments with status, exact workspace links, active-first order and cohort filtering', async () => {
    vi.mocked(api.getUsers).mockResolvedValueOnce({ data: { users: [
      { id: 10, full_name: 'Paused Learner', email: 'paused@example.com', enrollments: [{ id: 10, cohort_id: 3, cohort_name: 'Older cohort', status: 'paused' }] },
      { id: 11, full_name: 'Completed Learner', email: 'completed@example.com', enrollments: [{ id: 11, cohort_id: 3, cohort_name: 'Older cohort', status: 'completed' }] },
      { id: 12, full_name: 'Expired Learner', email: 'expired@example.com', enrollments: [{ id: 12, cohort_id: 3, cohort_name: 'Older cohort', status: 'active', access_expires_at: '2020-01-01T00:00:00Z' }] },
      { id: 13, full_name: 'Past Learner', email: 'past@example.com', enrollments: [{ id: 13, cohort_id: 4, cohort_name: 'Past cohort', status: 'active', cohort_status: 'completed' }] },
      { id: 14, full_name: 'Z Active Learner', email: 'active@example.com', enrollments: [{ id: 14, cohort_id: 3, cohort_name: 'Older cohort', status: 'active' }] },
    ] }, error: null } as any)
    const { container, cleanup } = await mount('/admin/students?cohort_id=3')
    for (const [id, label] of [[10, 'Paused'], [11, 'Completed'], [12, 'Access ended'], [14, 'Active']]) {
      expect(container.querySelector(`a[href="/admin/cohorts/3/students/${id}/overview"]`)?.textContent).toContain(label)
    }
    expect(container.textContent).not.toContain('Past Learner')
    const rows = [...container.querySelectorAll('a[href*="/admin/cohorts/3/students/"]')]
    expect(rows[0].textContent).toContain('Z Active Learner')
    expect(container.querySelector('option[value="4"]')?.textContent).toBe('Past cohort')
    const select = container.querySelector('select')!
    await act(async () => { select.value = '4'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    expect(container.querySelector('a[href="/admin/cohorts/4/students/13/overview"]')?.textContent).toContain('Access ended')
    expect(container.textContent).not.toContain('Paused Learner')
    cleanup()
  })


  it('renders the directory with a retry when the dashboard request fails', async () => {
    vi.mocked(api.getDashboard).mockRejectedValueOnce(new Error('offline'))
    vi.mocked(api.getUsers).mockResolvedValueOnce({ data: { users: [
      { id: 20, full_name: 'Directory Learner', email: 'directory@example.com', enrollments: [{ id: 20, cohort_id: 3, cohort_name: 'Older cohort', status: 'paused' }] },
    ] }, error: null } as any)
    const { container, cleanup } = await mount('/admin/students')
    expect(container.textContent).not.toContain('Loading students')
    expect(container.querySelector('[role=alert]')?.textContent).toContain("couldn't load")
    expect(container.textContent).toContain('Directory Learner')
    const retry = [...container.querySelectorAll('button')].find((button) => button.textContent === 'Try again')!
    await act(async () => { retry.click(); await Promise.resolve() })
    await act(async () => { await Promise.resolve() })
    expect(api.getDashboard).toHaveBeenCalledTimes(2)
    expect(container.querySelector('[role=alert]')).toBeNull()
    cleanup()
  })

  it('keeps an archived learner\'s enrollment when a cohort filter is selected', async () => {
    vi.mocked(api.getUsers).mockResolvedValueOnce({ data: { users: [
      { id: 30, full_name: 'Archived Learner', email: 'archived@example.com', archived_at: '2026-10-01T00:00:00Z', enrollments: [{ id: 30, cohort_id: 3, cohort_name: 'Older cohort', status: 'completed' }] },
    ] }, error: null } as any)
    const { container, cleanup } = await mount('/admin/students?cohort_id=3')
    expect(container.querySelector('a[href="/admin/cohorts/3/students/30/overview"]')?.textContent).toContain('Archived Learner')
    cleanup()
  })

})
