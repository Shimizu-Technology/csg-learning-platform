// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { StudentExperienceProvider } from '../../../lib/studentExperience'
import { ConversationList } from './ConversationList'

vi.mock('../../../contexts/CohortContext', () => ({
  useCohortContext: () => ({ selectedCohortId: 1 }),
}))

describe('ConversationList filter chips Off/v2 parity', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(() => {
    act(() => root.unmount())
    container.remove()
  })

  function renderList(v2: boolean) {
    const recent = [
      {
        type: 'dm' as const,
        sortAt: '2026-11-29T10:00:00Z',
        summary: {
          id: 5,
          workspace_id: 1,
          workspace_name: 'Cohort 3',
          workspace_type: 'cohort' as const,
          cohort_id: 1,
          title: 'Alex Rivera',
          users: [
            { id: 3, full_name: 'Student', role: 'student', is_staff: false, avatar_url: null },
            { id: 1, full_name: 'Alex Rivera', role: 'instructor', is_staff: true, avatar_url: null },
          ],
          unread_count: 1,
          last_read_at: null,
          latest_message: null,
          muted: false,
        },
      },
      {
        type: 'channel' as const,
        sortAt: '2026-11-29T09:00:00Z',
        summary: {
          id: 2,
          workspace_id: 1,
          cohort_id: 1,
          name: 'Class chat',
          visibility: 'cohort' as const,
          unread_count: 0,
          last_read_at: null,
          latest_message: null,
          muted: false,
        },
      },
    ]

    const workspace = {
      id: 1,
      cohort_id: 1,
      cohort_name: 'Cohort 3',
      name: 'Cohort 3',
      slug: 'cohort-3',
      workspace_type: 'cohort' as const,
      status: 'active' as const,
      description: null,
      member_count: 2,
      can_manage: false,
      created_at: '2026-11-01T00:00:00Z',
      updated_at: '2026-11-01T00:00:00Z',
    }

    act(() => {
      root.render(
        <StudentExperienceProvider v2={v2}>
          <MemoryRouter initialEntries={['/messages']}>
            <ConversationList
              directory={{
                currentUserId: 3,
                isAdmin: false,
                workspaces: [workspace],
                workspaceDetail: null,
                selectedWorkspaceId: 1,
                showingAllWorkspaces: false,
                setShowChannelForm: vi.fn(),
                setShowDmForm: vi.fn(),
                setShowWorkspaceForm: vi.fn(),
                setShowWorkspaceSwitcher: vi.fn(),
                setShowWorkspaceMembers: vi.fn(),
                setWorkspaceError: vi.fn(),
                setChannelError: vi.fn(),
                setChannelForm: vi.fn(),
                recent: recent as never,
                selectedWorkspace: workspace,
                canManageChannels: false,
                totalWorkspaceUnreadCount: 1,
                loadLists: vi.fn(async () => ({ workspaces: [], channels: [], directConversations: [] })),
              }}
              conversation={{
                selectedTarget: null,
                sidebarCollapsed: false,
                setSidebarCollapsed: vi.fn(),
                isDesktop: false,
                selectTarget: vi.fn(),
                conversationView: 'messages',
                activeThreadRoot: null,
              }}
              search={{
                showInboxSearch: false,
                setShowInboxSearch: vi.fn(),
                searchQuery: '',
                setSearchQuery: vi.fn(),
                searchResults: [],
                clearSearchResults: vi.fn(),
                searchStatus: 'idle',
              } as never}
              alerts={{
                pushEnabled: false,
                pushMessage: '',
                handleTogglePush: vi.fn(async () => {}),
              } as never}
              onlineUserIds={new Set()}
              filter="all"
              setFilter={vi.fn()}
              filteredRecent={recent as never}
              showListPane
            />
          </MemoryRouter>
        </StudentExperienceProvider>,
      )
    })
  }

  it('keeps filter chip markup byte-identical to main when student_experience_v2 is Off', () => {
    renderList(false)
    const buttons = Array.from(container.querySelectorAll<HTMLButtonElement>('[aria-label="Filter conversations"] button'))
    expect(buttons.map((button) => button.querySelector('span')?.textContent)).toEqual(['All', 'Unread', 'Direct', 'Group chats'])
    expect(buttons[0].className).toBe(
      'pressable inline-flex min-h-11 shrink-0 items-center gap-1.5 rounded-full px-3 text-xs font-semibold transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-focus sm:min-h-8 sm:px-2.5 bg-primary-soft text-primary-ink ring-1 ring-inset ring-primary-soft-line',
    )
    expect(buttons[1].className).toBe(
      'pressable inline-flex min-h-11 shrink-0 items-center gap-1.5 rounded-full px-3 text-xs font-semibold transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-focus sm:min-h-8 sm:px-2.5 text-ink-muted hover:bg-surface-sunken hover:text-ink',
    )
  })

  it('adds 44px min-w-11 centering to mobile filter chips when student_experience_v2 is On', () => {
    renderList(true)
    const allChip = container.querySelector<HTMLButtonElement>('[aria-label="Filter conversations"] button')!
    expect(allChip.className).toContain('min-h-11 min-w-11 shrink-0 items-center justify-center')
    expect(allChip.className).toContain('sm:min-h-8 sm:min-w-0 sm:px-2.5')
  })
})
