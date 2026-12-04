// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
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
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => mockConfirm }))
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

function findButton(label: string) {
  return Array.from(host.querySelectorAll('button')).find((btn) =>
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
  it('stays hidden and skips API calls when the school switch is off or user is staff', async () => {
    mockAuth.schoolFeatures = {}
    await act(async () => root.render(<CalendarSubscriptionCard />))
    expect(host.textContent).toBe('')
    expect(mockApi.getCalendarSubscription).not.toHaveBeenCalled()

    mockAuth.schoolFeatures = { calendar_subscriptions: true }
    mockAuth.user = { id: 42, role: 'instructor', full_name: 'Staff Example' }
    await act(async () => root.render(<CalendarSubscriptionCard />))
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
    expect(host.textContent).toContain('Your calendar app controls how often events refresh')
    expect(host.textContent).toContain('until you remove them')

    // Subscribe
    await act(async () => {
      findButton('Subscribe')!.click()
    })
    await flush()

    expect(mockApi.issueCalendarSubscription).toHaveBeenCalledWith('gen-0', expect.any(AbortSignal))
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
      }),
    )
    expect(mockApi.rotateCalendarSubscription).toHaveBeenCalledWith('gen-1', expect.any(AbortSignal))
    expect((host.querySelector('input[readonly]') as HTMLInputElement | null)?.value).toBe(secondUrl)

    // Revoke (confirm and clear displayed URL)
    await act(async () => {
      findButton('Revoke link')!.click()
    })
    await flush()

    expect(mockConfirm).toHaveBeenLastCalledWith(
      expect.objectContaining({
        title: 'Revoke calendar link?',
        tone: 'danger',
      }),
    )
    expect(mockApi.revokeCalendarSubscription).toHaveBeenCalledWith('gen-2', expect.any(AbortSignal))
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
})
