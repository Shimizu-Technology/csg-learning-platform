// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { Messages } from './Messages'

const state = vi.hoisted(() => ({ admin: false, type: 'community', requests: {} as Record<string, (...args: unknown[]) => unknown> }))
vi.mock('../../contexts/AuthContext', () => {
  const instructor = { id: 1, full_name: 'Teacher', email: 'teacher@example.com', role: 'instructor', is_staff: true, is_admin: false }
  const admin = { ...instructor, role: 'admin', is_admin: true }
  return { useAuthContext: () => ({ user: state.admin ? admin : instructor }) }
})
vi.mock('../../contexts/CohortContext', () => {
  const context = { loading: false, selectedCohortId: 1, setSelectedCohort: vi.fn() }
  return { useCohortContext: () => context }
})
vi.mock('../../contexts/ToastContext', () => {
  const toast = { error: vi.fn(), success: vi.fn() }
  return { useToast: () => toast }
})
vi.mock('../../lib/realtime', () => ({ subscribeToUserMessages: vi.fn(async () => Object.assign(vi.fn(), { perform: vi.fn() })), isMessageTypingEvent: () => false }))
vi.mock('../../lib/api', () => ({ api: new Proxy({}, { get: (_, key) => vi.fn(async (...args: unknown[]) => {
  // Deliberately stale can_manage=true: session role still controls community management.
  const workspace = { id: 1, cohort_id: state.type === 'cohort' ? 1 : null, name: 'Teaching workspace', workspace_type: state.type, member_count: 2, can_manage: true }
  const responses: Record<string, unknown> = {
    getWorkspaces: { workspaces: [{ ...workspace, id: 9, name: 'Other community', workspace_type: 'community' }, workspace] }, getChannels: { channels: [] },
    getDirectConversations: { direct_conversations: [] }, getWorkspace: { workspace: { ...workspace, members: [] } },
    getAvailableDirectUsers: { users: [] }, getUsers: { users: [] },
  }
  const request = state.requests[String(key)]
  return { data: await (request ? request(...args) : responses[String(key)] ?? null), error: null }
}) }) }))
;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true
let root: Root
let container: HTMLDivElement
beforeEach(() => {
  state.admin = false; state.type = 'community'; state.requests = {}
  container = document.createElement('div'); document.body.appendChild(container); root = createRoot(container)
  window.matchMedia = vi.fn(() => ({ matches: true, addEventListener: vi.fn(), removeEventListener: vi.fn() })) as unknown as typeof window.matchMedia
  window.requestAnimationFrame = vi.fn(() => 1); window.cancelAnimationFrame = vi.fn()
})
afterEach(async () => {
  await act(async () => root.unmount())
  document.querySelectorAll('[data-state="closing"]').forEach((ghost) => ghost.dispatchEvent(new Event('animationend', { bubbles: true })))
  container.remove(); window.localStorage.clear(); vi.restoreAllMocks()
})
const render = async (path = '/messages?workspace_id=1') => act(async () => root.render(
  <MemoryRouter initialEntries={[path]}>
    <Routes><Route path="/messages/:channelId?" element={<Messages />} /></Routes>
  </MemoryRouter>,
))
// Workspace and channel management live in the inbox's ⋯ menu (U-4.11).
const openInboxOptions = async () => act(async () => container.querySelector<HTMLButtonElement>('[aria-label="Inbox options"]')!.click())
const menuItem = (label: string) => Array.from(container.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).find((item) => item.textContent === label) || null

describe('workspace management authority', () => {
  it('hides community creation membership and channel controls for instructor members', async () => {
    await render()
    expect(container.textContent).toContain('Teaching workspace')
    await openInboxOptions()
    expect(menuItem('Refresh messages')).not.toBeNull()
    expect(menuItem('Create community')).toBeNull()
    expect(menuItem('Create group chat')).toBeNull()
    expect(menuItem('Manage members')).toBeNull()
  })
  it('keeps assigned cohort channel creation for instructors', async () => {
    state.type = 'cohort'
    await render()
    await openInboxOptions()
    expect(menuItem('Create community')).toBeNull()
    expect(menuItem('Create group chat')).not.toBeNull()
    await act(async () => menuItem('Create group chat')!.click())
    expect(document.querySelector('[role="dialog"]')?.textContent).toContain('Create group chat')
    const target = document.querySelector<HTMLSelectElement>('[role="dialog"] select')!
    expect([...target.options].map((option) => option.textContent)).toEqual(['Teaching workspace'])
    expect(target.value).toBe('1')
  })
  it('keeps community and membership management for admins', async () => {
    state.admin = true
    await render()
    await openInboxOptions()
    expect(menuItem('Create community')).not.toBeNull()
    expect(menuItem('Create group chat')).not.toBeNull()
    const manage = menuItem('Manage members')!
    expect(manage).not.toBeNull()
    await act(async () => manage.click())
    expect(document.querySelector('[role="dialog"]')?.textContent).toContain('Add member')
  })

  it.each([true, false])('selects the new community and adds a candidate from its members dialog (starts in cohort: %s)', async (startsInCohort) => {
    state.admin = true
    const cohort = { id: 1, cohort_id: 1, name: 'Teaching workspace', workspace_type: 'cohort', can_manage: false, members: [] }
    const admin = { id: 1, full_name: 'Teacher', email: 'teacher@example.com', role: 'admin', membership_role: 'manager', is_admin: true, is_staff: true }
    const candidate = { id: 7, full_name: 'Taylor Student', email: 'taylor@example.com', role: 'student' }
    const community = { id: 5, cohort_id: null, name: 'Alumni', workspace_type: 'community', can_manage: true, members: [admin] }
    const classChat = { id: 2, workspace_id: cohort.id, name: 'Class Chat', unread_count: 0 }
    const generalChat = { id: 6, workspace_id: community.id, name: 'General', unread_count: 0 }
    let created = false
    const getWorkspace = vi.fn((id) => ({ workspace: id === community.id ? community : cohort }))
    const getUsers = vi.fn(() => ({ users: [admin, candidate] }))
    const addWorkspaceMembers = vi.fn(() => ({ workspace: { ...community, members: [...community.members, candidate] } }))
    state.requests = {
      getWorkspaces: () => ({ workspaces: [...(startsInCohort ? [cohort] : []), ...(created ? [community] : [])] }),
      getChannels: () => ({ channels: [...(startsInCohort ? [classChat] : []), ...(created ? [generalChat] : [])] }),
      getChannel: (id) => ({ channel: id === generalChat.id ? generalChat : classChat, messages: [], pinned_messages: [] }),
      getWorkspace,
      getUsers,
      createWorkspace: () => { created = true; return { workspace: community } },
      addWorkspaceMembers,
    }
    await render('/messages')
    const initialWorkspace = startsInCohort ? cohort.name : 'Cohorts and communities'
    expect(container.querySelector(`nav[aria-label="${initialWorkspace} conversations"]`)).not.toBeNull()
    if (startsInCohort) expect(container.querySelector('[aria-current="page"]')?.textContent ?? '').toContain(classChat.name)

    await openInboxOptions()
    await act(async () => menuItem('Create community')!.click())
    const name = document.querySelector<HTMLInputElement>('input[placeholder="Community name"]')!
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(name, community.name)
      name.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => name.form!.querySelector<HTMLButtonElement>('button[type="submit"]')!.click())

    expect(container.querySelector('nav[aria-label="Alumni conversations"]')).not.toBeNull()
    expect(container.querySelector('[aria-current="page"]')?.textContent ?? '').toContain(generalChat.name)
    expect(getWorkspace).toHaveBeenCalledWith(community.id)
    expect(getUsers).toHaveBeenCalledTimes(1)
    const picker = document.querySelector<HTMLSelectElement>('[role="dialog"] select')!
    expect(picker.closest('[role="dialog"]')?.textContent).toContain('Alumni members')
    expect([...picker.options].map((option) => option.textContent)).toEqual(['Add a member', 'Taylor Student (taylor@example.com)'])

    await act(async () => {
      picker.value = String(candidate.id)
      picker.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await act(async () => picker.form!.querySelector<HTMLButtonElement>('button[type="submit"]')!.click())
    expect(addWorkspaceMembers).toHaveBeenCalledWith(community.id, [candidate.id])
    expect([...picker.options].map((option) => option.textContent)).toEqual(['Add a member'])
  })
})
