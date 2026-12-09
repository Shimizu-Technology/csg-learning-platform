// @vitest-environment jsdom
import { act, StrictMode } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider, MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { MessageView as ChannelMessage, ChannelMessageEvent } from '../../types/api'
import { Messages } from './Messages'
import { StudentWorkspace } from '../admin/StudentWorkspace'
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => async () => false }))

const fixture = vi.hoisted(() => ({ v2: false, staff: true, responses: {} as Record<string, unknown>, calls: vi.fn(), emit: null as null | ((event: unknown) => void) }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 1, full_name: 'Staff', role: fixture.staff ? 'admin' : 'student', is_staff: fixture.staff } }) }))
const setCohort = vi.fn()
vi.mock('../../contexts/CohortContext', () => ({ useCohortContext: () => ({ loading: false, selectedCohortId: 1, selectedCohort: { id: 1, features: { student_experience_v2: fixture.v2 } }, setSelectedCohort: setCohort }) }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ error: vi.fn(), success: vi.fn() }) }))
vi.mock('../../lib/realtime', () => ({ subscribeToUserMessages: vi.fn(async (receive) => { fixture.emit = receive; return Object.assign(vi.fn(), { perform: vi.fn() }) }), isMessageTypingEvent: () => false }))
vi.mock('../../lib/api', () => ({ api: new Proxy({}, { get: (_, key) => async (...args: unknown[]) => { fixture.calls(key, ...args); return { data: await (fixture.responses[String(key)] ?? null), error: null } } }) }))
;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true
const message = (id: number, parent: number | null = null): ChannelMessage => ({ id, channel_id: 2, direct_conversation_id: null, parent_message_id: parent, body: `Message ${id}`, created_at: new Date(2026, 0, 1, 0, id).toISOString(), updated_at: '', edited_at: null, deleted_at: null, pinned_at: null, pinned_by_id: null, mine: false, author: { id: 3, full_name: 'Learner', email: 'l@example.com', role: 'student', avatar_url: null }, attachments: [], reactions: [], mention_user_ids: [] })
let root: Root
let container: HTMLDivElement
let frames: FrameRequestCallback[]
const scroll = vi.fn()
const anchorScroll = vi.fn()
beforeEach(() => {
  fixture.calls.mockClear(); setCohort.mockClear(); frames = []
  fixture.v2 = false
  fixture.staff = true
  fixture.responses = {
    getWorkspaces: { workspaces: [{ id: 1, cohort_id: 1, name: 'Cohort', workspace_type: 'cohort', member_count: 2 }] },
    getChannels: { channels: [{ id: 2, workspace_id: 1, cohort_id: 1, name: 'General', unread_count: 200, last_read_at: null, muted: false }] },
    getDirectConversations: { direct_conversations: [] }, getWorkspace: { workspace: { id: 1, members: [] } }, getAvailableDirectUsers: { users: [] },
  }
  fixture.responses.getChannel = { channel: (fixture.responses.getChannels as { channels: unknown[] }).channels[0], messages: [message(200), message(201)], pinned_messages: [], meta: { oldest_message_id: 200, newest_message_id: 201, has_older: true, has_newer: false } }
  window.matchMedia = vi.fn(() => ({ matches: true, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  window.requestAnimationFrame = vi.fn((callback) => { frames.push(callback); return frames.length })
  window.cancelAnimationFrame = vi.fn()
  HTMLElement.prototype.scrollTo = scroll.mockReset().mockImplementation(function (this: HTMLElement, options: ScrollToOptions) { this.scrollTop = Math.max(0, Number(options.top) - this.clientHeight) })
  HTMLElement.prototype.scrollIntoView = anchorScroll.mockReset()
  Object.defineProperty(HTMLElement.prototype, 'scrollHeight', { configurable: true, get: () => 2000 })
  Object.defineProperty(HTMLElement.prototype, 'clientHeight', { configurable: true, get: () => 500 })
  container = document.createElement('div'); document.body.appendChild(container); root = createRoot(container)
})
afterEach(async () => { await act(async () => root.unmount()); container.remove(); window.sessionStorage.clear(); vi.restoreAllMocks() })
async function open(path: string, beforeFrames?: () => void, strict = false) {
  const app = <MemoryRouter initialEntries={[path]}><Routes><Route path="/messages/:channelId" element={<Messages />} /></Routes></MemoryRouter>
  await act(async () => root.render(strict ? <StrictMode>{app}</StrictMode> : app))
  if (beforeFrames) await act(async () => beforeFrames())
  for (let i = 0; i < 5; i++) await act(async () => { const pending = frames.splice(0); pending.forEach((callback) => callback(0)) })
}
it('resolves an old root outside the loaded window, opens a long thread and displays the named reply', async () => {
  const replies = Array.from({ length: 80 }, (_, index) => message(index + 110, 1))
  fixture.responses.getMessageDestination = { message_id: 150, thread_root_id: 1, channel_id: 2, direct_conversation_id: null, workspace_id: 1 }
  fixture.responses.getMessageThread = { root_message: { ...message(1), reply_count: 210 }, replies }
  await open('/messages/2?message_id=150')
  expect(fixture.calls).toHaveBeenCalledWith('getMessageDestination', 150)
  expect(fixture.calls).toHaveBeenCalledWith('getMessageThread', 1, { around_message_id: 150, message_limit: 80 })
  expect(fixture.calls).toHaveBeenCalledWith('getChannel', 2, { around_message_id: 1 })
  expect(container.querySelector('#message-150')).not.toBeNull()
  expect(anchorScroll).toHaveBeenCalledWith({ block: 'center', behavior: 'auto' })
  expect(fixture.calls).toHaveBeenCalledWith('markChannelRead', 2, 150)
  expect(fixture.calls.mock.calls.filter(([key]) => key === 'markChannelRead').every(([, , id]) => id === 150)).toBe(true)
}, 15000)
it('highlights a root destination without opening a thread', async () => {
  fixture.responses.getMessageDestination = { message_id: 1, thread_root_id: 1, channel_id: 2, direct_conversation_id: null, workspace_id: 1 }
  ;(fixture.responses.getChannel as { messages: ChannelMessage[] }).messages.unshift(message(1))
  await open('/messages/2?message_id=1')
  expect(container.querySelector('#message-1')).not.toBeNull()
  expect(container.querySelector('[aria-label="Close thread"]')).toBeNull()
  expect(fixture.calls).toHaveBeenCalledWith('markChannelRead', 2, 1)
})
it('opens at latest despite a saved history position and leaves the unread divider available', async () => {
  window.sessionStorage.setItem('csg-message-scroll:1:channel:2', JSON.stringify({ atBottom: false, distanceFromBottom: 1200 }))
  await open('/messages/2', () => {
    const pane = container.querySelector('#message-201')?.closest('.overflow-y-auto')
    pane?.dispatchEvent(new Event('scroll', { bubbles: true }))
  })
  expect(scroll).toHaveBeenCalledWith({ top: 2000, behavior: expect.any(String) })
  expect(container.querySelector('[data-unread-divider]')).not.toBeNull()
})
it('preserves history position on a new arrival and shows the new-message jump', async () => {
  await open('/messages/2')
  const pane = container.querySelector('#message-200')?.closest('.overflow-y-auto') as HTMLElement
  expect(pane).not.toBeNull()
  await act(async () => { pane.dispatchEvent(new Event('wheel', { bubbles: true })); pane.scrollTop = 100; pane.dispatchEvent(new Event('scroll', { bubbles: true })) })
  scroll.mockClear()
  await act(async () => fixture.emit?.({ event: 'created', channel_id: 2, message: message(202) } as ChannelMessageEvent))
  for (let i = 0; i < 3; i++) await act(async () => { frames.splice(0).forEach((callback) => callback(0)) })
  expect(scroll).not.toHaveBeenCalled()
  expect(container.textContent).toContain('New messages')
})
it('does not advance any cursor when a destination cannot resolve', async () => {
  fixture.responses.getMessageThread = null
  await open('/messages/2?message_id=999')
  expect(fixture.calls.mock.calls.filter(([key]) => key === 'markChannelRead')).toHaveLength(0)
})

it('acknowledges the visible latest root without clearing a hidden newer reply', async () => {
  const response = fixture.responses.getChannel as { messages: ChannelMessage[]; meta: { newest_message_id: number } }
  response.messages.push(message(202, 201)); response.meta.newest_message_id = 202
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    return { top: this.id.startsWith('message-') ? 100 : 0, bottom: 500, left: 0, right: 100, width: 100, height: 400, x: 0, y: 0, toJSON: () => ({}) }
  })
  await open('/messages/2')
  expect(fixture.calls).toHaveBeenCalledWith('markChannelRead', 2, 201)
  expect(fixture.calls.mock.calls.filter(([key]) => key === 'markChannelRead').every(([, , id]) => id === 201)).toBe(true)
})

it('moves the unread divider back to the opening read cutoff when history loads', async () => {
  const response = fixture.responses.getChannel as { channel: { last_read_at: string }; messages: ChannelMessage[]; meta: { has_older: boolean } }
  response.channel.last_read_at = message(50).created_at
  await open('/messages/2')
  expect(container.querySelector('[data-unread-divider]')?.parentElement?.querySelector('#message-200')).not.toBeNull()
  fixture.responses.getChannel = { ...response, messages: [message(49), message(50), message(51)], meta: { ...response.meta, has_older: false } }
  const earlier = Array.from(container.querySelectorAll('button')).find((button) => button.textContent === 'Load earlier messages')!
  await act(async () => earlier.click())
  expect(container.querySelector('[data-unread-divider]')?.parentElement?.querySelector('#message-51')).not.toBeNull()
})

it.each([true, false])('advances anchored thread reads only after intentional scrolling (desktop=%s)', async (desktop) => {
  window.matchMedia = vi.fn(() => ({ matches: desktop, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  fixture.responses.getMessageDestination = { message_id: 150, thread_root_id: 1, channel_id: 2, direct_conversation_id: null, workspace_id: 1 }
  fixture.responses.getMessageThread = { root_message: message(1), replies: [message(150, 1), message(151, 1), message(152, 1)], meta: { has_older: true, has_newer: true, oldest_message_id: 150, newest_message_id: 152 } }
  let displayedId = 151
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    const top = this.id.startsWith('message-') ? (this.id === `message-${displayedId}` ? 100 : 900) : 0
    return { top, bottom: top + 500, left: 0, right: 100, width: 100, height: 500, x: 0, y: top, toJSON: () => ({}) }
  })
  await open('/messages/2?message_id=150')
  const pane = container.querySelector('#message-151')?.closest('.overflow-y-auto') as HTMLElement
  fixture.calls.mockClear()
  await act(async () => pane.dispatchEvent(new Event('scroll', { bubbles: true })))
  expect(fixture.calls.mock.calls.filter(([key]) => key === 'markChannelRead')).toHaveLength(0)
  await act(async () => { pane.dispatchEvent(new Event('wheel', { bubbles: true })); pane.dispatchEvent(new Event('scroll', { bubbles: true })) })
  expect(fixture.calls).toHaveBeenCalledWith('markChannelRead', 2, 151)
  displayedId = 150
  fixture.calls.mockClear()
  await act(async () => pane.dispatchEvent(new Event('scroll', { bubbles: true })))
  expect(fixture.calls.mock.calls.filter(([key]) => key === 'markChannelRead')).toHaveLength(0)
})
it('preserves latest and anchor through late image/viewport layout, then relinquishes on intent', async () => {
  const callbacks: ResizeObserverCallback[] = []
  vi.stubGlobal('ResizeObserver', class { constructor(callback: ResizeObserverCallback) { callbacks.push(callback) } observe() {} disconnect() {} })
  const imageMessage = message(201)
  imageMessage.attachments = [{ id: 1, filename: 'large.png', content_type: 'image/png', byte_size: 1, image: true, url: '/late.png' }]
  ;(fixture.responses.getChannel as { messages: ChannelMessage[] }).messages = [message(200), imageMessage]
  await open('/messages/2')
  const image = container.querySelector('img[src="/late.png"]')!
  expect(image.getAttribute('width')).toBe('640')
  expect(image.getAttribute('height')).toBe('360')
  const pane = image.closest('.overflow-y-auto') as HTMLElement
  pane.scrollTop = 0
  await act(async () => callbacks.at(-1)!([], {} as ResizeObserver))
  expect(pane.scrollTop).toBeGreaterThan(0)
  await act(async () => pane.dispatchEvent(new Event('wheel', { bubbles: true })))
  pane.scrollTop = 100
  await act(async () => callbacks.at(-1)!([], {} as ResizeObserver))
  expect(pane.scrollTop).toBe(100)
  vi.unstubAllGlobals()
})

it('keeps a contiguous bounded thread window separate from feed replies and pages both ways', async () => {
  fixture.responses.getMessageDestination = { message_id: 150, thread_root_id: 1, channel_id: 2, direct_conversation_id: null, workspace_id: 1 }
  ;(fixture.responses.getChannel as { messages: ChannelMessage[] }).messages = [message(1), message(20, 1), message(150, 1)]
  fixture.responses.getMessageThread = { root_message: message(1), replies: [message(149, 1), message(150, 1)], meta: { oldest_message_id: 149, newest_message_id: 150, has_older: true, has_newer: true } }
  await open('/messages/2?message_id=150')
  expect(container.querySelector('#message-20')).toBeNull()
  expect(container.querySelector('#message-150')).not.toBeNull()
  expect(fixture.calls.mock.calls.filter(([key]) => key === 'getMessageThread')).toHaveLength(1)
  fixture.responses.getMessageThread = { root_message: message(1), replies: [message(148, 1)], meta: { oldest_message_id: 148, newest_message_id: 148, has_older: false, has_newer: true } }
  await act(async () => Array.from(container.querySelectorAll('button')).find((b) => b.textContent === 'Load earlier replies')!.click())
  expect(fixture.calls).toHaveBeenCalledWith('getMessageThread', 1, { before_message_id: 149, message_limit: 80 })
  expect(container.querySelector('#message-148')).not.toBeNull()
  fixture.responses.getMessageThread = { root_message: message(1), replies: [message(151, 1)], meta: { oldest_message_id: 151, newest_message_id: 151, has_older: true, has_newer: false } }
  await act(async () => Array.from(container.querySelectorAll('button')).find((b) => b.textContent === 'Load newer replies')!.click())
  expect(fixture.calls).toHaveBeenCalledWith('getMessageThread', 1, { after_message_id: 150, message_limit: 80 })
  expect(container.querySelector('#message-151')).not.toBeNull()
})

it.each([true, false])('queues historical live replies behind a counted latest action (desktop=%s)', async (desktop) => {
  window.matchMedia = vi.fn(() => ({ matches: desktop, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  fixture.responses.getMessageDestination = { message_id: 150, thread_root_id: 1, channel_id: 2, direct_conversation_id: null, workspace_id: 1 }
  fixture.responses.getMessageThread = { root_message: message(1), replies: [message(149, 1), message(150, 1), message(151, 1)], meta: { oldest_message_id: 149, newest_message_id: 151, has_older: true, has_newer: true } }
  await open('/messages/2?message_id=150')
  const pane = container.querySelector('#message-150')!.closest('.overflow-y-auto') as HTMLElement
  await act(async () => { pane.dispatchEvent(new Event('wheel', { bubbles: true })); pane.scrollTop = 100; pane.dispatchEvent(new Event('scroll', { bubbles: true })) })
  fixture.calls.mockClear()
  await act(async () => { fixture.emit?.({ event: 'created', channel_id: 2, message: message(601, 1) }); fixture.emit?.({ event: 'created', channel_id: 2, message: message(601, 1) }) })
  expect(container.querySelector('#message-601')).toBeNull()
  expect(container.textContent).toContain('New replies (1)')
  // Focus/reconnect refreshes must preserve the same contiguous window as Cable.
  fixture.responses.getChannel = { channel: (fixture.responses.getChannels as { channels: unknown[] }).channels[0], messages: [message(1), message(601, 1)], meta: { oldest_message_id: 1, newest_message_id: 601, has_older: true, has_newer: false } }
  await act(async () => window.dispatchEvent(new Event('focus')))
  expect(container.querySelector('#message-601')).toBeNull()
  expect(container.querySelector('#message-150')).not.toBeNull()
  expect(container.textContent).toContain('New replies (1)')
  fixture.responses.getMessageThread = { root_message: message(1), replies: [message(152, 1), message(153, 1)], meta: { oldest_message_id: 152, newest_message_id: 153, has_older: true, has_newer: true } }
  await act(async () => Array.from(container.querySelectorAll('button')).find((b) => b.textContent === 'Load newer replies')!.click())
  for (let i = 0; i < 3; i++) await act(async () => frames.splice(0).forEach((callback) => callback(0)))
  expect(pane.scrollTop).toBe(100)
  expect(container.querySelector('#message-601')).toBeNull()
  expect(fixture.calls.mock.calls.filter(([key]) => key === 'markChannelRead')).toHaveLength(0)
  fixture.responses.getMessageThread = { root_message: message(1), replies: [message(600, 1), message(601, 1)], meta: { oldest_message_id: 600, newest_message_id: 601, has_older: true, has_newer: false } }
  await act(async () => Array.from(container.querySelectorAll('button')).find((b) => b.textContent === 'New replies (1)')!.click())
  for (let i = 0; i < 3; i++) await act(async () => frames.splice(0).forEach((callback) => callback(0)))
  expect(fixture.calls).toHaveBeenCalledWith('getMessageThread', 1, { message_limit: 80 })
  expect(container.querySelector('#message-601')).not.toBeNull()
  expect(container.querySelector('#message-150')).toBeNull()
  expect(container.textContent).not.toContain('New replies (1)')
}, 15000)


it.each([true, false])('retains arrivals beyond a deferred latest response and prevents a disconnected window (desktop=%s)', async (desktop) => {
  window.matchMedia = vi.fn(() => ({ matches: desktop, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  fixture.responses.getMessageDestination = { message_id: 150, thread_root_id: 1, channel_id: 2, direct_conversation_id: null, workspace_id: 1 }
  const response = (ids: number[], hasNewer: boolean) => ({ root_message: message(1), replies: ids.map((id) => message(id, 1)), meta: { oldest_message_id: ids[0], newest_message_id: ids.at(-1), has_older: true, has_newer: hasNewer } })
  fixture.responses.getMessageThread = response([149, 150, 151], true)
  await open('/messages/2?message_id=150')
  const emit = async (id: number) => act(async () => { fixture.emit?.({ event: 'created', channel_id: 2, message: message(id, 1) }) })
  const pressLatest = async () => act(async () => Array.from(container.querySelectorAll('button')).find((button) => button.textContent?.startsWith('New replies'))!.click())
  await emit(599)
  let resolveLatest!: (value: unknown) => void
  fixture.responses.getMessageThread = new Promise((resolve) => { resolveLatest = resolve })
  await pressLatest()
  await emit(600); await emit(601); await emit(601)
  await act(async () => resolveLatest(response([599, 600], false)))
  expect(container.querySelector('#message-150')).toBeNull()
  expect(container.querySelector('#message-600')).not.toBeNull()
  expect(container.querySelector('#message-601')).toBeNull()
  expect(container.textContent).toContain('New replies (1)')
  fixture.calls.mockClear()
  await emit(602)
  expect(container.querySelector('#message-602')).toBeNull()
  expect(container.textContent).toContain('New replies (2)')
  const pane = container.querySelector('#message-600')!.closest('.overflow-y-auto') as HTMLElement
  let displayedId = 600
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    const top = this.id.startsWith('message-') && this.id !== `message-${displayedId}` ? 900 : 0
    return { top, bottom: top + 500, left: 0, right: 100, width: 100, height: 500, x: 0, y: top, toJSON: () => ({}) }
  })
  await act(async () => { pane.dispatchEvent(new Event('wheel', { bubbles: true })); pane.dispatchEvent(new Event('scroll', { bubbles: true })) })
  expect(fixture.calls).toHaveBeenCalledWith('markChannelRead', 2, 600)
  expect(fixture.calls.mock.calls.filter(([key]) => key === 'markChannelRead').every(([, , id]) => Number(id) <= 600)).toBe(true)
  fixture.responses.getMessageThread = response([600, 601, 602], false)
  await pressLatest()
  expect(container.querySelector('#message-601')).not.toBeNull()
  expect(container.querySelector('#message-602')).not.toBeNull()
  expect(container.textContent).not.toContain('New replies (2)')
  displayedId = 602
  await act(async () => pane.dispatchEvent(new Event('scroll', { bubbles: true })))
  expect(fixture.calls).toHaveBeenCalledWith('markChannelRead', 2, 602)
}, 15000)

it('opens channel author context and closes to the same message without repositioning', async () => {
  fixture.responses.getUser = { enrollments: [{ id: 1, cohort_id: 1, cohort_name: 'Cohort', status: 'active' }] }
  await open('/messages/2')
  const row = container.querySelector('#message-200')!
  const opener = row.querySelector('[aria-label="View Learner"]') as HTMLButtonElement
  scroll.mockClear(); anchorScroll.mockClear()
  opener.focus()
  await act(async () => opener.click())
  expect(fixture.calls).toHaveBeenCalledWith('getUser', 3)
  expect(document.querySelector('[aria-label="Student context"]')).not.toBeNull()
  await act(async () => (document.querySelector('aside [aria-label="Close student context"]') as HTMLButtonElement).click())
  expect(container.querySelector('#message-200')).toBe(row)
  expect(scroll).not.toHaveBeenCalled()
  expect(anchorScroll).not.toHaveBeenCalled()
  expect(document.activeElement).toBe(opener)
})

it('lets phone conversation options leave a thread for the pinned-message view', async () => {
  const previousWidth = window.innerWidth
  Object.defineProperty(window, 'innerWidth', { configurable: true, value: 390 })
  window.matchMedia = vi.fn(() => ({ matches: false, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  try {
    fixture.responses.getMessageDestination = { message_id: 150, thread_root_id: 1, channel_id: 2, direct_conversation_id: null, workspace_id: 1 }
    fixture.responses.getMessageThread = { root_message: message(1), replies: [message(150, 1)] }
    await open('/messages/2?message_id=150')
    expect(container.textContent).toContain('Replying in thread')
    await act(async () => (container.querySelector('[aria-label="Conversation options"]') as HTMLButtonElement).click())
    const pins = [...document.querySelectorAll('button')].find((button) => button.textContent?.startsWith('Pinned messages ('))!
    await act(async () => pins.click())
    expect(container.textContent).toContain('Pinned messages stay easy to find')
    expect(container.textContent).not.toContain('Replying in thread')
  } finally { Object.defineProperty(window, 'innerWidth', { configurable: true, value: previousWidth }) }
})

it.each([['link', 150], ['browser', 150], ['link', 1], ['browser', 1]] as const)('returns from full student workspace with %s Back to thread message %s', async (back, anchorId) => {
  fixture.responses.getUser = { enrollments: [{ id: 1, cohort_id: 1, cohort_name: 'Cohort', status: 'active' }] }
  fixture.responses.getStudentProgress = { user: { id: 3, full_name: 'Learner', email: 'l@example.com' }, cohort: { id: 1, name: 'Cohort' }, enrollment: { id: 1, status: 'active', module_assignments: [] }, modules: [], overall_progress: { total: 0, completed: 0, percentage: 0 }, recent_activity: [] }
  fixture.responses.getCohort = { cohort: { id: 1, name: 'Cohort', students: [], modules: [] } }
  fixture.responses.getSubmissions = { submissions: [] }; fixture.responses.getHelpRequests = { help_requests: [] }
  fixture.responses.getStudentWatchProgress = { watch_progresses: [] }; fixture.responses.getStudentLessonVideoProgress = { lesson_videos: [] }
  fixture.responses.getInterventions = { interventions: [] }; fixture.responses.getRecoveryPlans = { recovery_plans: [] }
  fixture.responses.getMessageDestination = { message_id: anchorId, thread_root_id: 1, channel_id: 2, direct_conversation_id: null, workspace_id: 1 }
  fixture.responses.getMessageThread = { root_message: message(1), replies: [message(150, 1), message(151, 1)] }
  const router = createMemoryRouter([
    { path: '/messages/:channelId', element: <Messages /> },
    { path: '/admin/cohorts/:cohortId/students/:id/:tab', element: <StudentWorkspace /> },
  ], { initialEntries: [`/messages/2?message_id=${anchorId}&thread_id=1`] })
  await act(async () => root.render(<RouterProvider router={router} />))
  for (let i = 0; i < 5; i++) await act(async () => frames.splice(0).forEach((callback) => callback(0)))
  const rows = container.querySelectorAll(`#message-${anchorId}`)
  const row = rows[rows.length - 1] as HTMLElement
  const pane = row.closest('.overflow-y-auto') as HTMLElement
  vi.spyOn(pane, 'getBoundingClientRect').mockReturnValue({ top: 0, bottom: 500 } as DOMRect)
  vi.spyOn(row, 'getBoundingClientRect').mockReturnValue({ top: 25, bottom: 85 } as DOMRect)
  await act(async () => (row.querySelector('[aria-label="View Learner"]') as HTMLButtonElement).click())
  await act(async () => (Array.from(document.querySelectorAll('[data-state="open"] aside button, [data-state="open"] aside a')).find((button) => button.textContent?.includes('Open student page')) as HTMLButtonElement).click())
  const returnLink = Array.from(container.querySelectorAll('a')).find((link) => link.textContent?.includes('Back to conversation'))!
  expect(returnLink?.getAttribute('href')).toBe(`/messages/2?message_id=${anchorId}&thread_id=1&message_offset=25`)
  fixture.calls.mockClear(); anchorScroll.mockClear(); scroll.mockClear()
  if (back === 'link') await act(async () => returnLink.click())
  else await act(async () => { await router.navigate(-1) })
  for (let i = 0; i < 5; i++) await act(async () => frames.splice(0).forEach((callback) => callback(0)))
  expect(fixture.calls).toHaveBeenCalledWith('getMessageDestination', anchorId)
  expect(fixture.calls).toHaveBeenCalledWith('getMessageThread', 1, { around_message_id: anchorId, message_limit: 80 })
  expect(container.querySelector('[aria-label="Close thread"]')).not.toBeNull()
  expect(anchorScroll).toHaveBeenCalledWith({ block: 'center', behavior: 'auto' })
  expect(scroll).not.toHaveBeenCalledWith({ top: 2000, behavior: expect.any(String) })
})

it('does not mark realtime arrivals or obscured rows read while student context is open', async () => {
  fixture.responses.getUser = { enrollments: [{ id: 1, cohort_id: 1, cohort_name: 'Cohort', status: 'active' }] }
  await open('/messages/2')
  const row = container.querySelector('#message-200')!
  await act(async () => (row.querySelector('[aria-label="View Learner"]') as HTMLButtonElement).click())
  fixture.calls.mockClear()
  await act(async () => fixture.emit?.({ event: 'created', channel_id: 2, message: message(202) } as ChannelMessageEvent))
  const pane = row.closest('.overflow-y-auto') as HTMLElement
  await act(async () => { pane.dispatchEvent(new Event('wheel', { bubbles: true })); pane.dispatchEvent(new Event('scroll', { bubbles: true })) })
  for (let i = 0; i < 3; i++) await act(async () => frames.splice(0).forEach((callback) => callback(0)))
  expect(fixture.calls.mock.calls.filter(([key]) => key === 'markChannelRead')).toHaveLength(0)
})

it('opens Reply on an old pin through the exact destination loader', async () => {
  const pin = { ...message(1), pinned_at: message(1).created_at, reply_count: 5 };
  (fixture.responses.getChannel as { pinned_messages: ChannelMessage[] }).pinned_messages = [pin]
  fixture.responses.getMessageDestination = { message_id: 1, thread_root_id: 1, channel_id: 2, workspace_id: 1 }
  fixture.responses.getMessageThread = { root_message: pin, replies: [message(2, 1)], meta: { has_older: false, has_newer: false } }
  await open('/messages/2')
  // Pinned messages moved from a header tab into the ⋯ menu (U-4.11).
  await act(async () => container.querySelector<HTMLButtonElement>('[aria-label="Conversation options"]')!.click())
  await act(async () => Array.from(container.querySelectorAll('[role="menuitem"]')).find((item) => item.textContent?.includes('Pinned'))!.dispatchEvent(new MouseEvent('click', { bubbles: true })))
  await act(async () => container.querySelector<HTMLButtonElement>('#message-1 [aria-label="Reply"]')!.click())
  for (let i = 0; i < 5; i++) await act(async () => frames.splice(0).forEach((callback) => callback(0)))
  expect(fixture.calls).toHaveBeenCalledWith('getMessageDestination', 1)
  expect(container.querySelector('[aria-label="Close thread"]')).not.toBeNull()
  expect(container.querySelector('#message-2')).not.toBeNull()
})
it('opens phone More actions for an old pinned reply outside the feed', async () => {
  window.matchMedia = vi.fn(() => ({ matches: false, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  const pin = { ...message(2, 1), pinned_at: message(2).created_at };
  (fixture.responses.getChannel as { pinned_messages: ChannelMessage[] }).pinned_messages = [pin]
  await open('/messages/2')
  await act(async () => container.querySelector<HTMLButtonElement>('[aria-label="Conversation options"]')!.click())
  await act(async () => Array.from(document.querySelectorAll('button')).find((button) => button.textContent?.includes('Pinned messages ('))!.click())
  await act(async () => container.querySelector<HTMLButtonElement>('#message-2 [aria-label="Open message actions"]')!.click())
  expect(document.body.textContent).toContain('Copy message')
})
it('refreshes conversation summaries after another tab reads and after focus', async () => {
  await open('/messages/2')
  fixture.calls.mockClear()
  await act(async () => window.dispatchEvent(new StorageEvent('storage', { key: 'csg:unread-sync', newValue: 'read-1' })))
  await act(async () => new Promise((resolve) => setTimeout(resolve, 350)))
  expect(fixture.calls).toHaveBeenCalledWith('getChannels')
  fixture.calls.mockClear()
  await act(async () => window.dispatchEvent(new Event('focus')))
  await act(async () => new Promise((resolve) => setTimeout(resolve, 350)))
  expect(fixture.calls).toHaveBeenCalledWith('getDirectConversations')
})

it('returns to the phone feed when jumping to new roots even while the old thread root stays pinned', async () => {
  window.matchMedia = vi.fn(() => ({ matches: false, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  const pin = { ...message(1), pinned_at: message(1).created_at }
  const feed = fixture.responses.getChannel as { pinned_messages: ChannelMessage[]; meta: { has_newer: boolean } }
  feed.pinned_messages = [pin]; feed.meta.has_newer = true
  fixture.responses.getMessageDestination = { message_id: 150, thread_root_id: 1, channel_id: 2, workspace_id: 1 }
  fixture.responses.getMessageThread = { root_message: pin, replies: [message(150, 1)], meta: { has_older: true, has_newer: true } }
  await open('/messages/2?message_id=150')
  fixture.responses.getChannel = { ...feed, messages: [message(1), message(201), message(202)], meta: { ...feed.meta, has_newer: false } }
  await act(async () => fixture.emit?.({ event: 'created', channel_id: 2, message: message(202) }))
  await act(async () => container.querySelector<HTMLButtonElement>('[aria-label="Jump to new messages"]')!.click())
  for (let i = 0; i < 5; i++) await act(async () => frames.splice(0).forEach((callback) => callback(0)))
  expect(container.querySelector('#message-202')).not.toBeNull()
  expect(container.querySelector('#message-150')).toBeNull()
})


function summaryFixtures() {
  const latest = message(900)
  const base = { id: 8, workspace_id: 1, cohort_id: 1, title: 'Other learner', users: [], unread_count: 3, last_read_at: latest.created_at, last_read_message_id: 899, muted: false, latest_message: latest }
  // Use the same ID to verify channel/DM freshness is namespaced.
  const channel = { ...base, name: 'Other channel', position: 1 }
  const general = (fixture.responses.getChannels as { channels: unknown[] }).channels[0]
  const server = { ...base, unread_count: 0, last_read_message_id: 800, latest_message: message(800), muted: true }
  fixture.responses.getChannels = { channels: [general, channel] }
  fixture.responses.getDirectConversations = { direct_conversations: [base] }
  return {
    base, channel,
    channels: { channels: [general, { ...channel, ...server }] },
    dms: { direct_conversations: [server] },
  }
}
function summaryRow(kind: 'channel' | 'dm') {
  // Conversation rows are links (L-2.8).
  return [...container.querySelectorAll('a')].find((row) => row.textContent?.includes(kind === 'channel' ? 'Other channel' : 'Other learner') && row.textContent?.includes('Message '))
}
async function signalRefresh() {
  await act(async () => window.dispatchEvent(new StorageEvent('storage', { key: 'csg:unread-sync' })))
  await act(async () => new Promise((resolve) => setTimeout(resolve, 350)))
}

it.each(['channel', 'dm'] as const)('replaces deleted latest 900/unread 3 with authoritative latest 800/unread 0 for a %s', async (kind) => {
  const data = summaryFixtures()
  await open('/messages/2')
  expect(summaryRow(kind)?.textContent).toContain('Message 900')
  fixture.responses.getChannels = data.channels
  fixture.responses.getDirectConversations = data.dms
  await signalRefresh()
  expect(summaryRow(kind)?.textContent).toContain('Message 800')
  expect(summaryRow(kind)?.textContent).not.toContain('Message 900')
  expect(summaryRow(kind)?.querySelector('[data-count-badge]')).toBeNull()
  expect(summaryRow(kind)?.querySelector('[aria-label="Muted"]')).not.toBeNull()
})

it.each(['channel', 'dm'] as const)('preserves concurrent %s Cable state, applies the unrelated conversation, then converges in one trailing refresh', async (kind) => {
  const data = summaryFixtures()
  await open('/messages/2')
  let finishChannels!: (value: unknown) => void
  let finishDms!: (value: unknown) => void
  fixture.responses.getChannels = new Promise((resolve) => { finishChannels = resolve })
  fixture.responses.getDirectConversations = new Promise((resolve) => { finishDms = resolve })
  fixture.calls.mockClear()
  await signalRefresh()
  // An entire burst remains local while the request is pending.
  for (let id = 901; id <= 910; id++) {
    const latest = { ...message(id), channel_id: kind === 'channel' ? 8 : null, direct_conversation_id: kind === 'dm' ? 8 : null }
    const summary = { ...(kind === 'channel' ? data.channel : data.base), unread_count: 4, latest_message: latest }
    await act(async () => fixture.emit?.({ event: 'created', channel_id: latest.channel_id, direct_conversation_id: latest.direct_conversation_id, message: latest, [kind === 'channel' ? 'channel' : 'direct_conversation']: summary }))
  }
  expect(summaryRow(kind)?.textContent).toContain('Message 910')
  await act(async () => { finishChannels(data.channels); finishDms(data.dms) })
  expect(summaryRow(kind)?.textContent).toContain('Message 910')
  const otherKind = kind === 'channel' ? 'dm' : 'channel'
  expect(summaryRow(otherKind)?.textContent).toContain('Message 800')
  expect(summaryRow(otherKind)?.querySelector('[aria-label="Muted"]')).not.toBeNull()
  fixture.responses.getChannels = data.channels
  fixture.responses.getDirectConversations = data.dms
  await act(async () => new Promise((resolve) => setTimeout(resolve, 350)))
  expect(summaryRow(kind)?.textContent).toContain('Message 800')
  expect(summaryRow(kind)?.textContent).not.toContain('Message 910')
  expect(fixture.calls.mock.calls.filter(([method]) => method === 'getChannels')).toHaveLength(2)
  expect(fixture.calls.mock.calls.filter(([method]) => method === 'getDirectConversations')).toHaveLength(2)
  await act(async () => new Promise((resolve) => setTimeout(resolve, 350)))
  expect(fixture.calls.mock.calls.filter(([method]) => method === 'getChannels')).toHaveLength(2)
}, 15000)

it('preserves the message anchor through StrictMode mount replay', async () => {
  fixture.responses.getMessageDestination = { message_id: 1, thread_root_id: 1, channel_id: 2, direct_conversation_id: null, workspace_id: 1 }
  ;(fixture.responses.getChannel as { messages: ChannelMessage[] }).messages.unshift(message(1))
  await open('/messages/2?message_id=1', undefined, true)
  expect(container.querySelector('#message-1')?.className).toContain('message-row-highlight')
  expect(container.textContent).not.toContain('Switching conversation')
  expect(anchorScroll).toHaveBeenCalledWith({ block: 'center', behavior: 'auto' })
})

it('keeps student and cohort filters on initial and refreshed full-message lists', async () => {
  await open('/messages/2?cohort_id=1&student_id=3')
  expect(fixture.calls).toHaveBeenCalledWith('getDirectConversations', { cohort_id: 1, student_id: 3 })
  fixture.calls.mockClear()
  await act(async () => window.dispatchEvent(new Event('focus')))
  await act(async () => new Promise(resolve => setTimeout(resolve, 350)))
  expect(fixture.calls).toHaveBeenCalledWith('getDirectConversations', { cohort_id: 1, student_id: 3 })
})
it('keeps unrelated realtime DMs out of the student-filtered full list', async () => {
  await open('/messages/2?cohort_id=1&student_id=3')
  const latest = { ...message(901), channel_id: null, direct_conversation_id: 8 }
  const summary = { ...summaryFixtures().base, latest_message: latest }
  await act(async () => fixture.emit?.({ event: 'created', direct_conversation_id: 8, message: latest, direct_conversation: summary }))
  expect(summaryRow('dm')).toBeUndefined()
})

it.each([true, false])('phone Back keeps workspace and origin only when the redesign is On (%s)', async (v2) => {
  fixture.v2 = v2
  fixture.staff = false
  ;(fixture.responses.getChannel as { channel: { workspace_name?: string } }).channel.workspace_name = 'Cohort'
  window.matchMedia = vi.fn(() => ({ matches: false, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  const router = createMemoryRouter([{ path: '/messages/:channelId', element: <Messages /> }, { path: '/messages', element: <p>Scoped inbox</p> }], { initialEntries: [{ pathname: '/messages/2', search: '?workspace_id=1', state: { returnTo: '/announcements?tab=inbox', returnLabel: 'Notifications' } }] })
  await act(async () => root.render(<RouterProvider router={router} />))
  const back = container.querySelector('button[aria-label="Back to conversations"]') as HTMLButtonElement
  expect(back).not.toBeNull()
  expect(container.querySelector('a[href="/materials?cohort_id=1"]')?.textContent ?? null).toBe(v2 ? 'Cohort' : null)
  await act(async () => back.click())
  expect(router.state.location.pathname + router.state.location.search).toBe(v2 ? '/messages?workspace_id=1' : '/messages')
  expect(router.state.location.state).toEqual(v2 ? { returnTo: '/announcements?tab=inbox', returnLabel: 'Notifications' } : null)
})

it.each(['return_to', 'from'])('phone Back preserves a query-only %s origin in the scoped inbox', async (key) => {
  fixture.v2 = true; fixture.staff = false
  window.matchMedia = vi.fn(() => ({ matches: false, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  const router = createMemoryRouter([{ path: '/messages/:channelId', element: <Messages /> }, { path: '/messages', element: <Messages /> }], { initialEntries: [`/messages/2?workspace_id=1&${key}=${encodeURIComponent('/announcements?tab=inbox')}`] })
  await act(async () => root.render(<RouterProvider router={router} />))
  await act(async () => (container.querySelector('button[aria-label="Back to conversations"]') as HTMLButtonElement).click())
  expect(router.state.location.pathname + router.state.location.search).toBe('/messages?workspace_id=1')
  expect(container.querySelector('a[href="/announcements?tab=inbox"]')?.textContent).toBe('Back to Notifications')
})
it.each(['/materials?cohort_id=1', 'https://evil.example', '//evil.example', 'javascript:alert(1)'])('list visibility follows validated from=%s', async (from) => {
  fixture.v2 = true; fixture.staff = false
  const router = createMemoryRouter([{ path: '/messages', element: <Messages /> }], { initialEntries: [`/messages?workspace_id=1&from=${encodeURIComponent(from)}`] })
  await act(async () => root.render(<RouterProvider router={router} />))
  expect(container.querySelector('aside[aria-label="Conversations"] > a')?.getAttribute('href') ?? null).toBe(from.startsWith('/materials') ? from : null)
})
it('desktop has one Notifications Back while the conversation list is visible', async () => {
  fixture.v2 = true; fixture.staff = false
  const router = createMemoryRouter([{ path: '/messages/:channelId', element: <Messages /> }], { initialEntries: ['/messages/2?workspace_id=1&return_to=%2Fannouncements%3Ftab%3Dinbox'] })
  await act(async () => root.render(<RouterProvider router={router} />))
  expect(container.querySelectorAll('a[href="/announcements?tab=inbox"]')).toHaveLength(1)
})

it('keeps learner Messages search interactive while the browser subscription lookup hangs', async () => {
  fixture.staff = false
  fixture.v2 = true
  vi.useFakeTimers({ toFake: ['requestAnimationFrame', 'cancelAnimationFrame', 'setTimeout', 'clearTimeout'] })
  const getSubscription = vi.fn(() => new Promise(() => {}))
  vi.stubGlobal('PushManager', vi.fn())
  vi.stubGlobal('Notification', Object.assign(vi.fn(), { permission: 'granted' }))
  Object.defineProperty(navigator, 'serviceWorker', {
    configurable: true,
    value: { ready: Promise.resolve({ pushManager: { getSubscription } }) },
  })
  try {
    await open('/messages/2', () => {
      expect(container.querySelector('#message-201')).not.toBeNull()
      expect(getSubscription).not.toHaveBeenCalled()
    })
    await act(async () => vi.advanceTimersByTimeAsync(50))
    expect(getSubscription).toHaveBeenCalledTimes(1)
    const search = container.querySelector<HTMLButtonElement>('button[aria-label="Search messages"]')!
    await act(async () => search.click())
    expect(container.querySelector('input[aria-label="Search messages"]')).not.toBeNull()
    await act(async () => vi.advanceTimersByTimeAsync(3000))
    expect([...container.querySelectorAll('[role="status"]')].some(
      (status) => status.textContent === 'Browser alert status couldn’t be checked.',
    )).toBe(true)
    const closeSearch = container.querySelector<HTMLButtonElement>('button[aria-label="Close message search"]')!
    await act(async () => closeSearch.click())
    expect(container.querySelector('input[aria-label="Search messages"]')).toBeNull()
    expect(getSubscription).toHaveBeenCalledTimes(1)
  } finally {
    Reflect.deleteProperty(navigator, 'serviceWorker')
    vi.unstubAllGlobals()
    vi.useRealTimers()
  }
})
