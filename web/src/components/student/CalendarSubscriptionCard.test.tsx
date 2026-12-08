// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ConfirmProvider } from '../../contexts/ConfirmContext'
import { CalendarSubscriptionCard } from './CalendarSubscriptionCard'

const mockApi = vi.hoisted(() => ({
  getCalendarSubscription: vi.fn(),
  issueCalendarSubscription: vi.fn(),
  rotateCalendarSubscription: vi.fn(),
  revokeCalendarSubscription: vi.fn(),
}))

const mockAuth = vi.hoisted(() => ({
  user: { id: 42, role: 'student', full_name: 'Maya Example' } as { id: number; role: string; full_name: string } | null,
  schoolSlug: 'harbor-academy' as string | null,
  schools: [
    { slug: 'harbor-academy', name: 'Harbor Academy' },
    { slug: 'cedar-school', name: 'Cedar School' },
  ],
  schoolFeatures: { calendar_subscriptions: true } as Record<string, boolean>,
}))

const mockConfirm = vi.hoisted(() => vi.fn())

vi.mock('../../lib/api', () => ({ api: mockApi }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => mockAuth }))
vi.mock('../../contexts/ConfirmContext', async () => {
  const actual = await vi.importActual<typeof import('../../contexts/ConfirmContext')>('../../contexts/ConfirmContext')
  return {
    ...actual,
    useConfirm: () => {
      try {
        return actual.useConfirm()
      } catch {
        return mockConfirm
      }
    },
  }
})
vi.mock('../../lib/schoolBrand', () => ({
  useSchoolBrand: () => ({ schoolName: 'Fallback School' }),
}))

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>

async function flush() {
  await act(async () => {
    await Promise.resolve()
    await Promise.resolve()
  })
}

function dispatchPageTransition(type: 'pagehide' | 'pageshow', persisted: boolean) {
  const event = new Event(type)
  Object.defineProperty(event, 'persisted', { value: persisted })
  window.dispatchEvent(event)
}

function findButton(label: string, container: ParentNode = host) {
  return Array.from(container.querySelectorAll('button')).find((btn) =>
    btn.textContent?.includes(label),
  ) as HTMLButtonElement | undefined
}

beforeEach(() => {
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
  localStorage.clear()
  sessionStorage.clear()
  mockAuth.user = { id: 42, role: 'student', full_name: 'Maya Example' }
  mockAuth.schoolSlug = 'harbor-academy'
  mockAuth.schoolFeatures = { calendar_subscriptions: true }
  mockConfirm.mockReset().mockResolvedValue(true)
  mockApi.getCalendarSubscription.mockReset()
  mockApi.issueCalendarSubscription.mockReset()
  mockApi.rotateCalendarSubscription.mockReset()
  mockApi.revokeCalendarSubscription.mockReset()
})

afterEach(() => {
  act(() => root.unmount())
  host.remove()
  vi.restoreAllMocks()
})

describe('CalendarSubscriptionCard', () => {
  it('stays hidden while the school switch is off and no link is paused, and skips staff on the learner card', async () => {
    mockAuth.schoolFeatures = {}
    mockApi.getCalendarSubscription.mockResolvedValue({
      data: { available: false, active: false, generation: null },
      error: null,
      status: 200,
    })
    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()
    expect(host.textContent).toBe('')
    expect(mockApi.getCalendarSubscription).toHaveBeenCalledTimes(1)

    mockApi.getCalendarSubscription.mockReset().mockResolvedValue({ data: null, error: 'Server error', status: 500 })
    act(() => root.unmount())
    root = createRoot(host)
    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()
    expect(host.textContent).toBe('')

    mockApi.getCalendarSubscription.mockReset()
    mockAuth.schoolFeatures = { calendar_subscriptions: true }
    mockAuth.user = { id: 42, role: 'instructor', full_name: 'Staff Example' }
    await act(async () => root.render(<CalendarSubscriptionCard />))
    expect(host.textContent).toBe('')
    expect(mockApi.getCalendarSubscription).not.toHaveBeenCalled()
  })

  it('shows a paused link with only Revoke while the school switch is off', async () => {
    mockAuth.schoolFeatures = {}
    mockApi.getCalendarSubscription.mockResolvedValue({
      data: { available: false, active: true, paused: true, generation: 'paused-gen' },
      error: null,
      status: 200,
    })
    mockApi.revokeCalendarSubscription.mockResolvedValue({
      data: { available: false, active: false, generation: null },
      error: null,
      status: 200,
    })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    expect(host.textContent).toContain('Private calendar')
    expect(host.textContent).toContain('Paused')
    expect(host.textContent).toContain('Private calendars are paused for Harbor Academy')
    expect(host.textContent).toContain('may start working again')
    expect(host.textContent).toContain('This calendar link is paused. You can revoke it so it stays off.')
    expect(host.textContent).not.toContain('Subscribe in an external calendar app')
    expect(findButton('Subscribe')).toBeUndefined()
    expect(findButton('Replace link')).toBeUndefined()
    expect(host.querySelector('input[readonly]')).toBeNull()

    await act(async () => {
      findButton('Revoke link')!.click()
    })
    await flush()

    expect(mockConfirm).toHaveBeenCalledWith(
      expect.objectContaining({
        title: 'Revoke calendar link?',
        description: expect.stringContaining('even if calendars are turned back on'),
        tone: 'danger',
      }),
    )
    expect(mockApi.revokeCalendarSubscription).toHaveBeenCalledWith('paused-gen', expect.any(AbortSignal), undefined)
    expect(mockApi.issueCalendarSubscription).not.toHaveBeenCalled()
    expect(mockApi.rotateCalendarSubscription).not.toHaveBeenCalled()
    expect(host.textContent).toContain('Calendar link revoked.')
    expect(host.textContent).toContain('You can subscribe again when they’re turned back on.')
    expect(host.textContent).not.toContain('Paused')
    expect(findButton('Revoke link')).toBeUndefined()
    expect(findButton('Subscribe')).toBeUndefined()
  })

  it('trusts a live server status over a stale switched-off session flag', async () => {
    mockAuth.schoolFeatures = { calendar_subscriptions: false }
    mockApi.getCalendarSubscription.mockResolvedValue({
      data: { available: true, active: true, generation: 'live-gen' },
      error: null,
      status: 200,
    })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    expect(host.textContent).toContain('Private calendar')
    expect(host.textContent).toContain('Active')
    expect(host.textContent).toContain('Subscribe in an external calendar app')
    expect(findButton('Replace link')).toBeTruthy()
    expect(findButton('Revoke link')).toBeTruthy()
  })

  it('keeps the conflict message visible when a refreshed paused link is no longer paused', async () => {
    mockAuth.schoolFeatures = {}
    mockApi.getCalendarSubscription
      .mockResolvedValueOnce({
        data: { available: false, active: true, paused: true, generation: 'paused-gen' },
        error: null,
        status: 200,
      })
      .mockResolvedValueOnce({
        data: { available: false, active: false, generation: null },
        error: null,
        status: 200,
      })
    mockApi.revokeCalendarSubscription.mockResolvedValue({ data: null, error: 'Conflict', status: 409 })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()
    await act(async () => {
      findButton('Revoke link')!.click()
    })
    await flush()

    expect(mockApi.getCalendarSubscription).toHaveBeenCalledTimes(2)
    expect(host.textContent).toContain('Your calendar link changed in another session.')
    expect(host.textContent).not.toContain('Paused')
    expect(findButton('Revoke link')).toBeUndefined()
  })

  it('shows a paused teaching link to staff with only Revoke', async () => {
    mockAuth.schoolFeatures = {}
    mockAuth.user = { id: 42, role: 'instructor', full_name: 'Staff Example' }
    mockApi.getCalendarSubscription.mockResolvedValue({
      data: { available: false, active: true, paused: true, generation: 'staff-paused' },
      error: null,
      status: 200,
    })
    mockApi.revokeCalendarSubscription.mockResolvedValue({
      data: { available: false, active: false, generation: null },
      error: null,
      status: 200,
    })

    await act(async () => root.render(<CalendarSubscriptionCard cohort={{ id: 7, name: 'Cohort 7' }} />))
    await flush()

    expect(mockApi.getCalendarSubscription).toHaveBeenCalledWith(expect.any(AbortSignal), 7)
    expect(host.textContent).toContain('Teaching calendar')
    expect(host.textContent).toContain('Private calendars are paused for Cohort 7')
    expect(findButton('Replace link')).toBeUndefined()

    await act(async () => {
      findButton('Revoke link')!.click()
    })
    await flush()
    expect(mockApi.revokeCalendarSubscription).toHaveBeenCalledWith('staff-paused', expect.any(AbortSignal), 7)
    expect(host.textContent).toContain('Calendar link revoked.')
  })

  it('scopes the teaching link to the selected cohort and hides controls for observers', async () => {
    mockAuth.user = { id: 42, role: 'instructor', full_name: 'Staff Example' }
    mockApi.getCalendarSubscription.mockResolvedValue({
      data: { available: true, active: false, generation: 'teaching-gen' },
      error: null,
      status: 200,
    })
    const url = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=synthetic'
    mockApi.issueCalendarSubscription.mockResolvedValue({
      data: { available: true, active: true, generation: 'active-teaching-gen', url },
      error: null,
      status: 201,
    })

    await act(async () => root.render(<CalendarSubscriptionCard cohort={{ id: 7, name: 'Morning class' }} />))
    expect(host.textContent).toContain('Teaching calendar')
    expect(host.textContent).toContain('Morning class')
    expect(mockApi.getCalendarSubscription).toHaveBeenCalledWith(expect.any(AbortSignal), 7)
    await act(async () => findButton('Subscribe')?.click())
    expect(mockApi.issueCalendarSubscription).toHaveBeenCalledWith('teaching-gen', expect.any(AbortSignal), 7)
    expect(host.querySelector('input')?.value).toBe(url)

    await act(async () => root.render(<CalendarSubscriptionCard cohort={{ id: 8, name: 'Evening class' }} />))
    expect(host.querySelector('input')).toBeNull()
    expect(mockApi.getCalendarSubscription).toHaveBeenLastCalledWith(expect.any(AbortSignal), 8)

    mockAuth.user = { id: 42, role: 'observer', full_name: 'Observer Example' }
    mockApi.getCalendarSubscription.mockClear()
    await act(async () => root.render(<CalendarSubscriptionCard cohort={{ id: 8, name: 'Evening class' }} />))
    expect(host.textContent).toBe('')
    expect(mockApi.getCalendarSubscription).not.toHaveBeenCalled()
  })

  it('shows school scope, subscribes, copies via clipboard, rotates with confirmation, and revokes without persisting bearer URLs', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined)
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })

    const firstUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=first_secret_token_1234567890'
    const secondUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=second_secret_token_1234567890'

    mockApi.getCalendarSubscription.mockResolvedValue({
      data: { available: true, active: false, generation: 'gen-0' },
      error: null,
      status: 200,
    })
    mockApi.issueCalendarSubscription.mockResolvedValue({
      data: { available: true, active: true, generation: 'gen-1', url: firstUrl },
      error: null,
      status: 201,
    })
    mockApi.rotateCalendarSubscription.mockResolvedValue({
      data: { available: true, active: true, generation: 'gen-2', url: secondUrl },
      error: null,
      status: 201,
    })
    mockApi.revokeCalendarSubscription.mockResolvedValue({
      data: { available: true, active: false, generation: 'gen-3' },
      error: null,
      status: 200,
    })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    expect(host.textContent).toContain('Harbor Academy')
    const help = Array.from(host.querySelectorAll('p')).find((paragraph) =>
      paragraph.textContent?.includes('Your calendar app controls how often events refresh'),
    )
    expect(help?.textContent).toContain('Treat this link like a password; replace it if you shared it by mistake.')
    expect(host.textContent).toContain('until you remove them')

    // Subscribe
    await act(async () => {
      findButton('Subscribe')!.click()
    })
    await flush()

    expect(mockApi.issueCalendarSubscription).toHaveBeenCalledWith('gen-0', expect.any(AbortSignal), undefined)
    const input = host.querySelector('input[readonly]') as HTMLInputElement | null
    expect(input?.value).toBe(firstUrl)
    expect(host.querySelector('a[href*="feed.ics"]')).toBeNull()

    // Explicit copy
    await act(async () => {
      findButton('Copy link')!.click()
    })
    expect(writeText).toHaveBeenCalledWith(firstUrl)
    expect(host.textContent).toContain('Copied')

    // Confirm no persistence in browser storage
    expect(JSON.stringify(localStorage)).not.toContain('first_secret_token')
    expect(JSON.stringify(sessionStorage)).not.toContain('first_secret_token')

    // Rotate (confirm invalidation and replace URL once)
    await act(async () => {
      findButton('Replace link')!.click()
    })
    await flush()

    expect(mockConfirm).toHaveBeenCalledWith(
      expect.objectContaining({
        title: 'Replace calendar link?',
        description: expect.stringContaining('stop working'),
        note: 'Your calendar provider may keep events it already downloaded until you remove them.',
      }),
    )
    expect(mockApi.rotateCalendarSubscription).toHaveBeenCalledWith('gen-1', expect.any(AbortSignal), undefined)
    expect((host.querySelector('input[readonly]') as HTMLInputElement | null)?.value).toBe(secondUrl)

    // Revoke (confirm and clear displayed URL)
    await act(async () => {
      findButton('Revoke link')!.click()
    })
    await flush()

    expect(mockConfirm).toHaveBeenLastCalledWith(
      expect.objectContaining({
        title: 'Revoke calendar link?',
        note: 'Your calendar provider may keep events it already downloaded until you remove them.',
        tone: 'danger',
      }),
    )
    expect(mockApi.revokeCalendarSubscription).toHaveBeenCalledWith('gen-2', expect.any(AbortSignal), undefined)
    expect(host.querySelector('input[readonly]')).toBeNull()
    expect(host.textContent).not.toContain(secondUrl)
    expect(findButton('Subscribe')).toBeTruthy()
  })

  it('falls back to selecting the read-only input when clipboard API fails on mobile web', async () => {
    const writeText = vi.fn().mockRejectedValue(new Error('NotAllowedError'))
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })

    const url = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=fallback_token_1234567890'
    mockApi.getCalendarSubscription.mockResolvedValue({
      data: { available: true, active: false, generation: 'gen-0' },
      error: null,
      status: 200,
    })
    mockApi.issueCalendarSubscription.mockResolvedValue({
      data: { available: true, active: true, generation: 'gen-1', url },
      error: null,
      status: 201,
    })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()
    await act(async () => {
      findButton('Subscribe')!.click()
    })
    await flush()

    const input = host.querySelector('input[readonly]') as HTMLInputElement
    const selectSpy = vi.spyOn(input, 'select')

    await act(async () => {
      findButton('Copy link')!.click()
    })
    await flush()

    expect(selectSpy).toHaveBeenCalled()
    expect(host.textContent).toContain('Select and copy the link above')
  })

  it('ignores duplicate taps and refreshes status on 409 stale generation', async () => {
    let resolveIssue!: (value: unknown) => void
    mockApi.getCalendarSubscription
      .mockResolvedValueOnce({
        data: { available: true, active: false, generation: 'gen-0' },
        error: null,
        status: 200,
      })
      .mockResolvedValueOnce({
        data: { available: true, active: true, generation: 'gen-fresh' },
        error: null,
        status: 200,
      })
    mockApi.issueCalendarSubscription.mockImplementation(
      () => new Promise((resolve) => { resolveIssue = resolve }),
    )

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    const button = findButton('Subscribe')!
    await act(async () => {
      button.click()
      button.click()
    })
    expect(mockApi.issueCalendarSubscription).toHaveBeenCalledTimes(1)

    await act(async () => {
      resolveIssue({ data: null, error: 'Calendar subscription changed', status: 409 })
    })
    await flush()

    expect(mockApi.getCalendarSubscription).toHaveBeenCalledTimes(2)
    expect(host.querySelector('[role="alert"]')?.textContent).toContain('changed in another session')
    expect(findButton('Replace link')).toBeTruthy()
  })

  it('clears the revealed URL on school switch and drops stale confirmation dialogs', async () => {
    let resolveConfirm!: (confirmed: boolean) => void
    mockConfirm.mockImplementation(() => new Promise<boolean>((resolve) => { resolveConfirm = resolve }))

    const secretUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=harbor_only_token'
    mockApi.getCalendarSubscription
      .mockResolvedValueOnce({
        data: { available: true, active: false, generation: 'gen-harbor-0' },
        error: null,
        status: 200,
      })
      .mockResolvedValueOnce({
        data: { available: true, active: false, generation: 'gen-cedar-0' },
        error: null,
        status: 200,
      })
    mockApi.issueCalendarSubscription.mockResolvedValue({
      data: { available: true, active: true, generation: 'gen-harbor-1', url: secretUrl },
      error: null,
      status: 201,
    })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()
    await act(async () => {
      findButton('Subscribe')!.click()
    })
    await flush()
    expect(host.textContent).toContain('Shown only once')

    // Start revoke confirmation, then switch school before confirming
    act(() => {
      findButton('Revoke link')!.click()
    })
    mockAuth.schoolSlug = 'cedar-school'
    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    expect(host.textContent).toContain('Cedar School')
    expect(host.querySelector('input[readonly]')).toBeNull()
    expect(host.textContent).not.toContain('harbor_only_token')

    // Resolve the stale confirmation from the previous school: must not call revoke
    await act(async () => {
      resolveConfirm(true)
    })
    await flush()
    expect(mockApi.revokeCalendarSubscription).not.toHaveBeenCalled()
  })

  it('shows a neutral unavailable message when status.available is false', async () => {
    mockApi.getCalendarSubscription.mockResolvedValue({
      data: { available: false, active: false, generation: null },
      error: null,
      status: 200,
    })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    expect(host.textContent).toContain('aren’t available for Harbor Academy right now')
    expect(findButton('Subscribe')).toBeUndefined()
    expect(findButton('Replace link')).toBeUndefined()
    expect(findButton('Revoke link')).toBeUndefined()
  })

  it('clears the bearer URL and invalidates pending reveals on pagehide and persisted pageshow', async () => {
    const firstUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=bfcache_token_1'
    const secondUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=bfcache_token_2'
    const thirdUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=bfcache_token_3'
    let resolvePendingRotate!: (value: unknown) => void

    mockApi.getCalendarSubscription
      .mockResolvedValueOnce({
        data: { available: true, active: false, generation: 'gen-0' },
        error: null,
        status: 200,
      })
      .mockResolvedValueOnce({
        data: { available: true, active: true, generation: 'gen-2' },
        error: null,
        status: 200,
      })
      .mockResolvedValueOnce({
        data: { available: true, active: true, generation: 'gen-3' },
        error: null,
        status: 200,
      })
    mockApi.issueCalendarSubscription.mockResolvedValue({
      data: { available: true, active: true, generation: 'gen-1', url: firstUrl },
      error: null,
      status: 201,
    })
    mockApi.rotateCalendarSubscription
      .mockImplementationOnce(() => new Promise((resolve) => { resolvePendingRotate = resolve }))
      .mockResolvedValueOnce({
        data: { available: true, active: true, generation: 'gen-3', url: thirdUrl },
        error: null,
        status: 201,
      })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    await act(async () => {
      findButton('Subscribe')!.click()
    })
    await flush()
    expect((host.querySelector('input[readonly]') as HTMLInputElement | null)?.value).toBe(firstUrl)

    // Non-persisted pageshow does not clear an active reveal
    act(() => {
      dispatchPageTransition('pageshow', false)
    })
    expect((host.querySelector('input[readonly]') as HTMLInputElement | null)?.value).toBe(firstUrl)

    // pagehide clears the displayed URL immediately
    act(() => {
      dispatchPageTransition('pagehide', true)
    })
    expect(host.querySelector('input[readonly]')).toBeNull()
    expect(host.textContent).not.toContain('bfcache_token_1')

    // Start a rotate, then leave the page (pagehide) before it resolves -> late response must not reveal URL
    await act(async () => {
      findButton('Replace link')!.click()
    })
    await flush()
    act(() => {
      dispatchPageTransition('pagehide', true)
    })
    await act(async () => {
      resolvePendingRotate({
        data: { available: true, active: true, generation: 'gen-2', url: secondUrl },
        error: null,
        status: 201,
      })
    })
    await flush()
    expect(host.querySelector('input[readonly]')).toBeNull()
    expect(host.textContent).not.toContain('bfcache_token_2')

    // Returning via persisted pageshow refreshes status without showing any URL
    await act(async () => {
      dispatchPageTransition('pageshow', true)
    })
    await flush()
    expect(mockApi.getCalendarSubscription).toHaveBeenCalledTimes(2)
    expect(host.querySelector('input[readonly]')).toBeNull()

    // Even if a page is restored via persisted pageshow with a bearer still in memory, pageshow clears it
    await act(async () => {
      findButton('Replace link')!.click()
    })
    await flush()
    expect((host.querySelector('input[readonly]') as HTMLInputElement | null)?.value).toBe(thirdUrl)

    await act(async () => {
      dispatchPageTransition('pageshow', true)
    })
    await flush()
    expect(host.querySelector('input[readonly]')).toBeNull()
    expect(host.textContent).not.toContain('bfcache_token_3')
  })

  it('moves focus to the Subscribe button instead of document.body after a successful revoke', async () => {
    mockApi.getCalendarSubscription.mockResolvedValue({
      data: { available: true, active: true, generation: 'gen-1' },
      error: null,
      status: 200,
    })
    mockApi.revokeCalendarSubscription.mockResolvedValue({
      data: { available: true, active: false, generation: 'gen-2' },
      error: null,
      status: 200,
    })

    await act(async () =>
      root.render(
        <ConfirmProvider>
          <CalendarSubscriptionCard />
        </ConfirmProvider>,
      ),
    )
    await flush()

    const revokeButton = findButton('Revoke link')!
    revokeButton.focus()
    expect(document.activeElement).toBe(revokeButton)

    await act(async () => {
      revokeButton.click()
    })
    await flush()

    const dialog = host.querySelector('[role="dialog"]') as HTMLElement | null
    expect(dialog).toBeTruthy()
    expect(dialog?.textContent).toContain('Your calendar provider may keep events it already downloaded until you remove them.')
    expect(dialog?.textContent).not.toContain('stay there')

    const confirmButton = findButton('Revoke link', dialog!)!
    await act(async () => {
      confirmButton.click()
    })
    await flush()

    const subscribeButton = findButton('Subscribe')!
    expect(subscribeButton).toBeTruthy()
    expect(document.activeElement).toBe(subscribeButton)
    expect(document.activeElement).not.toBe(document.body)
  })

  it('clears an already-visible bearer URL on 409 conflict', async () => {
    const visibleUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=visible_before_409'
    mockApi.getCalendarSubscription
      .mockResolvedValueOnce({
        data: { available: true, active: false, generation: 'gen-0' },
        error: null,
        status: 200,
      })
      .mockResolvedValueOnce({
        data: { available: true, active: true, generation: 'gen-fresh' },
        error: null,
        status: 200,
      })
    mockApi.issueCalendarSubscription.mockResolvedValue({
      data: { available: true, active: true, generation: 'gen-1', url: visibleUrl },
      error: null,
      status: 201,
    })
    mockApi.rotateCalendarSubscription.mockResolvedValue({
      data: null,
      error: 'Calendar subscription changed',
      status: 409,
    })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    await act(async () => {
      findButton('Subscribe')!.click()
    })
    await flush()
    expect((host.querySelector('input[readonly]') as HTMLInputElement | null)?.value).toBe(visibleUrl)

    await act(async () => {
      findButton('Replace link')!.click()
    })
    await flush()

    expect(host.querySelector('input[readonly]')).toBeNull()
    expect(host.textContent).not.toContain('visible_before_409')
    expect(host.querySelector('[role="alert"]')?.textContent).toContain('changed in another session')
    expect(mockApi.getCalendarSubscription).toHaveBeenCalledTimes(2)
  })

  it('clears an already-visible bearer URL on account change and sign-out', async () => {
    const firstUserUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=user42_secret_token'
    const secondUserUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=user99_secret_token'

    mockApi.getCalendarSubscription
      .mockResolvedValueOnce({
        data: { available: true, active: false, generation: 'gen-u42-0' },
        error: null,
        status: 200,
      })
      .mockResolvedValueOnce({
        data: { available: true, active: false, generation: 'gen-u99-0' },
        error: null,
        status: 200,
      })
      .mockResolvedValueOnce({
        data: { available: true, active: true, generation: 'gen-u99-1' },
        error: null,
        status: 200,
      })
    mockApi.issueCalendarSubscription
      .mockResolvedValueOnce({
        data: { available: true, active: true, generation: 'gen-u42-1', url: firstUserUrl },
        error: null,
        status: 201,
      })
      .mockResolvedValueOnce({
        data: { available: true, active: true, generation: 'gen-u99-1', url: secondUserUrl },
        error: null,
        status: 201,
      })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()
    await act(async () => {
      findButton('Subscribe')!.click()
    })
    await flush()
    expect((host.querySelector('input[readonly]') as HTMLInputElement | null)?.value).toBe(firstUserUrl)

    // Switch account while bearer URL is visible
    mockAuth.user = { id: 99, role: 'student', full_name: 'Other Learner' }
    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    expect(host.querySelector('input[readonly]')).toBeNull()
    expect(host.textContent).not.toContain('user42_secret_token')

    // Reveal a URL for user 99, then sign out
    await act(async () => {
      findButton('Subscribe')!.click()
    })
    await flush()
    expect((host.querySelector('input[readonly]') as HTMLInputElement | null)?.value).toBe(secondUserUrl)

    mockAuth.user = null
    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    expect(host.textContent).toBe('')
    expect(host.querySelector('input[readonly]')).toBeNull()

    // Signing back in does not re-reveal the previous URL
    mockAuth.user = { id: 99, role: 'student', full_name: 'Other Learner' }
    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    expect(host.querySelector('input[readonly]')).toBeNull()
    expect(host.textContent).not.toContain('user99_secret_token')
  })

  it('ignores stale clipboard completions and rejections after link replacement or pagehide', async () => {
    const u1 = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=clip_u1'
    const u2 = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=clip_u2'
    const u3 = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=clip_u3'

    let resolveCopy1!: () => void
    let rejectCopy2!: (err: Error) => void
    let resolveCopy3!: () => void
    const writeText = vi
      .fn()
      .mockImplementationOnce(() => new Promise<void>((resolve) => { resolveCopy1 = resolve }))
      .mockImplementationOnce(() => new Promise<void>((_resolve, reject) => { rejectCopy2 = reject }))
      .mockImplementationOnce(() => new Promise<void>((resolve) => { resolveCopy3 = resolve }))
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })

    mockApi.getCalendarSubscription.mockResolvedValue({
      data: { available: true, active: false, generation: 'gen-0' },
      error: null,
      status: 200,
    })
    mockApi.issueCalendarSubscription.mockResolvedValue({
      data: { available: true, active: true, generation: 'gen-1', url: u1 },
      error: null,
      status: 201,
    })
    mockApi.rotateCalendarSubscription
      .mockResolvedValueOnce({
        data: { available: true, active: true, generation: 'gen-2', url: u2 },
        error: null,
        status: 201,
      })
      .mockResolvedValueOnce({
        data: { available: true, active: true, generation: 'gen-3', url: u3 },
        error: null,
        status: 201,
      })

    await act(async () => root.render(<CalendarSubscriptionCard />))
    await flush()

    await act(async () => {
      findButton('Subscribe')!.click()
    })
    await flush()
    expect((host.querySelector('input[readonly]') as HTMLInputElement | null)?.value).toBe(u1)

    // Start copying U1, then rotate to U2 before U1 copy resolves
    act(() => {
      findButton('Copy link')!.click()
    })
    await act(async () => {
      findButton('Replace link')!.click()
    })
    await flush()
    expect((host.querySelector('input[readonly]') as HTMLInputElement | null)?.value).toBe(u2)

    await act(async () => {
      resolveCopy1()
    })
    await flush()

    expect(findButton('Copy link')).toBeTruthy()
    expect(findButton('Copied')).toBeUndefined()
    expect(host.textContent).not.toContain('Calendar link copied.')
    expect(host.textContent).toContain('New calendar link ready.')

    // Start copying U2, rotate to U3 before U2 copy rejects -> must not select U3 or overwrite feedback
    act(() => {
      findButton('Copy link')!.click()
    })
    await act(async () => {
      findButton('Replace link')!.click()
    })
    await flush()
    const u3Input = host.querySelector('input[readonly]') as HTMLInputElement
    expect(u3Input.value).toBe(u3)
    const selectSpy = vi.spyOn(u3Input, 'select')

    await act(async () => {
      rejectCopy2(new Error('NotAllowedError'))
    })
    await flush()

    expect(selectSpy).not.toHaveBeenCalled()
    expect(host.textContent).not.toContain('Automatic copy is unavailable here')

    // Start copying U3, then exit via pagehide before copy resolves -> cleared feedback stays cleared
    act(() => {
      findButton('Copy link')!.click()
    })
    act(() => {
      dispatchPageTransition('pagehide', true)
    })
    await act(async () => {
      resolveCopy3()
    })
    await flush()

    expect(host.querySelector('input[readonly]')).toBeNull()
    expect(host.textContent).not.toContain('Calendar link copied.')
  })
})
