// @vitest-environment jsdom

import { act, StrictMode, useEffect } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { setAuthTokenGetter } from '../lib/api'
import { AuthProvider, useAuthContext } from './AuthContext'
import { setApiCacheScope, setApiSchoolSlug } from '../lib/api'
import { localDraftGeneration, localDraftKey, writeLocalDraft } from '../pages/admin/lessonEditor/localDraft'
import { GRADING_DRAFT_VIEWER_KEY, gradingDraftGeneration, gradingDraftKey, writeGradingDraft } from '../lib/gradingDrafts'
import { captureSchoolInvitation, clearSchoolInvitation, readSchoolInvitation } from '../lib/schoolInvitation'
import { brand } from '../lib/brand'
import { applySchoolBrand, identityTag, isSchoolBrandPending, resetSchoolBrand, SCHOOL_BRAND_HINT_KEY, type SessionSchoolBrand } from '../lib/schoolBrand'
import { resetRealtimeConnection, subscribeToUserMessages } from '../lib/realtime'
import { readPlaybackRate, rememberPlaybackRate } from '../lib/playbackRate'
import { deviceTimeZone } from '../lib/schoolTime'
import { HINT_HANDOFF_GLOBAL, handoffMemory, takeHintHandoff } from '../lib/hintHandoff'

const authState = vi.hoisted(() => ({
  isLoaded: true,
  isSignedIn: true,
  clerkUserId: 'clerk-user',
  authUserId: undefined as string | undefined,
  signOut: undefined as undefined | ((options: { redirectUrl: string }) => Promise<void>),
}))
const { createSession, getSession, getMySchools, createCableToken, updateTimeZone } = vi.hoisted(() => ({
  createSession: vi.fn(), getSession: vi.fn(), getMySchools: vi.fn(), createCableToken: vi.fn(), updateTimeZone: vi.fn(),
}))
const getToken = vi.hoisted(() => vi.fn().mockResolvedValue('token'))

vi.mock('@clerk/clerk-react', () => ({
  useAuth: () => ({
    getToken,
    isLoaded: authState.isLoaded,
    isSignedIn: authState.isSignedIn,
    userId: authState.authUserId,
    signOut: authState.signOut,
  }),
  useUser: () => ({ user: authState.clerkUserId ? { id: authState.clerkUserId } : null }),
}))

vi.mock('../lib/api', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../lib/api')>()
  return {
    api: { createSession, getSession, getMySchools, createCableToken, updateTimeZone },
    clearApiCache: vi.fn(actual.clearApiCache),
    clearApiCacheForAccount: vi.fn(actual.clearApiCacheForAccount),
    setApiCacheScope: vi.fn(actual.setApiCacheScope),
    setApiSchoolSlug: vi.fn(actual.setApiSchoolSlug),
    setAuthTokenGetter: vi.fn(),
  }
})

const clearRecordSummaryCache = vi.hoisted(() => vi.fn())
vi.mock('../lib/recordSummary', () => ({ clearRecordSummaryCache }))
const clearRecordRelatedCache = vi.hoisted(() => vi.fn())
vi.mock('../lib/recordRelatedCache', () => ({ clearRecordRelatedCache }))

const setPostHogIdentity = vi.hoisted(() => vi.fn())
vi.mock('../lib/posthogClient', () => ({ isPostHogEnabled: true, releasePostHogViewer: vi.fn(), setPostHogIdentity }))

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

let root: Root | null = null
let container: HTMLDivElement | null = null

function SessionProbe({
  onUser,
  onError = () => undefined,
  onEnrollmentIds = () => undefined,
}: {
  onUser: (userId: number | null) => void
  onError?: (error: string | null) => void
  onEnrollmentIds?: (enrollmentIds: number[]) => void
}) {
  const { user, enrollments, sessionError } = useAuthContext()
  useEffect(() => { onUser(user?.id ?? null) }, [onUser, user])
  useEffect(() => { onError(sessionError) }, [onError, sessionError])
  useEffect(() => { onEnrollmentIds(enrollments.map((enrollment) => enrollment.id)) }, [enrollments, onEnrollmentIds])
  return null
}

afterEach(() => {
  act(() => root?.unmount())
  root = null
  container?.remove()
  container = null
  authState.isLoaded = true
  authState.isSignedIn = true
  authState.clerkUserId = 'clerk-user'
  authState.authUserId = undefined
  authState.signOut = undefined
  resetSchoolBrand()
  setApiCacheScope(null)
  setApiSchoolSlug(null)
  localStorage.clear()
  clearSchoolInvitation()
  window.history.replaceState(null, '', '/')
  createSession.mockReset()
  getSession.mockReset()
  getMySchools.mockReset()
  updateTimeZone.mockReset()
  setPostHogIdentity.mockReset()
  clearRecordSummaryCache.mockReset()
  clearRecordRelatedCache.mockReset()
})

it('defers syncing the observer time zone until their acknowledgement is accepted', async () => {
  const zone = deviceTimeZone()
  expect(zone).toBeTruthy()
  vi.useFakeTimers()
  const session = (accepted: boolean) => ({ data: { user: {
    id: 7, role: 'observer', observer_acknowledgement: { version: 'v1', accepted }, time_zone: null, time_zone_source: 'auto',
  }, enrollments: [] } })
  createSession.mockResolvedValue(session(false))
  updateTimeZone.mockResolvedValue({ data: { time_zone: zone, time_zone_source: 'auto' } })
  let syncSession: ReturnType<typeof useAuthContext>['syncSession']
  function Probe() {
    const auth = useAuthContext()
    useEffect(() => { syncSession = auth.syncSession }, [auth.syncSession])
    return null
  }
  root = createRoot(document.createElement('div'))
  try {
    await act(async () => root?.render(<AuthProvider><Probe /></AuthProvider>))
    await act(async () => vi.advanceTimersByTimeAsync(500))
    expect(updateTimeZone).not.toHaveBeenCalled()

    createSession.mockResolvedValue(session(true))
    await act(async () => syncSession())
    await act(async () => vi.advanceTimersByTimeAsync(500))
    expect(updateTimeZone).toHaveBeenCalledWith({ time_zone: zone, time_zone_source: 'auto', explicit: false }, expect.any(AbortSignal))
  } finally {
    vi.useRealTimers()
  }
})

describe('session bootstrap through the API client', () => {
  const sessionResponse = () => Response.json({ user: { id: 41, role: 'student' }, enrollments: [] })
  const fetchMock = vi.fn()
  const onUser = vi.fn()
  const onError = vi.fn()
  let syncSession: ReturnType<typeof useAuthContext>['syncSession']
  let selectSchool: ReturnType<typeof useAuthContext>['selectSchool']

  function BootstrapProbe() {
    const auth = useAuthContext()
    useEffect(() => { syncSession = auth.syncSession }, [auth.syncSession])
    useEffect(() => { selectSchool = auth.selectSchool }, [auth.selectSchool])
    return <SessionProbe onUser={onUser} onError={onError} />
  }

  async function renderSession() {
    await act(async () => { root?.render(<AuthProvider><BootstrapProbe /></AuthProvider>) })
  }

  beforeEach(async () => {
    const actualClient = await vi.importActual<typeof import('../lib/api')>('../lib/api')
    createSession.mockImplementation(actualClient.api.createSession)
    vi.mocked(setAuthTokenGetter).mockImplementation(actualClient.setAuthTokenGetter)
    vi.useFakeTimers()
    vi.stubGlobal('fetch', fetchMock)
    container = document.createElement('div')
    root = createRoot(container)
  })

  afterEach(() => {
    vi.mocked(setAuthTokenGetter).mockReset()
    getToken.mockReset().mockResolvedValue('token')
    fetchMock.mockReset()
    onUser.mockClear()
    onError.mockClear()
    vi.unstubAllGlobals()
    vi.useRealTimers()
  })

  it('recovers a failed fetch without exposing the error', async () => {
    fetchMock.mockRejectedValueOnce(new TypeError('Failed to fetch')).mockResolvedValueOnce(sessionResponse())
    await renderSession()
    await act(async () => { await vi.advanceTimersByTimeAsync(999) })
    expect(fetchMock).toHaveBeenCalledOnce()
    expect(onError.mock.calls).toEqual([[null]])

    await act(async () => { await vi.advanceTimersByTimeAsync(1) })
    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(onUser).toHaveBeenLastCalledWith(41)
    expect(onError.mock.calls).toEqual([[null]])
  })

  it('surfaces the second network error and allows a manual retry', async () => {
    fetchMock.mockRejectedValueOnce(new TypeError('First failure')).mockRejectedValueOnce(new TypeError('Failed to fetch'))
    await renderSession()
    await act(async () => { await vi.advanceTimersByTimeAsync(2_000) })
    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(onError.mock.calls).toEqual([[null], ['Failed to fetch']])

    fetchMock.mockResolvedValueOnce(sessionResponse())
    await act(async () => { expect(await syncSession()).toBe(true) })
    expect(fetchMock).toHaveBeenCalledTimes(3)
    expect(onUser).toHaveBeenLastCalledWith(41)
    expect(onError).toHaveBeenLastCalledWith(null)
  })

  it('recovers from HTTP 401 with a fresh Clerk token', async () => {
    getToken.mockResolvedValueOnce('stale-token').mockResolvedValueOnce('fresh-token')
    fetchMock.mockResolvedValueOnce(Response.json({ error: 'Unauthorized' }, { status: 401 }))
      .mockResolvedValueOnce(sessionResponse())
    await renderSession()
    await act(async () => { await vi.advanceTimersByTimeAsync(1_000) })
    expect(getToken.mock.calls).toEqual([[{ skipCache: false }], [{ skipCache: true }]])
    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(fetchMock).toHaveBeenLastCalledWith(expect.stringMatching(/\/sessions$/), expect.objectContaining({
      headers: expect.objectContaining({ Authorization: 'Bearer fresh-token' }),
    }))
    expect(onUser).toHaveBeenLastCalledWith(41)
    expect(onError.mock.calls).toEqual([[null]])
  })

  it.each([[401, 'network'], ['network', 401]] as const)('shares the two-attempt budget for %s then %s', async (first, second) => {
    for (const failure of [first, second]) {
      if (failure === 'network') fetchMock.mockRejectedValueOnce(new TypeError('Failed to fetch'))
      else fetchMock.mockResolvedValueOnce(Response.json({ error: 'Unauthorized' }, { status: failure }))
    }
    await renderSession()
    await act(async () => { await vi.advanceTimersByTimeAsync(3_000) })
    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(onError).toHaveBeenLastCalledWith(second === 'network' ? 'Failed to fetch' : 'Unauthorized')
  })

  it('surfaces HTTP 500 without retrying', async () => {
    fetchMock.mockResolvedValueOnce(Response.json({ error: 'Request failed' }, { status: 500 }))
    await renderSession()
    await act(async () => { await vi.advanceTimersByTimeAsync(2_000) })
    expect(fetchMock).toHaveBeenCalledOnce()
    expect(onError).toHaveBeenLastCalledWith('Request failed')
  })

  it('starts a new sync during the retry delay and uses the new result', async () => {
    fetchMock.mockRejectedValueOnce(new TypeError('Failed to fetch')).mockResolvedValueOnce(sessionResponse())
    await renderSession()
    expect(fetchMock).toHaveBeenCalledOnce()

    await act(async () => { await expect(syncSession()).resolves.toBe(true) })
    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(onUser).toHaveBeenLastCalledWith(41)
    await act(async () => { await vi.advanceTimersByTimeAsync(2_000) })
    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(onError.mock.calls).toEqual([[null]])
  })

  it('retries a Clerk transport failure before sending the session POST', async () => {
    getToken.mockRejectedValueOnce(new Error('Clerk could not reach the network'))
    fetchMock.mockResolvedValueOnce(sessionResponse())
    await renderSession()
    expect(fetchMock).not.toHaveBeenCalled()
    await act(async () => { await vi.advanceTimersByTimeAsync(1_000) })
    expect(getToken).toHaveBeenCalledTimes(2)
    expect(fetchMock).toHaveBeenCalledOnce()
    expect(onUser).toHaveBeenLastCalledWith(41)
    expect(onError.mock.calls).toEqual([[null]])
  })

  it('cancels the previous school retry when the viewer selects a school', async () => {
    const schoolSession = (slug: string) => Response.json({
      user: { id: 41, role: 'student' },
      enrollments: [],
      school: { slug },
      schools: [{ id: 1, slug: 'csg' }, { id: 2, slug: 'example-school' }],
    })
    fetchMock.mockResolvedValueOnce(schoolSession('csg'))
    await renderSession()

    fetchMock.mockRejectedValueOnce(new TypeError('Failed to fetch'))
    let refresh: Promise<boolean> | undefined
    await act(async () => { refresh = syncSession() })
    expect(fetchMock).toHaveBeenCalledTimes(2)

    fetchMock.mockResolvedValueOnce(schoolSession('example-school'))
    await act(async () => { await expect(selectSchool?.('example-school')).resolves.toBe(true) })
    await act(async () => { await vi.advanceTimersByTimeAsync(2_000) })
    expect(await refresh).toBe(false)
    expect(fetchMock).toHaveBeenCalledTimes(3)
    expect(fetchMock).toHaveBeenLastCalledWith(expect.stringMatching(/\/sessions$/), expect.objectContaining({
      headers: expect.objectContaining({ 'X-School-Slug': 'example-school' }),
    }))
    expect(onError.mock.calls).toEqual([[null]])
  })

  it.each(['unmount', 'sign out'])('cancels the retry on %s', async (action) => {
    fetchMock.mockRejectedValueOnce(new TypeError('Failed to fetch'))
    await renderSession()
    expect(fetchMock).toHaveBeenCalledOnce()

    if (action === 'unmount') {
      act(() => root?.unmount())
      root = null
    } else {
      authState.isSignedIn = false
      await renderSession()
    }
    await act(async () => { await vi.advanceTimersByTimeAsync(2_000) })
    expect(getToken).toHaveBeenCalledOnce()
    expect(fetchMock).toHaveBeenCalledOnce()
    expect(onError.mock.calls).toEqual([[null]])
  })
})

describe('AuthProvider session lifecycle', () => {
  const schoolA: SessionSchoolBrand = {
    source: 'school', school_id: 2, slug: 'school-a', name: 'School A', product_name: 'School A',
    abbreviation: 'A', short_name: 'School A', support_email: 'a@example.com', logo_url: null,
    accent_color: '#0b98d8', action_color: '#0874a4', time_zone: 'America/Chicago', time_zone_label: 'CST',
    platform_name: 'Hafa Class', platform_byline: 'Hafa Class by Shimizu Technology',
  }
  const schoolB: SessionSchoolBrand = { ...schoolA, school_id: 3, slug: 'school-b', name: 'School B', product_name: 'School B' }
  const sessionWith = (school: SessionSchoolBrand, clerkId?: string) => ({
    data: { user: { id: 41, clerk_id: clerkId, role: 'student' }, enrollments: [], school: { brand: school } },
    error: null,
  })
  const mountSession = async () => {
    container = document.createElement('div')
    root = createRoot(container)
    await act(async () => { root?.render(<AuthProvider><SessionProbe onUser={() => undefined} /></AuthProvider>) })
  }

  it('uses the useAuth identity before useUser hydrates and waits for the new school from Rails', async () => {
    authState.authUserId = 'clerk-user'
    authState.clerkUserId = ''
    applySchoolBrand(schoolA, 'clerk-user')
    let resolveSession: (value: ReturnType<typeof sessionWith>) => void
    createSession.mockReturnValue(new Promise((resolve) => { resolveSession = resolve }))

    await mountSession()
    expect(createSession).toHaveBeenCalledTimes(1)
    expect(isSchoolBrandPending()).toBe(true)
    expect(brand.source).toBe('deployment')
    expect(JSON.parse(localStorage.getItem(SCHOOL_BRAND_HINT_KEY) || 'null')?.brand.name).toBe('School A')

    await act(async () => { resolveSession(sessionWith(schoolB)) })
    expect(isSchoolBrandPending()).toBe(false)
    expect(brand.schoolName).toBe('School B')
    expect(JSON.parse(localStorage.getItem(SCHOOL_BRAND_HINT_KEY) || 'null')).toMatchObject({
      subject: identityTag('clerk-user'), brand: { name: 'School B' },
    })
  })

  it.each([null, 'other-user'])('rechecks a cached school page when the hint belongs to %s', async (otherUser) => {
    let resolveSession: (value: ReturnType<typeof sessionWith>) => void
    const session = new Promise<ReturnType<typeof sessionWith>>((resolve) => { resolveSession = resolve })
    createSession.mockResolvedValueOnce(sessionWith(schoolA)).mockReturnValueOnce(session)
    await mountSession()
    expect(brand.schoolName).toBe('School A')
    if (otherUser) localStorage.setItem(SCHOOL_BRAND_HINT_KEY, JSON.stringify({ subject: identityTag(otherUser), brand: schoolB }))
    else localStorage.removeItem(SCHOOL_BRAND_HINT_KEY)

    await act(async () => { window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: false })) })
    expect(createSession).toHaveBeenCalledTimes(1)
    await act(async () => { window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true })) })
    expect(createSession).toHaveBeenLastCalledWith({ forceTokenRefresh: true, signal: expect.any(AbortSignal) })
    expect(isSchoolBrandPending()).toBe(true)
    expect(brand.source).toBe('deployment')

    await act(async () => { resolveSession(sessionWith(schoolB, 'clerk-school-b')) })
    expect(isSchoolBrandPending()).toBe(false)
    expect(brand.schoolName).toBe('School B')
    expect(JSON.parse(localStorage.getItem(SCHOOL_BRAND_HINT_KEY) || 'null')).toMatchObject({
      subject: identityTag('clerk-school-b'), brand: { name: 'School B' },
    })
  })

  it('keeps CSG chrome during session loading when there is no matching hint', async () => {
    createSession.mockReturnValue(new Promise(() => {}))
    localStorage.setItem(SCHOOL_BRAND_HINT_KEY, JSON.stringify({ subject: identityTag('other-user'), brand: schoolA }))

    await mountSession()
    expect(createSession).toHaveBeenCalledTimes(1)
    expect(isSchoolBrandPending()).toBe(false)
    expect(brand.productName).toBe('CSG Learn')
  })

  it('keeps session enrollments available for cohort-aware navigation', async () => {
    createSession.mockResolvedValue({
      data: {
        user: { id: 41, role: 'student' },
        enrollments: [{
          id: 17,
          cohort: { id: 9, name: 'CSG Alumni', cohort_type: 'alumni', start_date: '2026-09-26', status: 'active' },
          status: 'active',
          enrolled_at: '2026-09-26T00:00:00Z',
        }],
      },
      error: null,
    })
    const seenEnrollmentIds: number[][] = []
    const onEnrollmentIds = (ids: number[]) => seenEnrollmentIds.push(ids)
    container = document.createElement('div')
    root = createRoot(container)

    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={() => undefined} onEnrollmentIds={onEnrollmentIds} /></AuthProvider>)
      await Promise.resolve()
    })

    expect(seenEnrollmentIds.at(-1)).toEqual([17])
  })

  it('ignores a session response that resolves after sign-out', async () => {
    let resolveSession: ((value: unknown) => void) | undefined
    createSession.mockReturnValue(new Promise((resolve) => { resolveSession = resolve }))
    const seenUserIds: Array<number | null> = []
    const onUser = (userId: number | null) => seenUserIds.push(userId)
    container = document.createElement('div')
    root = createRoot(container)

    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={onUser} /></AuthProvider>)
    })
    expect(createSession).toHaveBeenCalledOnce()

    authState.isSignedIn = false
    authState.clerkUserId = ''
    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={onUser} /></AuthProvider>)
    })

    await act(async () => {
      resolveSession?.({
        data: {
          user: { id: 41, role: 'student' },
          enrollments: [],
        },
        error: null,
      })
      await Promise.resolve()
    })

    expect(seenUserIds.at(-1)).toBeNull()
    expect(seenUserIds).not.toContain(41)
  })

  it('ignores a session failure that rejects after sign-out', async () => {
    let rejectSession: ((reason?: unknown) => void) | undefined
    createSession.mockReturnValue(new Promise((_resolve, reject) => { rejectSession = reject }))
    const seenErrors: Array<string | null> = []
    const onUser = () => undefined
    const onError = (error: string | null) => seenErrors.push(error)
    container = document.createElement('div')
    root = createRoot(container)

    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={onUser} onError={onError} /></AuthProvider>)
    })
    expect(createSession).toHaveBeenCalledOnce()

    authState.isSignedIn = false
    authState.clerkUserId = ''
    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={onUser} onError={onError} /></AuthProvider>)
    })

    await act(async () => {
      rejectSession?.(new Error('Late network failure'))
      await Promise.resolve()
    })

    expect(seenErrors.at(-1)).toBeNull()
    expect(seenErrors).not.toContain('Late network failure')
  })

  it('keeps accessDenied visible while a retry syncSession is in flight and clears it only after success', async () => {
    createSession.mockResolvedValueOnce({
      data: null,
      error: 'Not invited yet',
      status: 403,
      errorCode: 'account_not_authorized',
    })
    let resolveRetry: ((value: unknown) => void) | undefined
    createSession.mockReturnValueOnce(new Promise((resolve) => { resolveRetry = resolve }))

    const seenDenied: boolean[] = []
    let triggerSync: (() => Promise<boolean>) | undefined
    function AccessDeniedProbe() {
      const { accessDenied, syncSession } = useAuthContext()
      useEffect(() => { seenDenied.push(accessDenied) }, [accessDenied])
      useEffect(() => { triggerSync = syncSession }, [syncSession])
      return null
    }

    container = document.createElement('div')
    root = createRoot(container)
    await act(async () => {
      root?.render(<AuthProvider><AccessDeniedProbe /></AuthProvider>)
      await Promise.resolve()
    })
    expect(seenDenied.at(-1)).toBe(true)

    let retryPromise: Promise<boolean> | undefined
    await act(async () => {
      retryPromise = triggerSync?.()
      await Promise.resolve()
    })
    // Denial must stay true while retry is in flight so AccessDeniedCard never unmounts prematurely.
    expect(seenDenied.at(-1)).toBe(true)

    await act(async () => {
      resolveRetry?.({
        data: { user: { id: 41, role: 'student' }, enrollments: [] },
        error: null,
      })
      await retryPromise
    })
    expect(seenDenied.at(-1)).toBe(false)
  })

  it('keeps accessDenied intact when Check again hits a network exception or non-denial server error', async () => {
    createSession
      .mockResolvedValueOnce({
        data: null,
        error: 'Not invited yet',
        status: 403,
        errorCode: 'account_not_authorized',
      })
      .mockRejectedValueOnce(new Error('Network offline'))
      .mockResolvedValueOnce({
        data: null,
        error: 'Temporarily unavailable',
        status: 503,
      })
      .mockResolvedValueOnce({
        data: { user: { id: 41, role: 'student' }, enrollments: [] },
        error: null,
      })

    let latest = { accessDenied: false, sessionError: null as string | null, sessionErrorCode: null as string | null | undefined }
    let triggerSync: (() => Promise<boolean>) | undefined
    function RetryProbe() {
      const { accessDenied, sessionError, sessionErrorCode, syncSession } = useAuthContext()
      useEffect(() => {
        latest = { accessDenied, sessionError, sessionErrorCode }
      }, [accessDenied, sessionError, sessionErrorCode])
      useEffect(() => { triggerSync = syncSession }, [syncSession])
      return null
    }

    container = document.createElement('div')
    root = createRoot(container)
    await act(async () => {
      root?.render(<AuthProvider><RetryProbe /></AuthProvider>)
      await Promise.resolve()
    })
    expect(latest).toEqual({ accessDenied: true, sessionError: 'Not invited yet', sessionErrorCode: 'account_not_authorized' })

    // Network throw during Check again must not clear accessDenied or its code.
    await act(async () => { await triggerSync?.() })
    expect(latest).toEqual({ accessDenied: true, sessionError: 'Network offline', sessionErrorCode: 'account_not_authorized' })

    // Non-denial 503 during Check again must also keep accessDenied intact.
    await act(async () => { await triggerSync?.() })
    expect(latest).toEqual({ accessDenied: true, sessionError: 'Temporarily unavailable', sessionErrorCode: 'account_not_authorized' })

    // Only a successful user session clears accessDenied.
    await act(async () => { await triggerSync?.() })
    expect(latest).toEqual({ accessDenied: false, sessionError: null, sessionErrorCode: null })
  })
})

describe('AuthProvider analytics identity', () => {
  async function renderProvider() {
    container = document.createElement('div')
    root = createRoot(container)
    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={() => undefined} /></AuthProvider>)
      await Promise.resolve()
    })
  }

  const userIdentities = () => setPostHogIdentity.mock.calls.map(([identity]) => identity).filter((identity) => identity?.kind === 'user')

  it('reports the signed-in application user with role and active cohort', async () => {
    createSession.mockResolvedValue({
      data: {
        school: { slug: 'csg' },
        user: { id: 41, role: 'student' },
        enrollments: [{ id: 17, cohort: { id: 9, name: 'Pilot', cohort_type: 'workshop', start_date: '2026-12-01', status: 'active' }, status: 'active', enrolled_at: '2026-12-01T00:00:00Z' }],
      },
      error: null,
    })
    await renderProvider()
    expect(setPostHogIdentity).toHaveBeenCalledWith({ kind: 'user', id: '41', properties: { role: 'student', cohort_id: 9 } })
  })

  it('leaves anonymous analytics to the public route when Clerk is signed out', async () => {
    authState.isSignedIn = false
    authState.clerkUserId = ''
    await renderProvider()
    expect(setPostHogIdentity).not.toHaveBeenCalledWith({ kind: 'anonymous' })
    expect(createSession).not.toHaveBeenCalled()
  })

  it.each(['actualize', undefined])('keeps analytics off for school %s even with a CSG membership', async (slug) => {
    createSession.mockResolvedValue({ data: {
      user: { id: 41, role: 'student' }, enrollments: [], school: { slug }, schools: [{ slug: 'csg' }],
    } })
    await renderProvider()
    expect(userIdentities()).toEqual([])
    expect(setPostHogIdentity).toHaveBeenLastCalledWith(null)
  })

  it('tracks only the selected school for a dual member and clears on sign-out', async () => {
    const schools = [{ slug: 'csg' }, { slug: 'actualize' }]
    const session = (slug: string) => ({ data: {
      user: { id: 41, role: 'student' }, enrollments: [], schools, school: { slug },
    } })
    createSession.mockResolvedValueOnce({ status: 403, errorCode: 'school_selection_required', schools })
      .mockResolvedValueOnce(session('csg')).mockResolvedValueOnce(session('actualize')).mockResolvedValueOnce(session('csg'))
    let select: ReturnType<typeof useAuthContext>['selectSchool']
    function Probe() {
      const { selectSchool, schoolSlug } = useAuthContext()
      useEffect(() => { select = selectSchool }, [selectSchool])
      return <span>{schoolSlug}</span>
    }
    container = document.createElement('div')
    root = createRoot(container)
    const visibleWhenIdentified: string[] = []
    setPostHogIdentity.mockImplementation(identity => {
      // An already loaded SDK takes its first replay snapshot synchronously.
      if (identity?.kind === 'user') visibleWhenIdentified.push(container?.textContent ?? '')
    })
    const render = () => act(async () => root?.render(<AuthProvider><Probe /></AuthProvider>))
    await render()
    expect(setPostHogIdentity).toHaveBeenLastCalledWith(null)
    await act(async () => { await select?.('csg') })
    expect(userIdentities()).toHaveLength(1)
    await act(async () => {
      const switching = select?.('actualize')
      // The picker navigates before the session response arrives.
      expect(setPostHogIdentity).toHaveBeenLastCalledWith(null)
      await switching
    })
    expect(setPostHogIdentity).toHaveBeenLastCalledWith(null)
    expect(userIdentities()).toHaveLength(1)
    await act(async () => { await select?.('csg') })
    expect(userIdentities()).toHaveLength(2)
    expect(visibleWhenIdentified).toEqual(['csg', 'csg'])
    authState.isSignedIn = false
    await render()
    expect(setPostHogIdentity).toHaveBeenLastCalledWith(null)
  })

  it('does not report a user identity when the session request fails', async () => {
    createSession.mockResolvedValue({ data: null, error: 'Network down', status: 0 })
    await renderProvider()
    expect(userIdentities()).toEqual([])
  })

  it('does not report a user identity when the account is not on the class list', async () => {
    createSession.mockResolvedValue({ data: null, error: 'No access', status: 403, errorCode: 'account_not_authorized' })
    await renderProvider()
    expect(userIdentities()).toEqual([])
  })

  it('shows nobody while the next account’s session loads, instead of the last one', async () => {
    createSession.mockResolvedValueOnce({ data: { user: { id: 41, role: 'student' }, enrollments: [{ id: 9 }] }, error: null })
    function Seen() {
      const { user, isLoading, enrollments } = useAuthContext()
      return <>{`user ${user?.id ?? 'none'}, ${enrollments.length} courses${isLoading ? ', loading' : ''}`}</>
    }
    container = document.createElement('div')
    root = createRoot(container)
    const render = () => act(async () => root?.render(<AuthProvider><Seen /></AuthProvider>))
    await render()
    expect(container.textContent).toBe('user 41, 1 courses')

    let answer: (value: unknown) => void = () => {}
    createSession.mockReturnValueOnce(new Promise(resolve => { answer = resolve }))
    authState.clerkUserId = 'other-clerk-user'
    await render()
    expect(container.textContent).toBe('user none, 0 courses, loading')

    await act(async () => answer({ data: { user: { id: 42, role: 'student' }, enrollments: [] }, error: null }))
    expect(container.textContent).toBe('user 42, 0 courses')
  })

  it('forgets peek-card summaries and related panels when the account switches or signs out', async () => {
    createSession.mockResolvedValueOnce({ data: { user: { id: 41, role: 'student' }, enrollments: [] }, error: null })
    const onUser = () => undefined
    container = document.createElement('div')
    root = createRoot(container)
    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={onUser} /></AuthProvider>)
    })
    clearRecordSummaryCache.mockClear()
    clearRecordRelatedCache.mockClear()

    authState.clerkUserId = 'other-clerk-user'
    createSession.mockResolvedValueOnce({ data: { user: { id: 42, role: 'student' }, enrollments: [] }, error: null })
    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={onUser} /></AuthProvider>)
    })
    expect(clearRecordSummaryCache).toHaveBeenCalled()
    expect(clearRecordRelatedCache).toHaveBeenCalled()

    clearRecordSummaryCache.mockClear()
    clearRecordRelatedCache.mockClear()
    authState.isSignedIn = false
    authState.clerkUserId = ''
    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={onUser} /></AuthProvider>)
    })
    expect(clearRecordSummaryCache).toHaveBeenCalled()
    expect(clearRecordRelatedCache).toHaveBeenCalled()
  })
})

describe('AuthProvider lesson editor backups', () => {
  const backup = { savedAt: 1, baseUpdatedAt: '2026-11-16T00:00:00.000000Z', draft: { title: 'Private draft', required: true, release_day: 0, blocks: [], removed_block_ids: [], alignments: [] } }
  const render = async () => {
    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={() => undefined} /></AuthProvider>)
    })
  }

  afterEach(() => window.localStorage.clear())

  it('removes the departing viewer\'s unsaved lesson backups on sign-out and drops backups still waiting to be written', async () => {
    createSession.mockResolvedValueOnce({ data: { user: { id: 41, role: 'admin' }, enrollments: [] }, error: null })
    container = document.createElement('div')
    root = createRoot(container)
    await render()

    window.localStorage.setItem('csg:playback-rate:v1:41', '1.75')
    window.localStorage.setItem('csg:playback-rate:v1:77', '0.9')
    window.localStorage.setItem(localDraftKey(41, 2), JSON.stringify(backup))
    window.localStorage.setItem(localDraftKey(41, 3), JSON.stringify(backup))
    window.localStorage.setItem(localDraftKey(77, 2), JSON.stringify(backup))
    window.localStorage.setItem('csg:unrelated', 'kept')
    // The editor's backup timer was scheduled before sign-out and fires after it.
    const scheduledIn = localDraftGeneration()

    authState.isSignedIn = false
    authState.clerkUserId = ''
    await render()
    writeLocalDraft(localDraftKey(41, 4), backup, scheduledIn)

    expect(window.localStorage.getItem(localDraftKey(41, 2))).toBeNull()
    expect(window.localStorage.getItem(localDraftKey(41, 3))).toBeNull()
    expect(window.localStorage.getItem(localDraftKey(41, 4))).toBeNull()
    expect(window.localStorage.getItem(localDraftKey(77, 2))).not.toBeNull()
    expect(window.localStorage.getItem('csg:unrelated')).toBe('kept')
    expect(window.localStorage.getItem('csg:playback-rate:v1:41')).toBeNull()
    expect(window.localStorage.getItem('csg:playback-rate:v1:77')).toBe('0.9')
  })

  it('removes every lesson backup when the viewer signs out before their session loads', async () => {
    window.localStorage.setItem(localDraftKey(41, 2), JSON.stringify(backup))
    createSession.mockReturnValueOnce(new Promise(() => undefined))
    container = document.createElement('div')
    root = createRoot(container)
    await render()

    authState.isSignedIn = false
    authState.clerkUserId = ''
    await render()

    expect(window.localStorage.getItem(localDraftKey(41, 2))).toBeNull()
  })

  it('removes the previous viewer\'s backups when another account signs in', async () => {
    createSession.mockResolvedValueOnce({ data: { user: { id: 41, role: 'admin' }, enrollments: [] }, error: null })
    container = document.createElement('div')
    root = createRoot(container)
    await render()
    window.localStorage.setItem(localDraftKey(41, 2), JSON.stringify(backup))

    authState.clerkUserId = 'other-clerk-user'
    createSession.mockResolvedValueOnce({ data: { user: { id: 42, role: 'admin' }, enrollments: [] }, error: null })
    await render()

    expect(window.localStorage.getItem(localDraftKey(41, 2))).toBeNull()
    writeLocalDraft(localDraftKey(42, 2), backup)
    expect(window.localStorage.getItem(localDraftKey(42, 2))).not.toBeNull()
  })
})

describe('AuthProvider grading drafts', () => {
  const draft = (submissionId: number) => ({
    submissionId, baseUpdatedAt: '2026-11-16T00:00:00.000000Z', attemptKey: 'e1:8', attemptNumber: 1,
    feedback: 'Private review', criteria: {}, selectedGrade: 'B' as const, gradeSource: 'manual' as const, overrideReason: '',
  })
  const gradingKeys = () => Object.keys(window.localStorage).filter((key) => key.startsWith('csg:grading-draft:') && key !== GRADING_DRAFT_VIEWER_KEY)
  let signOutProbe: (() => Promise<void>) | undefined
  function SignOutProbe() {
    const { signOut } = useAuthContext()
    useEffect(() => { signOutProbe = signOut }, [signOut])
    return null
  }
  const render = async () => {
    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={() => undefined} /><SignOutProbe /></AuthProvider>)
    })
  }
  const session = (id: number) => ({ data: { user: { id, role: 'instructor' }, enrollments: [] }, error: null })

  afterEach(() => {
    window.localStorage.clear()
    authState.signOut = undefined
    signOutProbe = undefined
  })

  it('removes every grading draft before Clerk signs out, and drops writes still waiting', async () => {
    createSession.mockResolvedValue(session(41))
    container = document.createElement('div')
    root = createRoot(container)
    await render()
    writeGradingDraft(41, draft(2))
    writeGradingDraft(77, draft(3))
    const scheduledIn = gradingDraftGeneration()
    let keysWhenClerkRan: string[] | null = null
    authState.signOut = vi.fn(async () => { keysWhenClerkRan = gradingKeys() })
    await render()
    await act(async () => { await signOutProbe?.() })
    expect(authState.signOut).toHaveBeenCalledWith({ redirectUrl: '/sign-in' })
    expect(keysWhenClerkRan).toEqual([])
    // A pagehide flush scheduled earlier, or a review still on screen, writes nothing until the next session.
    expect(writeGradingDraft(41, draft(2), scheduledIn)).toBe(false)
    expect(writeGradingDraft(41, draft(4))).toBe(false)
    expect(gradingKeys()).toEqual([])
  })

  it.each([false, true])('restores CSG after rejected sign-out only for the same session (changed=%s)', async changed => {
    createSession.mockResolvedValue({ data: { ...session(41).data, school: { slug: 'csg' } } })
    root = createRoot(document.createElement('div'))
    let reject!: (error: Error) => void
    authState.signOut = () => new Promise<void>((_, fail) => { reject = fail })
    await render()
    const pending = signOutProbe?.()
    expect(setPostHogIdentity).toHaveBeenLastCalledWith(null)
    if (changed) {
      authState.clerkUserId = 'other-account'
      createSession.mockResolvedValue({ data: { ...session(77).data, school: { slug: 'actualize' } } })
      await render()
    }
    await act(async () => {
      reject(new Error('Clerk unavailable'))
      await expect(pending).rejects.toThrow('Clerk unavailable')
    })
    expect(setPostHogIdentity).toHaveBeenLastCalledWith(changed ? null : expect.objectContaining({ kind: 'user', id: '41' }))
  })

  it('allows new draft writes after rejected sign-out while keeping all speeds cleared', async () => {
    createSession.mockResolvedValue(session(41))
    container = document.createElement('div')
    root = createRoot(container)
    const error = new Error('Clerk is unavailable')
    authState.signOut = vi.fn(async () => {
      expect(readPlaybackRate(41)).toBe(1)
      expect(writeGradingDraft(41, draft(3))).toBe(false)
      rememberPlaybackRate(41, 2)
      throw error
    })
    await render()
    expect(writeGradingDraft(41, draft(2))).toBe(true)
    const scheduledIn = gradingDraftGeneration()
    rememberPlaybackRate(41, 1.5)
    rememberPlaybackRate(77, 0.9)

    await act(async () => { await expect(signOutProbe?.()).rejects.toBe(error) })
    expect(gradingKeys()).toEqual([])
    expect(writeGradingDraft(41, draft(3), scheduledIn)).toBe(false)
    expect(writeGradingDraft(41, draft(3))).toBe(true)
    expect(readPlaybackRate(41)).toBe(1)
    expect(readPlaybackRate(77)).toBe(1)
  })

  it('removes every grading draft when Clerk is signed out before a session loads', async () => {
    writeGradingDraft(41, draft(2))
    writeGradingDraft(77, draft(3))
    authState.isSignedIn = false
    authState.clerkUserId = ''
    container = document.createElement('div')
    root = createRoot(container)
    await render()
    expect(gradingKeys()).toEqual([])
  })

  it('keeps only the signed-in staff member\'s drafts in a fresh tab', async () => {
    writeGradingDraft(41, draft(2))
    writeGradingDraft(77, draft(3))
    createSession.mockResolvedValue(session(77))
    container = document.createElement('div')
    root = createRoot(container)
    await render()
    expect(gradingKeys()).toEqual([gradingDraftKey(77, 3)])
    expect(writeGradingDraft(41, draft(5))).toBe(false)
    expect(writeGradingDraft(77, draft(5))).toBe(true)
  })

  it('removes the previous staff member\'s drafts and speed when another account signs in place', async () => {
    createSession.mockResolvedValueOnce(session(41))
    container = document.createElement('div')
    root = createRoot(container)
    await render()
    writeGradingDraft(41, draft(2))
    rememberPlaybackRate(41, 1.5)
    rememberPlaybackRate(42, 0.9)
    authState.clerkUserId = 'other-clerk-user'
    createSession.mockResolvedValueOnce(session(42))
    await render()
    expect(gradingKeys()).toEqual([])
    expect(writeGradingDraft(41, draft(2))).toBe(false)
    expect(writeGradingDraft(42, draft(2))).toBe(true)
    expect(readPlaybackRate(41)).toBe(1)
    expect(readPlaybackRate(42)).toBe(0.9)
  })

  it('keeps an active viewer’s drafts after a stale link and falls back without the grant', async () => {
    createSession.mockResolvedValue(session(41))
    container = document.createElement('div')
    root = createRoot(container)
    let sync: ReturnType<typeof useAuthContext>['syncSession']
    function Probe() {
      const { syncSession } = useAuthContext()
      useEffect(() => { sync = syncSession }, [syncSession])
      return null
    }
    await act(async () => { root?.render(<AuthProvider><Probe /></AuthProvider>) })
    expect(writeGradingDraft(41, draft(2))).toBe(true)
    window.history.replaceState(null, '', '/sign-in?school=actualize&invite=stale')
    captureSchoolInvitation()
    createSession.mockResolvedValueOnce({ status: 403, errorCode: 'school_invite_invalid' })
    await act(async () => { expect(await sync()).toBe(true) })
    expect(gradingKeys()).toHaveLength(1)
    expect(createSession.mock.calls.at(-2)?.[0]).toMatchObject({ schoolSlug: 'actualize', schoolInvite: 'stale' })
    expect(createSession.mock.calls.at(-1)?.[0]).not.toHaveProperty('schoolInvite')
    expect(readSchoolInvitation()).toBeNull()
    expect(sessionStorage.getItem('csg-learn:school-invitation')).toBeNull()
  })

  it('shares the redemption through StrictMode and overlapping sync calls', async () => {
    window.history.replaceState(null, '', '/sign-in?school=actualize&invite=fresh')
    captureSchoolInvitation()
    let finish!: (response: ReturnType<typeof session>) => void
    createSession.mockReturnValue(new Promise((resolve) => { finish = resolve }))
    container = document.createElement('div')
    root = createRoot(container)
    let sync: ReturnType<typeof useAuthContext>['syncSession']
    function Probe() {
      const { syncSession } = useAuthContext()
      useEffect(() => { sync = syncSession }, [syncSession])
      return null
    }
    await act(async () => { root?.render(<StrictMode><AuthProvider><Probe /></AuthProvider></StrictMode>) })
    await act(async () => {
      const refresh = sync()
      finish(session(41))
      expect(await refresh).toBe(true)
    })
    expect(createSession).toHaveBeenCalledTimes(1)
    expect(createSession.mock.calls[0][0]).not.toHaveProperty('signal')
    expect(readSchoolInvitation()).toBeNull()
  })

  it('clears a pending invite before explicit Clerk sign-out', async () => {
    createSession.mockResolvedValue(session(41))
    authState.signOut = vi.fn(async () => { expect(readSchoolInvitation()).toBeNull() })
    container = document.createElement('div')
    root = createRoot(container)
    await render()
    window.history.replaceState(null, '', '/sign-in?school=actualize&invite=held')
    captureSchoolInvitation()
    await act(async () => { await signOutProbe?.() })
    expect(authState.signOut).toHaveBeenCalledOnce()
    expect(sessionStorage.getItem('csg-learn:school-invitation')).toBeNull()
  })

  it('removes every grading draft and saved speed when access is denied', async () => {
    writeGradingDraft(41, draft(2))
    writeGradingDraft(77, draft(3))
    rememberPlaybackRate(41, 1.5)
    rememberPlaybackRate(77, 0.9)
    createSession.mockResolvedValue({ data: null, error: 'No access', status: 403, errorCode: 'account_not_authorized' })
    container = document.createElement('div')
    root = createRoot(container)
    await render()
    expect(gradingKeys()).toEqual([])
    expect(writeGradingDraft(41, draft(2))).toBe(false)
    expect(readPlaybackRate(41)).toBe(1)
    expect(readPlaybackRate(77)).toBe(1)
  })

  it('keeps legacy clerk key for CSG and uses school+role scopes only for non-CSG schools without clearing learner scopes', async () => {
    const apiModule = await import('../lib/api')
    vi.mocked(apiModule.setApiCacheScope).mockClear()
    vi.mocked(apiModule.clearApiCache).mockClear()

    let triggerSync: (() => Promise<boolean>) | null = null
    function SyncTrigger() {
      const { syncSession } = useAuthContext()
      useEffect(() => { triggerSync = syncSession }, [syncSession])
      return null
    }

    // 1. Flag-off / CSG keeps exact legacy key clerk:<user>
    createSession.mockResolvedValueOnce({
      data: { user: { id: 41, clerk_id: 'clerk-user', role: 'student' }, enrollments: [], school: { slug: 'csg', brand: { slug: 'csg' } } },
      error: null,
    })

    container = document.createElement('div')
    root = createRoot(container)
    await act(async () => { root?.render(<AuthProvider><SyncTrigger /></AuthProvider>) })

    expect(apiModule.setApiCacheScope).toHaveBeenCalledWith('clerk:clerk-user', 'student', false)
    expect(apiModule.clearApiCache).not.toHaveBeenCalled()

    // 2. Switching to a non-CSG school as admin uses school+role key and does NOT delete the CSG learner key
    createSession.mockResolvedValueOnce({
      data: { user: { id: 41, clerk_id: 'clerk-user', role: 'admin' }, enrollments: [], school: { slug: 'actualize', brand: { slug: 'actualize' } } },
      error: null,
    })
    await act(async () => { await triggerSync?.() })

    expect(apiModule.clearApiCache).not.toHaveBeenCalledWith('clerk:clerk-user')
    expect(apiModule.setApiCacheScope).toHaveBeenCalledWith('clerk:clerk-user:school:actualize:role:admin')

    // 3. Demotion in the non-CSG school drops the departing admin scope and switches to student scope
    createSession.mockResolvedValueOnce({
      data: { user: { id: 41, clerk_id: 'clerk-user', role: 'student' }, enrollments: [], school: { slug: 'actualize', brand: { slug: 'actualize' } } },
      error: null,
    })
    await act(async () => { await triggerSync?.() })

    expect(apiModule.clearApiCache).toHaveBeenCalledWith('clerk:clerk-user:school:actualize:role:admin')
    expect(apiModule.setApiCacheScope).toHaveBeenCalledWith('clerk:clerk-user:school:actualize:role:student')
  })
})

it('forgets a closed sign-up once the account is asked to choose a school', async () => {
  const probe = { current: null as ReturnType<typeof useAuthContext> | null }
  function Probe() {
    const auth = useAuthContext()
    useEffect(() => { probe.current = auth }, [auth])
    return null
  }
  createSession.mockResolvedValueOnce({ data: null, status: 403, errorCode: 'account_not_authorized', signupClosed: true, error: 'Not on file' })
  root = createRoot(document.createElement('div'))
  try {
    await act(async () => { root?.render(<AuthProvider><Probe /></AuthProvider>) })
    expect(probe.current).toMatchObject({ sessionErrorCode: 'account_not_authorized', sessionSignupClosed: true })
    createSession.mockResolvedValueOnce({ data: null, status: 503, error: 'Unavailable' })
    await act(async () => { await probe.current?.syncSession() })
    expect(probe.current).toMatchObject({ sessionErrorCode: 'account_not_authorized', sessionSignupClosed: true })
    createSession.mockResolvedValueOnce({ data: null, status: 403, errorCode: 'school_selection_required', schools: [{ id: 1, slug: 'csg' }] })
    await act(async () => { await probe.current?.syncSession() })
    expect(probe.current).toMatchObject({ sessionErrorCode: null, sessionSignupClosed: false, schoolSelectionRequired: true })
  } finally {
    act(() => root?.unmount())
    root = null
  }
})

it('opens a required school, preserves it on rejection, and forgets a stale selection', async () => {
  const schools = [{ id: 1, slug: 'csg' }, { id: 2, slug: 'example-school' }]
  const selectionRequired = { data: null, status: 403, errorCode: 'school_selection_required', schools }
  const sessionFor = (slug: string) => ({
    data: { user: { id: 41, role: 'student' }, enrollments: [], schools, school: { slug } },
  })
  const probe = { current: null as ReturnType<typeof useAuthContext> | null }
  function Probe() {
    const auth = useAuthContext()
    useEffect(() => { probe.current = auth }, [auth])
    return null
  }

  const legacyCache = 'csg-api-cache:clerk:clerk-user:/api/v1/dashboard'
  const rememberKey = 'csg-learn:school-selection:clerk-user'
  localStorage.setItem(legacyCache, 'legacy CSG cache')
  createSession.mockResolvedValueOnce(selectionRequired)
  root = createRoot(document.createElement('div'))
  try {
    await act(async () => { root?.render(<AuthProvider><Probe /></AuthProvider>) })
    expect(probe.current).toMatchObject({ schoolSelectionRequired: true, schools, accessDenied: false })
    createSession.mockResolvedValueOnce(sessionFor('csg'))
    await act(async () => { await expect(probe.current?.selectSchool?.('csg')).resolves.toBe(true) })
    expect(probe.current?.schoolSlug).toBe('csg')
    expect(createSession).toHaveBeenLastCalledWith({ forceTokenRefresh: false, schoolSlug: 'csg', signal: expect.any(AbortSignal) })
    expect(localStorage.getItem(rememberKey)).toBe('csg')

    getMySchools.mockResolvedValueOnce({ data: { schools: [{ id: 1, slug: 'csg' }, { id: 3, slug: 'another-school' }] } })
    createSession.mockResolvedValueOnce({ data: null, status: 403, errorCode: 'school_access_required', error: 'Membership removed' })
    await act(async () => { await expect(probe.current?.selectSchool?.('example-school')).rejects.toThrow('Membership removed') })
    expect(probe.current?.schoolSlug).toBe('csg')
    expect(probe.current?.user?.id).toBe(41)
    expect(localStorage.getItem(rememberKey)).toBe('csg')

    expect(getMySchools).toHaveBeenCalledOnce()
    expect(probe.current?.schools?.map(({ slug }) => slug)).toEqual(['csg', 'another-school'])
    createSession.mockResolvedValueOnce(sessionFor('another-school'))
    await act(async () => { await expect(probe.current?.selectSchool?.('another-school')).resolves.toBe(true) })
    expect(probe.current?.schoolSlug).toBe('another-school')
    expect(localStorage.getItem(rememberKey)).toBe('another-school')
    expect(localStorage.getItem(legacyCache)).toBe('legacy CSG cache')

    createSession.mockResolvedValueOnce({ data: null, status: 403, errorCode: 'school_access_required' }).mockResolvedValueOnce(selectionRequired)
    await act(async () => { await probe.current?.syncSession() })
    expect(createSession).toHaveBeenLastCalledWith({ forceTokenRefresh: false, schoolSlug: null, signal: expect.any(AbortSignal) })
    expect(probe.current).toMatchObject({ schoolSelectionRequired: true, schools, accessDenied: false })
    expect(localStorage.getItem(rememberKey)).toBeNull()
  } finally {
    localStorage.removeItem(legacyCache)
    localStorage.removeItem(rememberKey)
  }
})

it.each(['sign-out', 'access revocation'])('clears every response cache for the Clerk account on %s', async (event) => {
  const keys = ['', ':school:other:role:student', ':school:example:role:student'].map(scope => `csg-api-cache:clerk:clerk-user${scope}:/api/v1/dashboard`)
  const other = 'csg-api-cache:clerk:another-user:school:example:role:student:/api/v1/dashboard'
  const rememberKey = 'csg-learn:school-selection:clerk-user'
  const probe = { current: null as ReturnType<typeof useAuthContext> | null }
  function Probe() {
    const auth = useAuthContext()
    useEffect(() => { probe.current = auth }, [auth])
    return null
  }
  const data = {
    user: { id: 41, role: 'student' }, enrollments: [],
    schools: [{ slug: 'csg' }, { slug: 'example' }], school: { slug: 'example' },
  }
  if (event === 'sign-out') {
    authState.signOut = async () => {
      for (const key of keys) expect(localStorage.getItem(key)).toBeNull()
    }
  }
  createSession.mockResolvedValueOnce({ data })
  localStorage.setItem(rememberKey, 'example')
  const roleKey = 'csg-api-cache-role:clerk:clerk-user'
  localStorage.setItem(roleKey, 'student')
  for (const key of [...keys, other]) localStorage.setItem(key, 'cached')
  root = createRoot(document.createElement('div'))
  const app = () => <AuthProvider><Probe /></AuthProvider>
  try {
    await act(async () => root?.render(app()))
    expect(probe.current?.schoolSlug).toBe('example')
    for (const key of keys) expect(localStorage.getItem(key)).toBe('cached')
    if (event === 'sign-out') {
      await act(async () => { await probe.current?.signOut?.() })
      authState.isSignedIn = false
      await act(async () => root?.render(app()))
    } else {
      createSession.mockResolvedValueOnce({ data: null, status: 403, errorCode: 'account_archived' })
      await act(async () => { await probe.current?.syncSession() })
      expect(probe.current?.accessDenied).toBe(true)
    }
    for (const key of keys) expect(localStorage.getItem(key)).toBeNull()
    expect(localStorage.getItem(other)).toBe('cached')
    expect(localStorage.getItem(roleKey)).toBeNull()
  } finally {
    for (const key of [...keys, other, roleKey, rememberKey]) localStorage.removeItem(key)
  }
})

it('clears the entire account namespace and role marker after a school switch and sign-out', async () => {
  const scope = 'clerk:clerk-user'
  const prefix = `csg-api-cache:${scope}:`
  const roleKey = `csg-api-cache-role:${scope}`
  const suffix = ':/api/v1/dashboard'
  const legacyKey = prefix + '/api/v1/dashboard'
  const staffKey = prefix + 'school:example:role:instructor' + suffix
  const otherSchoolKey = prefix + 'school:elsewhere:role:student' + suffix
  const outdatedKey = prefix + 'school:example' + suffix
  const unrelatedKey = 'csg-api-cache:clerk:unrelated:/api/v1/dashboard'
  const schools = [{ slug: 'csg' }, { slug: 'example' }]
  const probe = { current: null as ReturnType<typeof useAuthContext> | null }
  function Probe() {
    const auth = useAuthContext()
    useEffect(() => { probe.current = auth }, [auth])
    return null
  }
  const session = (slug: string, role: string) => ({
    data: { user: { id: 41, role }, enrollments: [], schools, school: { slug } },
  })
  createSession.mockResolvedValueOnce(session('csg', 'student')).mockResolvedValueOnce(session('example', 'instructor'))
  authState.signOut = vi.fn(async () => {
    expect(Object.keys(localStorage).filter(key => key.startsWith(prefix))).toEqual([])
    expect(localStorage.getItem(roleKey)).toBeNull()
    expect(localStorage.getItem(unrelatedKey)).toBe('cached')
  })
  root = createRoot(document.createElement('div'))
  await act(async () => root?.render(<AuthProvider><Probe /></AuthProvider>))
  expect(localStorage.getItem(roleKey)).toBe('student')
  localStorage.setItem(legacyKey, 'cached')
  await act(async () => { await expect(probe.current?.selectSchool?.('example')).resolves.toBe(true) })
  expect(setApiCacheScope).toHaveBeenLastCalledWith(`${scope}:school:example:role:instructor`)
  expect(localStorage.getItem(legacyKey)).toBe('cached')
  for (const key of [staffKey, otherSchoolKey, outdatedKey, unrelatedKey]) localStorage.setItem(key, 'cached')
  await act(async () => { await probe.current?.signOut?.() })
  expect(authState.signOut).toHaveBeenCalledOnce()
})

it('closes the old Cable connection on school switch and the new one on sign-out', async () => {
  const schools = [{ id: 1, slug: 'csg' }, { id: 2, slug: 'example-school' }]
  const sessionFor = (slug: string) => ({
    data: { user: { id: 41, role: 'student' }, enrollments: [], schools, school: { slug } },
  })
  const probe = { current: null as ReturnType<typeof useAuthContext> | null }
  function Probe() {
    const auth = useAuthContext()
    useEffect(() => { probe.current = auth }, [auth])
    return null
  }

  const sockets: Array<{ url: string; close: ReturnType<typeof vi.fn> }> = []
  vi.stubGlobal('WebSocket', class extends EventTarget {
    close = vi.fn()
    constructor(url: string) {
      super()
      sockets.push({ url, close: this.close })
    }
  })
  try {
    authState.signOut = vi.fn().mockResolvedValue(undefined)
    createSession.mockResolvedValueOnce(sessionFor('csg')).mockResolvedValueOnce(sessionFor('example-school'))
    createCableToken
      .mockResolvedValueOnce({ data: { token: 'csg-token', expires_in: 90 } })
      .mockResolvedValueOnce({ data: { token: 'example-token', expires_in: 90 } })

    root = createRoot(document.createElement('div'))
    await act(async () => { root?.render(<AuthProvider><Probe /></AuthProvider>) })
    await subscribeToUserMessages(vi.fn())
    expect(sockets[0].url).toContain('token=csg-token')

    await act(async () => { await expect(probe.current?.selectSchool?.('example-school')).resolves.toBe(true) })
    expect(sockets[0].close).toHaveBeenCalledOnce()
    expect(setApiSchoolSlug).toHaveBeenLastCalledWith('example-school')

    await subscribeToUserMessages(vi.fn())
    expect(sockets[1].url).toContain('token=example-token')
    await act(async () => { await probe.current?.signOut?.() })
    expect(sockets[1].close).toHaveBeenCalledOnce()
    expect(authState.signOut).toHaveBeenCalledOnce()
  } finally {
    resetRealtimeConnection()
    createCableToken.mockReset()
    vi.unstubAllGlobals()
  }
})

it('falls back to read-only GET /api/v1/session on 503 maintenance and preserves grading and lesson drafts', async () => {
  const probe = { current: null as ReturnType<typeof useAuthContext> | null }
  function Probe() {
    const auth = useAuthContext()
    useEffect(() => { probe.current = auth }, [auth])
    return null
  }

  localStorage.setItem(GRADING_DRAFT_VIEWER_KEY, '41')
  writeGradingDraft(41, {
    submissionId: 99,
    baseUpdatedAt: '2026-12-01T00:00:00Z',
    attemptKey: 'u5:10',
    attemptNumber: 1,
    feedback: 'Unsaved review',
    criteria: {},
    selectedGrade: 'A',
    gradeSource: 'manual',
    overrideReason: '',
  }, gradingDraftGeneration())
  writeLocalDraft(localDraftKey(41, 12), {
    savedAt: Date.now(),
    baseUpdatedAt: '2026-12-01T00:00:00Z',
    draft: { title: 'Draft lesson', required: true, release_day: 1, blocks: [], removed_block_ids: [], alignments: [] },
  }, localDraftGeneration())

  createSession.mockResolvedValueOnce({
    data: null,
    error: "We're doing scheduled maintenance.",
    errorCode: 'maintenance',
    status: 503,
  })
  getSession.mockResolvedValueOnce({
    data: {
      user: { id: 41, role: 'instructor', is_staff: true, is_admin: false },
      enrollments: [],
    },
    error: null,
    status: 200,
  })

  root = createRoot(document.createElement('div'))
  await act(async () => { root?.render(<AuthProvider><Probe /></AuthProvider>) })

  expect(getSession).toHaveBeenCalledOnce()
  expect(probe.current?.user?.id).toBe(41)
  expect(probe.current?.accessDenied).toBe(false)
  expect(localStorage.getItem(gradingDraftKey(41, 99))).not.toBeNull()
  expect(localStorage.getItem(localDraftKey(41, 12))).not.toBeNull()
})

describe("Hafa Code's attached code in page memory", () => {
  // The code index.html's first script kept, moved into page memory as main.tsx does.
  function holdCode() {
    ;(window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL] = { lesson: '42', block: '8', payload: 'z.CANARY7f3a', loadedAt: Date.now() }
    takeHintHandoff()
  }
  const renderProvider = async () => {
    await act(async () => {
      root?.render(<AuthProvider><SessionProbe onUser={() => undefined} /></AuthProvider>)
    })
  }
  afterEach(() => handoffMemory.discard())

  it('is dropped when another account signs in, and on sign-out', async () => {
    createSession.mockResolvedValue({ data: { user: { id: 41, role: 'student' }, enrollments: [] }, error: null })
    container = document.createElement('div')
    root = createRoot(container)
    holdCode()
    await renderProvider()
    expect(handoffMemory.holding()).toBe(true)

    authState.clerkUserId = 'other-clerk-user'
    createSession.mockResolvedValue({ data: { user: { id: 42, role: 'student' }, enrollments: [] }, error: null })
    await renderProvider()
    expect(handoffMemory.holding()).toBe(false)

    holdCode()
    await renderProvider()
    expect(handoffMemory.holding()).toBe(true)
    authState.isSignedIn = false
    authState.clerkUserId = ''
    await renderProvider()
    expect(handoffMemory.holding()).toBe(false)
  })

  it('is dropped whenever the signed-in account is an observer, acknowledged or not', async () => {
    for (const accepted of [false, true]) {
      createSession.mockResolvedValue({ data: { user: { id: 7, role: 'observer', observer_acknowledgement: { version: 'v1', accepted } }, enrollments: [] }, error: null })
      container = document.createElement('div')
      root = createRoot(container)
      holdCode()
      await renderProvider()
      expect(handoffMemory.holding()).toBe(false)
      act(() => root?.unmount())
      root = null
      container.remove()
    }
  })
})
