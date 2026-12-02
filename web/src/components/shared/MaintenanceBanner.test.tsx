// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { MaintenanceBanner } from './MaintenanceBanner'
import { api, setAuthTokenGetter } from '../../lib/api'
import {
  clearMaintenanceState,
  formatMaintenanceMessage,
  getMaintenanceState,
  isMaintenanceWritePaused,
  refreshMaintenanceStatus,
  resetMaintenanceStateForTests,
  setMaintenanceExempt,
  setMaintenanceState,
} from '../../lib/maintenance'

vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => ({
    user: { id: 4, role: 'student', time_zone: 'America/Los_Angeles' },
    deviceZone: 'America/Los_Angeles',
  }),
}))

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

let root: Root | null = null
let container: HTMLDivElement | null = null

beforeEach(() => {
  resetMaintenanceStateForTests()
  setAuthTokenGetter(async () => 'token')
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
})

afterEach(() => {
  act(() => root?.unmount())
  root = null
  container?.remove()
  container = null
  resetMaintenanceStateForTests()
  vi.restoreAllMocks()
})

describe('MaintenanceBanner and 503 maintenance handling', () => {
  it('renders nothing when maintenance mode is off', async () => {
    await act(async () => { root?.render(<MaintenanceBanner />) })
    expect(container?.querySelector('[data-testid="maintenance-banner"]')).toBeNull()
  })

  it('shows the calm scheduled maintenance banner with formatted end time when active', async () => {
    setMaintenanceState({
      active: true,
      message: "We're doing scheduled maintenance.",
      endsAt: '2026-12-02T22:30:00Z',
      retryAfter: 300,
    })

    await act(async () => { root?.render(<MaintenanceBanner />) })

    const banner = container?.querySelector('[data-testid="maintenance-banner"]')
    expect(banner).not.toBeNull()
    expect(banner?.getAttribute('role')).toBe('status')
    expect(banner?.textContent).toContain("We're doing scheduled maintenance.")
    expect(banner?.textContent).toContain("You can still read lessons and messages, but you can't make changes until about 2:30 PM PST.")
  })

  it('clears the banner automatically when maintenance turns off', async () => {
    setMaintenanceState({ active: true, message: null, endsAt: null, retryAfter: 300 })
    await act(async () => { root?.render(<MaintenanceBanner />) })
    expect(container?.querySelector('[data-testid="maintenance-banner"]')).not.toBeNull()

    await act(async () => { clearMaintenanceState() })
    expect(container?.querySelector('[data-testid="maintenance-banner"]')).toBeNull()
  })

  it('returns the human-readable maintenance message on 503 write failure and activates the banner without retrying', async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      new Response(
        JSON.stringify({
          error: 'maintenance',
          message: "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes right now.",
          retry_after: 300,
          ends_at: '2026-12-02T22:30:00Z',
        }),
        { status: 503, headers: { 'Content-Type': 'application/json', 'Retry-After': '300' } },
      ),
    )
    vi.stubGlobal('fetch', fetchMock)

    await act(async () => { root?.render(<MaintenanceBanner />) })
    expect(container?.querySelector('[data-testid="maintenance-banner"]')).toBeNull()

    const result = await api.updateProfile({ handle: 'sam' })

    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(result.status).toBe(503)
    expect(result.errorCode).toBe('maintenance')
    expect(result.retryAfter).toBe(300)
    expect(result.error).toContain("We're doing scheduled maintenance.")
    expect(result.error).not.toBe('maintenance')
    expect(getMaintenanceState().active).toBe(true)

    await act(async () => { root?.render(<MaintenanceBanner />) })
    expect(container?.querySelector('[data-testid="maintenance-banner"]')).not.toBeNull()
  })

  it('clears active maintenance state when the API reports X-Maintenance-Mode: false', async () => {
    setMaintenanceState({ active: true, message: null, endsAt: null, retryAfter: 300 })
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({ user: { id: 4 } }), {
        status: 200,
        headers: { 'Content-Type': 'application/json', 'X-Maintenance-Mode': 'false' },
      }),
    ))

    const result = await api.getProfile()
    expect(result.error).toBeNull()
    expect(getMaintenanceState().active).toBe(false)
  })

  it('clears active maintenance state once a normal API GET succeeds without X-Maintenance-Mode', async () => {
    setMaintenanceState({ active: true, message: null, endsAt: null, retryAfter: 300 })
    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify({ user: { id: 4 } }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await api.getProfile()
    expect(result.error).toBeNull()
    expect(getMaintenanceState().active).toBe(false)
  })

  it('formats a fallback message when endsAt is absent or invalid', () => {
    expect(formatMaintenanceMessage({ message: null, endsAt: null })).toBe(
      "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes right now.",
    )
    expect(formatMaintenanceMessage({ message: null, endsAt: 'not-a-date' })).toBe(
      "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes right now.",
    )
  })

  it('ignores a stale inactive /maintenance response after a newer 503 activates maintenance', async () => {
    let resolvePoll!: (value: { data: { active: boolean; message: string | null; ends_at: string | null; retry_after: number | null } | null }) => void
    const pollPromise = refreshMaintenanceStatus(
      () => new Promise((resolve) => { resolvePoll = resolve }),
      { force: true },
    )

    // A newer 503 arrives while the earlier /maintenance poll is still in flight.
    setMaintenanceState({
      active: true,
      message: "We're doing scheduled maintenance.",
      endsAt: '2026-12-02T22:30:00Z',
      retryAfter: 300,
    })

    // The stale poll resolves with active: false and must NOT clear the banner.
    resolvePoll({ data: { active: false, message: null, ends_at: null, retry_after: null } })
    const result = await pollPromise
    expect(result.active).toBe(true)
    expect(getMaintenanceState().active).toBe(true)

    // A fresh poll started after the 503 clears maintenance normally.
    const cleared = await refreshMaintenanceStatus(
      async () => ({ data: { active: false, message: null, ends_at: null, retry_after: null } }),
      { force: true },
    )
    expect(cleared.active).toBe(false)
    expect(getMaintenanceState().active).toBe(false)
  })

  it('records every X-Maintenance-Mode: true header observation while preserving existing message/timing so older inactive responses cannot clear it', async () => {
    setMaintenanceState({
      active: true,
      message: 'Scheduled OK B window.',
      endsAt: '2026-12-02T22:30:00Z',
      retryAfter: 300,
    })

    let resolveOlderInactive!: (response: Response) => void
    let callCount = 0
    const fetchMock = vi.fn().mockImplementation(() => {
      callCount += 1
      if (callCount === 1) {
        return new Promise<Response>((resolve) => { resolveOlderInactive = resolve })
      }
      return Promise.resolve(
        new Response(JSON.stringify({ user: { id: 4 } }), {
          status: 200,
          headers: { 'Content-Type': 'application/json', 'X-Maintenance-Mode': 'true' },
        }),
      )
    })
    vi.stubGlobal('fetch', fetchMock)

    // Request 1 starts while maintenance is already active.
    const olderRequest = api.getProfile()
    // Request 2 completes first with an active X-Maintenance-Mode header.
    await api.getProfile()

    expect(getMaintenanceState()).toEqual({
      active: true,
      message: 'Scheduled OK B window.',
      endsAt: '2026-12-02T22:30:00Z',
      retryAfter: 300,
    })

    // Older Request 1 completes later without X-Maintenance-Mode; it must NOT clear maintenance.
    resolveOlderInactive(
      new Response(JSON.stringify({ user: { id: 4 } }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    await olderRequest

    expect(getMaintenanceState()).toEqual({
      active: true,
      message: 'Scheduled OK B window.',
      endsAt: '2026-12-02T22:30:00Z',
      retryAfter: 300,
    })
  })

  it('ignores stale active /maintenance responses after a newer clear or newer active observation', async () => {
    setMaintenanceState({
      active: true,
      message: 'Initial window.',
      endsAt: '2026-12-02T22:30:00Z',
      retryAfter: 300,
    })

    let resolveStaleActiveAfterClear!: (value: { data: { active: boolean; message: string | null; ends_at: string | null; retry_after: number | null } | null }) => void
    const pollBeforeClear = refreshMaintenanceStatus(
      () => new Promise((resolve) => { resolveStaleActiveAfterClear = resolve }),
      { force: true },
    )

    // Maintenance turns off while the earlier poll is still in flight.
    clearMaintenanceState()
    expect(getMaintenanceState().active).toBe(false)

    // The stale poll resolves with active: true and must NOT re-activate maintenance.
    resolveStaleActiveAfterClear({
      data: { active: true, message: 'Stale window.', ends_at: '2026-12-02T22:30:00Z', retry_after: 300 },
    })
    await pollBeforeClear
    expect(getMaintenanceState().active).toBe(false)

    // Also verify a stale active poll cannot overwrite a newer active observation.
    setMaintenanceState({
      active: true,
      message: 'Window v1.',
      endsAt: '2026-12-02T22:30:00Z',
      retryAfter: 300,
    })
    let resolveStaleActiveAfterUpdate!: (value: { data: { active: boolean; message: string | null; ends_at: string | null; retry_after: number | null } | null }) => void
    const pollBeforeUpdate = refreshMaintenanceStatus(
      () => new Promise((resolve) => { resolveStaleActiveAfterUpdate = resolve }),
      { force: true },
    )

    setMaintenanceState({
      active: true,
      message: 'Window v2 extended.',
      endsAt: '2026-12-02T23:30:00Z',
      retryAfter: 600,
    })

    resolveStaleActiveAfterUpdate({
      data: { active: true, message: 'Window v1.', ends_at: '2026-12-02T22:30:00Z', retry_after: 300 },
    })
    await pollBeforeUpdate
    expect(getMaintenanceState()).toEqual({
      active: true,
      message: 'Window v2 extended.',
      endsAt: '2026-12-02T23:30:00Z',
      retryAfter: 600,
    })
  })

  it('ignores a stale X-Maintenance-Mode: true header after a newer response clears maintenance', async () => {
    setMaintenanceState({ active: true, message: 'Maint', endsAt: null, retryAfter: 300 })

    let resolveStaleActive!: (response: Response) => void
    let callCount = 0
    const fetchMock = vi.fn().mockImplementation(() => {
      callCount += 1
      if (callCount === 1) {
        return new Promise<Response>((resolve) => { resolveStaleActive = resolve })
      }
      return Promise.resolve(
        new Response(JSON.stringify({ user: { id: 4 } }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        }),
      )
    })
    vi.stubGlobal('fetch', fetchMock)

    const olderRequest = api.getProfile()
    await api.getProfile()
    expect(getMaintenanceState().active).toBe(false)

    resolveStaleActive(
      new Response(JSON.stringify({ user: { id: 4 } }), {
        status: 200,
        headers: { 'Content-Type': 'application/json', 'X-Maintenance-Mode': 'true' },
      }),
    )
    await olderRequest
    expect(getMaintenanceState().active).toBe(false)
  })

  it('preserves the platform-owner exemption in isMaintenanceWritePaused', () => {
    setMaintenanceState({ active: true, message: null, endsAt: null, retryAfter: 300 })
    expect(isMaintenanceWritePaused()).toBe(true)

    setMaintenanceExempt(true)
    expect(isMaintenanceWritePaused()).toBe(false)
    expect(isMaintenanceWritePaused(false)).toBe(true)

    setMaintenanceExempt(false)
    expect(isMaintenanceWritePaused()).toBe(true)
    expect(isMaintenanceWritePaused(true)).toBe(false)
  })
})
