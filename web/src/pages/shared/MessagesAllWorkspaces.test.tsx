// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { Link, MemoryRouter, Route, Routes, useLocation, useNavigate } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { CohortProvider } from '../../contexts/CohortContext'
import { Messages } from './Messages'

/**
 * Usability tour, Dec 5 item 4: Messages opened from the nav (no cohort,
 * community or conversation in the URL) lists every workspace, so the unread
 * conversations the nav badge counts are in the inbox, each labeled with
 * where it belongs. Explicit links still open their own target.
 */
const fixture = vi.hoisted(() => ({
  responses: {} as Record<string, unknown>,
  staff: true,
  admin: false,
}))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => async () => false }))
vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => ({ user: fixture.staff
    ? { id: 1, full_name: 'QA Instructor', email: 'staff@example.com', role: fixture.admin ? 'admin' : 'instructor', is_staff: true, is_admin: fixture.admin }
    : { id: 3, full_name: 'Alex Rivera', email: 'alex@example.com', role: 'student', is_staff: false, is_admin: false } }),
}))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn(), error: vi.fn() }) }))
vi.mock('../../lib/realtime', () => ({ subscribeToUserMessages: vi.fn(async () => Object.assign(vi.fn(), { perform: vi.fn() })), isMessageTypingEvent: () => false }))
vi.mock('../../lib/api', () => ({ api: new Proxy({}, { get: (_, key) => async (...args: unknown[]) => {
  const response = fixture.responses[String(key)]
  return { data: typeof response === 'function' ? await response(...args) : response ?? null, error: null }
} }) }))
;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const staffUser = { id: 1, full_name: 'QA Instructor', role: 'instructor', is_staff: true, avatar_url: null }
const student = { id: 3, full_name: 'Alex Rivera', role: 'student', is_staff: false, avatar_url: null }
const at = (minute: number) => new Date(2026, 11, 5, 9, minute).toISOString()
const alumni = { id: 9, cohort_id: null, name: 'QA Alumni', workspace_type: 'community', member_count: 4 }
const program = { id: 1, cohort_id: 1, name: 'QA Program', workspace_type: 'cohort', member_count: 3 }
const night = { id: 4, cohort_id: 4, name: 'Night Class', workspace_type: 'cohort', member_count: 3 }
const alumniChat = { id: 20, workspace_id: 9, workspace_name: 'QA Alumni', workspace_type: 'community', cohort_id: null, name: 'Alumni Chat', description: 'Ongoing discussion', visibility: 'workspace', unread_count: 0, last_read_at: null, latest_message: null, muted: false, position: 0 }
const nightChat = { id: 40, workspace_id: 4, workspace_name: 'Night Class', workspace_type: 'cohort', cohort_id: 4, name: 'Night chat', visibility: 'cohort', unread_count: 0, last_read_at: null, latest_message: { id: 7, body: 'See you Tuesday', author_name: 'QA Instructor', author_id: 1, created_at: at(1) }, muted: false, position: 0 }
const unreadDm = { id: 5, workspace_id: 1, workspace_name: 'QA Program', workspace_type: 'cohort', cohort_id: 1, title: 'Alex Rivera', users: [staffUser, student], unread_count: 1, last_read_at: null, latest_message: { id: 11, body: 'Can you check my loop?', author_name: 'Alex Rivera', author_id: 3, created_at: at(30) }, muted: false }
const dmMessage = { id: 11, channel_id: null, direct_conversation_id: 5, parent_message_id: null, body: 'Can you check my loop?', created_at: at(30), updated_at: '', edited_at: null, deleted_at: null, pinned_at: null, pinned_by_id: null, mine: false, author: { ...student, email: 'alex@example.com' }, attachments: [], reactions: [], mention_user_ids: [] }

let root: Root
let container: HTMLDivElement

beforeEach(() => {
  fixture.staff = true
  fixture.admin = false
  fixture.responses = {
    getAccessibleCohorts: { cohorts: [program, night].map(({ id, name }) => ({ id, name, status: 'active' })) },
    getWorkspaces: { workspaces: [alumni, program, night] },
    getChannels: { channels: [alumniChat, nightChat] },
    getDirectConversations: { direct_conversations: [unreadDm] },
    getWorkspace: (id: number) => ({ workspace: { ...[alumni, program, night].find((item) => item.id === id), members: [] } }),
    getAvailableDirectUsers: { users: [] },
    getDirectConversation: { direct_conversation: unreadDm, messages: [dmMessage], pinned_messages: [] },
    getChannel: (id: number) => ({ channel: [alumniChat, nightChat].find((item) => item.id === id), messages: [], pinned_messages: [] }),
  }
  Object.defineProperty(window, 'innerWidth', { configurable: true, writable: true, value: 1280 })
  window.matchMedia = vi.fn(() => ({ matches: true, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  window.requestAnimationFrame = ((callback: FrameRequestCallback) => window.setTimeout(() => callback(performance.now()), 0)) as typeof window.requestAnimationFrame
  window.cancelAnimationFrame = ((id: number) => window.clearTimeout(id)) as typeof window.cancelAnimationFrame
  HTMLElement.prototype.scrollTo = vi.fn()
  HTMLElement.prototype.scrollIntoView = vi.fn()
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
})

afterEach(async () => {
  await act(async () => root.unmount())
  container.remove()
  window.localStorage.clear()
  vi.restoreAllMocks()
})

const tick = (ms = 20) => act(async () => { await new Promise((resolve) => setTimeout(resolve, ms)) })

function HistoryControls() {
  const location = useLocation()
  const navigate = useNavigate()
  return <>
    <Link to="/messages" data-testid="nav-messages">Messages nav</Link>
    <button data-testid="browser-back" onClick={() => navigate(-1)}>Browser Back</button>
    <button data-testid="browser-forward" onClick={() => navigate(1)}>Browser Forward</button>
    <output data-testid="messages-location">{location.pathname}{location.search}</output>
  </>
}

async function open(path: string) {
  await act(async () => root.render(
    <MemoryRouter initialEntries={[path]}>
      <HistoryControls />
      <CohortProvider>
        <Routes>
          <Route path="/messages" element={<Messages />} />
          <Route path="/messages/:channelId" element={<Messages />} />
          <Route path="/messages/dm/:dmId" element={<Messages />} />
        </Routes>
      </CohortProvider>
    </MemoryRouter>,
  ))
  await vi.waitFor(() => expect(container.querySelector('[data-testid="inbox-header"]')).not.toBeNull(), { timeout: 3000 })
  await tick()
}

const switcher = () => container.querySelector<HTMLButtonElement>('[aria-label^="Switch cohort or community"]')
const list = () => container.querySelector('aside[aria-label="Conversations"] nav')!
const rows = () => Array.from(list().querySelectorAll<HTMLAnchorElement>('a'))
const rowFor = (title: string) => rows().find((row) => row.textContent?.includes(title))
const contextOf = (title: string) => rowFor(title)?.querySelector('[data-conversation-context]')?.textContent ?? null
const click = (element: Element | null | undefined) => act(async () => {
  element!.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, button: 0 }))
})
const historyControl = (name: string) => container.querySelector(`[data-testid="${name}"]`)
const locationPath = () => historyControl('messages-location')?.textContent
const workspaceOption = (name: string) => [...document.querySelectorAll('[role="dialog"] button')]
  .find((button) => button.textContent?.includes(name))
const chooseWorkspace = async (name: string) => {
  await click(switcher())
  await click(workspaceOption(name))
  await tick()
}
const pill = (label: string) => Array.from(container.querySelectorAll<HTMLButtonElement>('[aria-label="Filter conversations"] button')).find((button) => button.textContent?.startsWith(label))

describe('Messages with no cohort or conversation in the URL', () => {
  it('lists every workspace with each conversation labeled, and opens the unread one the badge counts', async () => {
    await open('/messages')
    expect(switcher()?.getAttribute('aria-label')).toBe('Switch cohort or community: All conversations, 1 unread')
    expect(list().getAttribute('aria-label')).toBe('All conversations')
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/dm/5', '/messages/40', '/messages/20'])
    expect(contextOf('Alex Rivera')).toBe('QA Program')
    expect(contextOf('Night chat')).toBe('Night Class')
    expect(contextOf('Alumni Chat')).toBe('QA Alumni')
    expect(rowFor('Alex Rivera')?.getAttribute('aria-current')).toBe('page')
    expect(rowFor('Alex Rivera')?.getAttribute('aria-label')).toBe('Alex Rivera, QA Program, 1 unread')
    // The Unread filter agrees with the nav badge: the one unread DM, from another cohort.
    expect(pill('Unread')?.textContent).toBe('Unread1')
    await click(pill('Unread'))
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/dm/5'])
  })

  it('keeps the whole list when a conversation from another workspace opens', async () => {
    await open('/messages')
    await click(rowFor('Alumni Chat'))
    await tick()
    expect(rowFor('Alumni Chat')?.getAttribute('aria-current')).toBe('page')
    expect(rows()).toHaveLength(3)
    expect(list().getAttribute('aria-label')).toBe('All conversations')
  })

  it('preserves the inbox scope when the real CohortProvider syncs the open conversation', async () => {
    await open('/messages')
    await click(rowFor('Night chat'))
    await tick()
    expect(locationPath()).toBe('/messages/40?cohort_id=4')
    expect(rowFor('Night chat')?.getAttribute('aria-current')).toBe('page')
    expect(rows()).toHaveLength(3)
    expect(list().getAttribute('aria-label')).toBe('All conversations')

    await chooseWorkspace('QA Program')
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/dm/5'])
    await click(historyControl('browser-back'))
    await tick()
    expect(locationPath()).toBe('/messages/40?cohort_id=4')
    expect(rowFor('Night chat')?.getAttribute('aria-current')).toBe('page')
    expect(list().getAttribute('aria-label')).toBe('All conversations')
  })

  it('restores the list scope on browser Back and Forward, including an empty workspace', async () => {
    fixture.responses.getWorkspaces = { workspaces: [alumni, program, night, { ...alumni, id: 12, name: 'Empty community' }] }
    await open('/messages')
    await chooseWorkspace('QA Alumni')
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/20'])
    await click(historyControl('browser-back'))
    await tick()
    expect(list().getAttribute('aria-label')).toBe('All conversations')
    expect(rows()).toHaveLength(3)

    await chooseWorkspace('Empty community')
    expect(list().getAttribute('aria-label')).toBe('Empty community conversations')
    expect(list().textContent).toContain('No conversations yet.')
    await click(historyControl('browser-back'))
    await tick()
    expect(list().getAttribute('aria-label')).toBe('All conversations')
    await click(historyControl('browser-forward'))
    await tick()
    expect(list().getAttribute('aria-label')).toBe('Empty community conversations')
    expect(rows()).toHaveLength(0)
  })

  it('keeps All conversations when returning to the list with phone Back', async () => {
    window.innerWidth = 390
    window.matchMedia = vi.fn(() => ({ matches: false, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
    await open('/messages')
    await click(rowFor('Night chat'))
    await tick()
    await click(container.querySelector('[aria-label="Back to conversations"]'))
    await tick()
    expect(locationPath()).toBe('/messages')
    expect(list().getAttribute('aria-label')).toBe('All conversations')
    expect(rows()).toHaveLength(3)
  })

  it('narrows to one workspace from the switcher and returns to all of them', async () => {
    await open('/messages')
    await click(switcher())
    const dialog = document.querySelector('[role="dialog"]')!
    const option = (name: string) => Array.from(dialog.querySelectorAll('button')).find((button) => button.textContent?.includes(name))
    expect(option('All conversations')?.getAttribute('aria-current')).toBe('true')
    await click(option('QA Alumni'))
    await tick()
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/20'])
    expect(contextOf('Alumni Chat')).toBeNull()
    await click(switcher())
    await click(Array.from(document.querySelector('[role="dialog"]')!.querySelectorAll('button')).find((button) => button.textContent?.includes('All conversations')))
    await tick()
    expect(rows()).toHaveLength(3)
  })

  it('shows the whole labeled list on a phone', async () => {
    window.innerWidth = 390
    window.matchMedia = vi.fn(() => ({ matches: false, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
    await open('/messages')
    expect(rows()).toHaveLength(3)
    expect(contextOf('Alex Rivera')).toBe('QA Program')
    expect(switcher()?.textContent).toContain('All chats')
    expect(switcher()?.getAttribute('aria-label')).toContain('All conversations')
  })

  it('keeps a single-workspace learner on their own inbox without labels', async () => {
    fixture.staff = false
    fixture.responses.getWorkspaces = { workspaces: [program] }
    fixture.responses.getChannels = { channels: [] }
    await open('/messages')
    expect(switcher()).toBeNull()
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/dm/5'])
    expect(contextOf('Alex Rivera')).toBeNull()
  })
})

describe('explicit Messages links', () => {
  it('opens a requested workspace on its own', async () => {
    await open('/messages?workspace_id=9')
    expect(switcher()?.getAttribute('aria-label')).toBe('Switch cohort or community: QA Alumni, 1 unread')
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/20'])
  })

  it('opens a cohort link on that cohort', async () => {
    await open('/messages?cohort_id=4')
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/40'])
  })

  it('opens a conversation link on that conversation in its own workspace', async () => {
    await open('/messages/40')
    expect(rowFor('Night chat')?.getAttribute('aria-current')).toBe('page')
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/40'])
  })

  it('reopens all conversations when Messages nav is clicked from a scoped or deep-linked route', async () => {
    await open('/messages/40')
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/40'])
    await click(container.querySelector('[data-testid="nav-messages"]'))
    await tick()
    expect(list().getAttribute('aria-label')).toBe('All conversations')
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/dm/5', '/messages/40', '/messages/20'])
    expect(rowFor('Alex Rivera')?.getAttribute('aria-current')).toBe('page')
  })

  it('ignores a scoped refresh that finishes after switching to All conversations', async () => {
    await open('/messages?workspace_id=1')
    let finishRefresh!: (result: unknown) => void
    const stale = new Promise((resolve) => { finishRefresh = resolve })
    const snapshot = fixture.responses.getWorkspaces
    fixture.responses.getWorkspaces = vi.fn()
      .mockReturnValueOnce(stale)
      .mockResolvedValue(snapshot)
    await click(container.querySelector('[aria-label="Inbox options"]'))
    await click([...document.querySelectorAll('[role="menuitem"]')].find((item) => item.textContent?.includes('Refresh messages')))
    expect(fixture.responses.getWorkspaces).toHaveBeenCalledTimes(1)
    await chooseWorkspace('All conversations')
    expect(list().getAttribute('aria-label')).toBe('All conversations')
    await act(async () => finishRefresh({ workspaces: [program] }))
    expect(list().getAttribute('aria-label')).toBe('All conversations')
    expect(rows()).toHaveLength(3)
  })

  it('clears workspace and cohort query scope when switching to All conversations from a scoped URL', async () => {
    await open('/messages?workspace_id=9')
    expect(rows().map((row) => row.getAttribute('href'))).toEqual(['/messages/20'])
    await click(switcher())
    await click(Array.from(document.querySelector('[role="dialog"]')!.querySelectorAll('button')).find((button) => button.textContent?.includes('All conversations')))
    await tick()
    expect(list().getAttribute('aria-label')).toBe('All conversations')
    expect(rows()).toHaveLength(3)
    // Refreshing messages must stay in All conversations instead of snapping back to ?workspace_id=9.
    await click(container.querySelector('button[aria-label="Inbox options"]'))
    await click(Array.from(document.querySelectorAll('[role="menuitem"]')).find((item) => item.textContent?.includes('Refresh messages')))
    await tick()
    expect(list().getAttribute('aria-label')).toBe('All conversations')
    expect(rows()).toHaveLength(3)
  })

  it('opens the unmuted unread conversation the badge counts ahead of a newer muted unread channel', async () => {
    const mutedNewerChannel = {
      ...alumniChat,
      muted: true,
      unread_count: 4,
      latest_message: { id: 99, body: 'Noisy alumni ping', author_name: 'Someone', author_id: 9, created_at: at(45) },
    }
    fixture.responses.getChannels = { channels: [mutedNewerChannel, nightChat] }
    await open('/messages')
    expect(switcher()?.getAttribute('aria-label')).toBe('Switch cohort or community: All conversations, 1 unread')
    expect(rowFor('Alex Rivera')?.getAttribute('aria-current')).toBe('page')
  })
})

describe('New DM and Manage members targeting in All chats vs single workspace', () => {
  it('asks which workspace first for New DM in All chats and targets the chosen workspace', async () => {
    const nightStudent = { id: 8, full_name: 'Sam Night', email: 'sam@example.com', role: 'student', is_staff: false, avatar_url: null }
    const getAvailableDirectUsers = vi.fn((workspaceId: number) => ({
      users: workspaceId === night.id ? [nightStudent] : [student],
    }))
    const createDirectConversation = vi.fn(({ workspace_id }: { workspace_id: number; user_ids: number[] }) => ({
      direct_conversation: { ...unreadDm, id: 88, workspace_id, workspace_name: 'Night Class', cohort_id: 4, title: 'Sam Night', users: [staffUser, nightStudent], unread_count: 0 },
    }))
    fixture.responses.getAvailableDirectUsers = getAvailableDirectUsers
    fixture.responses.createDirectConversation = createDirectConversation

    await open('/messages')
    // Active conversation on the right is in QA Program (id 1), not Night Class (id 4).
    expect(rowFor('Alex Rivera')?.getAttribute('aria-current')).toBe('page')
    expect(getAvailableDirectUsers).not.toHaveBeenCalled()

    await click(container.querySelector('[aria-label="New direct message"]'))
    const dialog = document.querySelector('[role="dialog"]')!
    expect(dialog.textContent).toContain('Choose a cohort or community first.')
    expect(dialog.querySelector('[aria-label="Choose a cohort or community"]')).not.toBeNull()
    expect(getAvailableDirectUsers).not.toHaveBeenCalled()

    const nightChoice = Array.from(dialog.querySelectorAll('button')).find((button) => button.textContent?.includes('Night Class'))
    await click(nightChoice)
    await tick()

    expect(getAvailableDirectUsers).toHaveBeenCalledWith(night.id)
    expect(dialog.textContent).toContain('In Night Class')
    expect(dialog.textContent).toContain('Sam Night')
    // The chosen option unmounts, so focus moves to Change, which names the workspace.
    const changeButton = dialog.querySelector('[aria-label="Change cohort or community (currently Night Class)"]')
    expect(document.activeElement).toBe(changeButton)

    // Change returns to the workspace chooser, with focus on its first option.
    await click(changeButton)
    expect(dialog.textContent).toContain('Choose a cohort or community first.')
    expect(document.activeElement).toBe(dialog.querySelector('[aria-label="Choose a cohort or community"] button'))

    // Choose Night Class again and start the DM.
    await click(Array.from(dialog.querySelectorAll('button')).find((button) => button.textContent?.includes('Night Class')))
    await tick()
    const checkbox = dialog.querySelector<HTMLInputElement>('input[type="checkbox"]')!
    await click(checkbox)
    await click(dialog.querySelector('button[type="submit"]'))
    await tick()

    expect(createDirectConversation).toHaveBeenCalledWith({ workspace_id: night.id, user_ids: [nightStudent.id] })
  })

  it('skips the workspace chooser for New DM in single-workspace mode', async () => {
    fixture.staff = false
    fixture.responses.getWorkspaces = { workspaces: [program] }
    fixture.responses.getChannels = { channels: [] }
    fixture.responses.getAvailableDirectUsers = vi.fn(() => ({ users: [staffUser] }))

    await open('/messages')
    await click(container.querySelector('[aria-label="New direct message"]'))
    await tick()

    const dialog = document.querySelector('[role="dialog"]')!
    expect(dialog.textContent).not.toContain('Choose a cohort or community first.')
    expect(dialog.textContent).toContain('QA Instructor')
  })

  it('names a single manageable community for Manage members in All chats and targets it even when viewing a cohort chat', async () => {
    fixture.admin = true
    const manageableAlumni = { ...alumni, can_manage: true }
    const candidate = { id: 9, full_name: 'Jordan Alumni', email: 'jordan@example.com', role: 'student', is_staff: false, is_admin: false, avatar_url: null }
    const addWorkspaceMembers = vi.fn(() => ({
      workspace: { ...manageableAlumni, member_count: 5, members: [candidate] },
    }))
    fixture.responses.getWorkspaces = { workspaces: [manageableAlumni, { ...program, can_manage: false }, { ...night, can_manage: false }] }
    fixture.responses.getWorkspace = vi.fn((id: number) => ({
      workspace: id === manageableAlumni.id
        ? { ...manageableAlumni, members: [] }
        : { ...program, can_manage: false, members: [] },
    }))
    fixture.responses.getUsers = vi.fn(() => ({ users: [candidate] }))
    fixture.responses.addWorkspaceMembers = addWorkspaceMembers

    await open('/messages')
    // Active conversation is Alex Rivera in QA Program (a cohort), not QA Alumni.
    await click(container.querySelector('[aria-label="Inbox options"]'))
    const manageItem = Array.from(document.querySelectorAll('[role="menuitem"]')).find((item) => item.textContent === 'Manage QA Alumni members')
    expect(manageItem).not.toBeUndefined()

    await click(manageItem)
    await tick()

    const dialog = document.querySelector('[role="dialog"]')!
    expect(dialog.textContent).toContain('QA Alumni members')
    const select = dialog.querySelector<HTMLSelectElement>('select[aria-label="Add a member to QA Alumni"]')!
    expect(select).not.toBeNull()
    await act(async () => {
      select.value = String(candidate.id)
      select.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await click(dialog.querySelector('button[type="submit"]'))
    await tick()

    expect(addWorkspaceMembers).toHaveBeenCalledWith(manageableAlumni.id, [candidate.id])
  })

  it('asks which community to manage when multiple manageable communities exist in All chats', async () => {
    fixture.admin = true
    const manageableAlumni = { ...alumni, can_manage: true }
    const staffLounge = { id: 15, cohort_id: null, name: 'Staff Lounge', workspace_type: 'community', member_count: 2, can_manage: true }
    fixture.responses.getWorkspaces = { workspaces: [manageableAlumni, staffLounge, { ...program, can_manage: false }] }
    fixture.responses.getWorkspace = vi.fn((id: number) => ({
      workspace: id === staffLounge.id
        ? { ...staffLounge, members: [] }
        : id === manageableAlumni.id
          ? { ...manageableAlumni, members: [] }
          : { ...program, can_manage: false, members: [] },
    }))
    fixture.responses.getUsers = vi.fn(() => ({ users: [] }))

    await open('/messages')
    await click(container.querySelector('[aria-label="Inbox options"]'))
    const manageItem = Array.from(document.querySelectorAll('[role="menuitem"]')).find((item) => item.textContent === 'Manage community members')
    expect(manageItem).not.toBeUndefined()

    await click(manageItem)
    const dialog = document.querySelector('[role="dialog"]')!
    expect(dialog.textContent).toContain('Choose a community to view or update its members.')
    expect(dialog.querySelector('[aria-label="Choose a community"]')).not.toBeNull()

    await click(Array.from(dialog.querySelectorAll('button')).find((button) => button.textContent?.includes('Staff Lounge')))
    await tick()

    expect(dialog.textContent).toContain('Staff Lounge members')
    expect(document.activeElement).toBe(dialog.querySelector('[aria-label="Change community (currently Staff Lounge)"]'))
  })

  it('shows the retry banner when reloading Manage members fails even if cached members are shown', async () => {
    fixture.admin = true
    const manageableAlumni = { ...alumni, can_manage: true }
    const existingMember = { id: 9, full_name: 'Jordan Alumni', email: 'jordan@example.com', role: 'student', membership_role: 'member', is_staff: false, is_admin: false, avatar_url: null }
    const refreshedMember = { id: 10, full_name: 'Casey Fresh', email: 'casey@example.com', role: 'student', membership_role: 'member', is_staff: false, is_admin: false, avatar_url: null }
    let alumniFetches = 0
    fixture.responses.getWorkspaces = { workspaces: [manageableAlumni, { ...program, can_manage: false }] }
    fixture.responses.getWorkspace = vi.fn((id: number) => {
      if (id !== manageableAlumni.id) return { workspace: { ...program, can_manage: false, members: [] } }
      alumniFetches += 1
      if (alumniFetches === 1) return { workspace: { ...manageableAlumni, members: [existingMember] } }
      if (alumniFetches === 2) return null
      return { workspace: { ...manageableAlumni, members: [existingMember, refreshedMember] } }
    })
    fixture.responses.getUsers = vi.fn(() => ({ users: [] }))

    await open('/messages')

    // First open loads and caches QA Alumni members.
    await click(container.querySelector('[aria-label="Inbox options"]'))
    await click(Array.from(document.querySelectorAll('[role="menuitem"]')).find((item) => item.textContent === 'Manage QA Alumni members'))
    await tick()
    let dialog = document.querySelector('[role="dialog"]')!
    expect(dialog.textContent).toContain('Jordan Alumni')
    expect(dialog.querySelector('[role="alert"]')).toBeNull()

    // Close and reopen when the reload fails.
    await click(dialog.querySelector('[aria-label="Close QA Alumni members"]'))
    await tick()
    await click(container.querySelector('[aria-label="Inbox options"]'))
    await click(Array.from(document.querySelectorAll('[role="menuitem"]')).find((item) => item.textContent === 'Manage QA Alumni members'))
    await tick()

    dialog = document.querySelector('[role="dialog"]')!
    expect(dialog.textContent).toContain('Jordan Alumni')
    const alert = dialog.querySelector('[role="alert"]')
    expect(alert).not.toBeNull()
    expect(alert?.textContent).toContain('Couldn’t refresh members')
    const retryButton = Array.from(dialog.querySelectorAll('button')).find((button) => button.textContent?.includes('Try again'))
    expect(retryButton).not.toBeUndefined()

    // Clicking Try again reloads and clears the error banner.
    await click(retryButton)
    await tick()
    expect(dialog.querySelector('[role="alert"]')).toBeNull()
    expect(dialog.textContent).toContain('Casey Fresh')
  })
})
