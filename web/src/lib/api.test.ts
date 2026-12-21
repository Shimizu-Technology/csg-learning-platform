import { afterEach, describe, expect, it, vi } from 'vitest'
import { STUDY_HELPER_TURN_TIMEOUT_MS, api, clearApiCache, setApiCacheScope, setApiSchoolSlug, setAuthTokenGetter } from './api'

function successfulFetch() {
  return vi.fn().mockResolvedValue({
    ok: true,
    status: 200,
    text: async () => '{}',
  })
}

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  setAuthTokenGetter(async () => null)
  setApiCacheScope(null)
  setApiSchoolSlug(null)
})

describe('accessible cohorts bootstrap', () => {
  it.each([500, 401])('recovers from HTTP %i and keeps the school selector', async (status) => {
    vi.useFakeTimers()
    const fetchMock = successfulFetch().mockResolvedValueOnce(Response.json({ error: 'Request failed' }, { status }))
    const getToken = vi.fn(async (forceRefresh?: boolean) => forceRefresh ? 'fresh' : 'cached')
    setAuthTokenGetter(getToken)
    vi.stubGlobal('fetch', fetchMock)
    setApiSchoolSlug('example-school')

    const request = api.getAccessibleCohorts(new AbortController().signal)
    await vi.advanceTimersByTimeAsync(399)
    expect(fetchMock).toHaveBeenCalledOnce()
    setApiSchoolSlug('csg')
    await vi.advanceTimersByTimeAsync(1_000)
    expect(await request).toMatchObject({ status: 200, error: null })
    expect(fetchMock).toHaveBeenCalledTimes(2)
    for (const [, options] of fetchMock.mock.calls) {
      expect(options.headers['X-School-Slug']).toBe('example-school')
    }
    expect(fetchMock.mock.calls[1][1].headers.Authorization).toBe(status === 401 ? 'Bearer fresh' : 'Bearer cached')
  })
})

it('refreshes the session and replays editor video completion after a 401', async () => {
  const fetchMock = successfulFetch().mockResolvedValueOnce(Response.json({ error: 'Unauthorized' }, { status: 401 }))
  setAuthTokenGetter(async () => 'test-token')
  vi.stubGlobal('fetch', fetchMock)

  await expect(api.completeEditorVideoUpload('content_videos/clip.mp4')).resolves.toMatchObject({ error: null })
  expect(fetchMock).toHaveBeenCalledTimes(2)
})

describe('a write stays with the account that made it', () => {
  const token = (sub: string) => `head.${btoa(JSON.stringify({ sub }))}.sig`
  const acceptance = { purchaseTermsVersion: 'current', confirmedAdult: true }
  const unauthorizedOnce = () => {
    vi.useFakeTimers()
    const fetchMock = successfulFetch().mockResolvedValueOnce(Response.json({ error: 'Unauthorized' }, { status: 401 }))
    vi.stubGlobal('fetch', fetchMock)
    return fetchMock
  }

  it.each([
    ['known session', 'clerk:user_a', 'clerk:user_b', token('user_a'), token('user_b')],
    ['buyer without a session', null, null, token('user_a'), token('user_b')],
    ['unreadable token', 'clerk:user_a', 'clerk:user_b:school:other:role:student', 'opaque', 'opaque'],
    ['token that changes before the page does', 'clerk:user_a', 'clerk:user_a', token('user_a'), token('user_b')],
  ])('does not resend purchase consent as the next account (%s)', async (_name, before, after, first, second) => {
    const fetchMock = unauthorizedOnce()
    let current = first
    setApiCacheScope(before)
    setAuthTokenGetter(async () => current)
    const request = api.startCourseCheckout(13, acceptance)
    await vi.advanceTimersByTimeAsync(300)
    expect(fetchMock).toHaveBeenCalledOnce()
    current = second
    setApiCacheScope(after)
    await vi.advanceTimersByTimeAsync(2_000)
    expect(await request).toMatchObject({ data: null, error: 'Request canceled' })
    expect(fetchMock).toHaveBeenCalledOnce()
  })

  it('does not send a first try that waited for the next account’s token', async () => {
    const fetchMock = successfulFetch()
    vi.stubGlobal('fetch', fetchMock)
    let answer: (value: string) => void = () => {}
    setApiCacheScope('clerk:user_a')
    setAuthTokenGetter(() => new Promise(resolve => { answer = resolve }))
    const request = api.startCourseCheckout(13, acceptance)
    setApiCacheScope('clerk:user_b')
    answer(token('user_b'))
    expect(await request).toMatchObject({ error: 'Request canceled' })
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('still retries for the same account, even after its school loads', async () => {
    const fetchMock = unauthorizedOnce()
    setApiCacheScope('clerk:user_a')
    setAuthTokenGetter(async () => token('user_a'))
    const request = api.startCourseCheckout(13, acceptance)
    await vi.advanceTimersByTimeAsync(300)
    setApiCacheScope('clerk:user_a:school:other:role:student')
    await vi.advanceTimersByTimeAsync(2_000)
    expect(await request).toMatchObject({ error: null, status: 200 })
    expect(fetchMock).toHaveBeenCalledTimes(2)
  })
})

describe('course-scoped response cache', () => {
  it('does not cache error-shaped dashboard or resources payloads with cohort query strings', async () => {
    const stored = new Map<string, string>()
    vi.stubGlobal('localStorage', {
      getItem: (key: string) => stored.get(key) ?? null,
      setItem: (key: string, value: string) => stored.set(key, value),
      removeItem: (key: string) => stored.delete(key),
    })
    setApiCacheScope('course-cache-test')
    setAuthTokenGetter(async () => 'test-token')
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue({
      ok: true,
      status: 200,
      text: async () => JSON.stringify({ error: 'Unavailable' }),
    }))

    await api.getDashboard(42)
    await api.getResources(42)

    expect(stored.size).toBe(0)
  })

  it('fetches cohort release communications with cache no-store and never writes to localStorage', async () => {
    const stored = new Map<string, string>()
    vi.stubGlobal('localStorage', {
      getItem: (key: string) => stored.get(key) ?? null,
      setItem: (key: string, value: string) => stored.set(key, value),
      removeItem: (key: string) => stored.delete(key),
    })
    setApiCacheScope('staff-cache-test')
    setAuthTokenGetter(async () => 'test-token')
    const fetchMock = vi.fn().mockResolvedValue({
      ok: true,
      status: 200,
      text: async () => JSON.stringify({ release_communications: { cohort_id: 4 } }),
    })
    vi.stubGlobal('fetch', fetchMock)

    const result = await api.getCohortReleaseCommunications(4)
    expect(result.error).toBeNull()
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringMatching(/\/api\/v1\/cohorts\/4\/release_communications$/),
      expect.objectContaining({ cache: 'no-store' }),
    )
    expect(stored.size).toBe(0)
  })
})

describe('GitHub organization access timeout', () => {
  it('accepts a successful lookup after the normal 12-second request limit', async () => {
    vi.useFakeTimers()
    const fetchMock = vi.fn().mockImplementation((_url: string, options: RequestInit) => new Promise((resolve, reject) => {
      const timer = setTimeout(() => resolve({ ok: true, status: 200, text: async () => JSON.stringify({ organization: 'alumni', statuses: {} }) }), 13_000)
      options.signal?.addEventListener('abort', () => {
        clearTimeout(timer)
        reject(new DOMException('The request was aborted', 'AbortError'))
      }, { once: true })
    }))
    vi.stubGlobal('fetch', fetchMock)

    const request = api.getCohortGithubAccess(4)
    await vi.advanceTimersByTimeAsync(13_000)

    expect(await request).toEqual({ data: { organization: 'alumni', statuses: {} }, error: null, status: 200 })
    expect(fetchMock).toHaveBeenCalledOnce()
  })
})

describe('curriculum copy timeout', () => {
  function slowFetch(resolveAfterMs: number) {
    return vi.fn().mockImplementation((_url: string, options: RequestInit) => new Promise((resolve, reject) => {
      const timer = setTimeout(() => resolve({ ok: true, status: 201, text: async () => JSON.stringify({ curriculum_copy: { id: 9 } }) }), resolveAfterMs)
      options.signal?.addEventListener('abort', () => {
        clearTimeout(timer)
        reject(new DOMException('The request was aborted', 'AbortError'))
      }, { once: true })
    }))
  }

  it('waits past the normal 12-second limit for a large copy', async () => {
    vi.useFakeTimers()
    vi.stubGlobal('fetch', slowFetch(20_000))

    const request = api.copyCurriculumForCohort(3, 1)
    await vi.advanceTimersByTimeAsync(20_000)

    expect(await request).toMatchObject({ data: { curriculum_copy: { id: 9 } }, error: null, status: 201 })
  })

  it('gives up after 30 seconds, without sending the copy again', async () => {
    vi.useFakeTimers()
    const fetchMock = slowFetch(60_000)
    vi.stubGlobal('fetch', fetchMock)

    const request = api.copyCurriculumForCohort(3, 1)
    await vi.advanceTimersByTimeAsync(29_000)
    expect(fetchMock).toHaveBeenCalledOnce()
    await vi.advanceTimersByTimeAsync(1_000)

    expect(await request).toMatchObject({ data: null, error: expect.stringContaining('timed out') })
    expect(fetchMock).toHaveBeenCalledOnce()
  })
})

describe('message API wire format', () => {
  it('explicitly opts into thread windows even without an anchor or limit', async () => {
    const fetchMock = successfulFetch()
    vi.stubGlobal('fetch', fetchMock)
    await api.getMessageThread(17)
    await api.getMessageThread(17, { around_message_id: undefined, message_limit: 80 })
    await api.getMessageThread(17, { after_message_id: 81 })
    expect(fetchMock.mock.calls.map(([url]) => String(url))).toEqual([
      expect.stringMatching(/\/messages\/17\/thread\?window=1$/),
      expect.stringMatching(/\/messages\/17\/thread\?window=1&message_limit=80$/),
      expect.stringMatching(/\/messages\/17\/thread\?window=1&after_message_id=81$/),
    ])
  })

  it('bounds conversation reads to the message actually viewed', async () => {
    const fetchMock = successfulFetch()
    vi.stubGlobal('fetch', fetchMock)

    await api.markChannelRead(12, 90)
    await api.markDirectConversationRead(34, 80)

    expect(fetchMock.mock.calls.map(([url, options]) => ({ url: String(url), body: JSON.parse(String(options?.body)) }))).toEqual([
      { url: expect.stringMatching(/\/api\/v1\/channels\/12\/read$/), body: { message_id: 90 } },
      { url: expect.stringMatching(/\/api\/v1\/direct_conversations\/34\/read$/), body: { message_id: 80 } },
    ])
  })

  it('adds before_message_id only when channel and DM history requests include it', async () => {
    const fetchMock = successfulFetch()
    vi.stubGlobal('fetch', fetchMock)

    await api.getChannel(12)
    await api.getChannel(12, { before_message_id: 90 })
    await api.getChannel(12, { after_message_id: 91 })
    await api.getDirectConversation(34)
    await api.getDirectConversation(34, { before_message_id: 80 })
    await api.getDirectConversation(34, { after_message_id: 81 })

    expect(fetchMock.mock.calls.map(([url]) => String(url))).toEqual([
      expect.stringMatching(/\/api\/v1\/channels\/12$/),
      expect.stringMatching(/\/api\/v1\/channels\/12\?before_message_id=90$/),
      expect.stringMatching(/\/api\/v1\/channels\/12\?after_message_id=91$/),
      expect.stringMatching(/\/api\/v1\/direct_conversations\/34$/),
      expect.stringMatching(/\/api\/v1\/direct_conversations\/34\?before_message_id=80$/),
      expect.stringMatching(/\/api\/v1\/direct_conversations\/34\?after_message_id=81$/),
    ])
  })

  it('includes client_message_id only when channel and DM sends provide it', async () => {
    const fetchMock = successfulFetch()
    vi.stubGlobal('fetch', fetchMock)

    await api.createMessage(12, { body: 'Channel without ID' })
    await api.createMessage(12, { body: 'Channel with ID', client_message_id: 'channel-client-id' })
    await api.createDirectMessage(34, { body: 'DM without ID' })
    await api.createDirectMessage(34, { body: 'DM with ID', client_message_id: 'dm-client-id' })

    expect(fetchMock.mock.calls.map(([, options]) => JSON.parse(String(options?.body)))).toEqual([
      { body: 'Channel without ID' },
      { body: 'Channel with ID', client_message_id: 'channel-client-id' },
      { body: 'DM without ID' },
      { body: 'DM with ID', client_message_id: 'dm-client-id' },
    ])
  })
})

describe('browser push preference API', () => {
  it('patches the account browser preference and returns its delivery state', async () => {
    const response = {
      web_push_notifications_enabled: false,
      active_subscription_count: 2,
    }
    const fetchMock = vi.fn().mockResolvedValue({
      ok: true,
      status: 200,
      text: async () => JSON.stringify(response),
    })
    vi.stubGlobal('fetch', fetchMock)

    const result = await api.updateWebPushNotifications(false)

    expect(fetchMock).toHaveBeenCalledOnce()
    expect(String(fetchMock.mock.calls[0][0])).toMatch(/\/api\/v1\/push_subscriptions\/web_preferences$/)
    expect(fetchMock.mock.calls[0][1]).toEqual(expect.objectContaining({
      method: 'PATCH',
      body: JSON.stringify({ notifications_enabled: false }),
    }))
    expect(result).toEqual({ data: response, error: null, status: 200 })
  })
})

describe('submission grading API', () => {
  it('sends the exact submission version with every grading write', async () => {
    const fetchMock = successfulFetch()
    vi.stubGlobal('fetch', fetchMock)

    await api.gradeSubmission(42, {
      grade: 'A',
      feedback: 'Ready to ship',
      base_submission_updated_at: '2026-09-06T10:44:12.123456Z',
    })

    expect(fetchMock.mock.calls[0][1]).toEqual(expect.objectContaining({
      method: 'PATCH',
      body: JSON.stringify({
        grade: 'A',
        feedback: 'Ready to ship',
        base_submission_updated_at: '2026-09-06T10:44:12.123456Z',
      }),
    }))
  })
})

describe('curriculum structure API', () => {
  it('sends the exact resource version with every structure update', async () => {
    const fetchMock = successfulFetch()
    vi.stubGlobal('fetch', fetchMock)
    const version = '2026-09-12T01:02:03.123456Z'

    await api.updateLesson(21, { release_day: 9, base_updated_at: version })
    await api.archiveLesson(21, version)
    await api.restoreLesson(21, version)
    await api.updateModule(7, { schedule_days: 'mwf', base_updated_at: version })

    expect(fetchMock.mock.calls.map(([url]) => String(url))).toEqual([
      expect.stringMatching(/\/api\/v1\/lessons\/21$/),
      expect.stringMatching(/\/api\/v1\/lessons\/21\/archive$/),
      expect.stringMatching(/\/api\/v1\/lessons\/21\/restore$/),
      expect.stringMatching(/\/api\/v1\/modules\/7$/),
    ])
    expect(fetchMock.mock.calls.map(([, options]) => options)).toEqual([
      expect.objectContaining({ method: 'PATCH', body: JSON.stringify({ release_day: 9, base_updated_at: version }) }),
      expect.objectContaining({ method: 'PATCH', body: JSON.stringify({ base_updated_at: version }) }),
      expect.objectContaining({ method: 'PATCH', body: JSON.stringify({ base_updated_at: version }) }),
      expect.objectContaining({ method: 'PATCH', body: JSON.stringify({ schedule_days: 'mwf', base_updated_at: version }) }),
    ])
  })
})


describe('course package file transport', () => {
  it('round trips UTF-8 teaching code through both endpoints', async () => {
    const fetchMock = successfulFetch()
    vi.stubGlobal('fetch', fetchMock)
    const teaching = { title: 'Håfa adai — 海', body: 'curl -X DELETE /items/1; SELECT * FROM studies; <script>example</script>' }
    await api.previewCoursePackage(teaching)
    await api.importCoursePackage(teaching)
    for (const [, options] of fetchMock.mock.calls) {
      const wire = JSON.parse(String(options.body))
      expect(Object.keys(wire)).toEqual(['package_base64'])
      const bytes = Uint8Array.from(atob(wire.package_base64), (character) => character.charCodeAt(0))
      expect(JSON.parse(new TextDecoder().decode(bytes))).toEqual(teaching)
    }
  })
})

describe('enrollment-scoped activity requests', () => {
  it('sends the cohort for category and pagination loads', async () => {
    const fetchMock = successfulFetch()
    vi.stubGlobal('fetch', fetchMock)
    await api.getActivityEvents({ user_id: 20, cohort_id: 4, category: 'work', before_id: 10 })
    expect(fetchMock.mock.calls[0][0]).toMatch(/\/activity_events\?user_id=20&cohort_id=4&category=work&before_id=10$/)
  })
})

describe('purchase confirmation cache safety', () => {
  it('never stores purchase status or pending purchases for offline reuse', async () => {
    const stored = new Map<string, string>()
    vi.stubGlobal('localStorage', {
      getItem: (key: string) => stored.get(key) ?? null,
      setItem: (key: string, value: string) => stored.set(key, value),
      removeItem: (key: string) => stored.delete(key),
    })
    setApiCacheScope('purchase-cache-test')
    setAuthTokenGetter(async () => 'test-token')
    const fetchMock = vi.fn().mockResolvedValue({ ok: true, status: 200, text: async () => JSON.stringify({ status: 'fulfilled', purchases: [] }) })
    vi.stubGlobal('fetch', fetchMock)
    await api.getCourseCheckoutStatus(20)
    await api.getPendingCoursePurchases()
    await api.getLearningPlan(21)
    expect(stored.size).toBe(0)
    expect(fetchMock.mock.calls.every(([, options]) => options.cache === 'no-store')).toBe(true)
  })
})

describe('bulk enrollment chunks', () => {
  it('resumes the failed invitation chunk without repeating completed requests and uses 30 seconds', async () => {
    const batches: Array<{ rows: Array<{ email: string }>; dispatch_only: boolean; send_invite: boolean }> = []
    const timers = vi.spyOn(globalThis, 'setTimeout')
    let fail = true
    vi.stubGlobal('fetch', vi.fn().mockImplementation(async (_url, options) => {
      const batch = JSON.parse(options.body)
      batches.push(batch)
      if (batch.dispatch_only && batch.rows[0].email === 'resume3@example.test' && fail) {
        fail = false
        return { ok: false, status: 500, text: async () => JSON.stringify({ error: 'Forced failure' }) }
      }
      return { ok: true, status: 200, text: async () => JSON.stringify({ results: batch.rows.map((r: { email: string }, i: number) => ({ ...r, row: i + 1, status: 'enrolled', invitation_status: batch.dispatch_only ? 'sent' : undefined })) }) }
    }))
    const rows = Array.from({ length: 7 }, (_, i) => ({ email: `resume${i}@example.test` }))
    const first = await api.bulkEnroll(2, rows, true)
    expect(first.resume?.invited).toBe(3)
    const second = await api.bulkEnroll(2, rows, true, undefined, first.resume)
    expect(second.data?.results).toHaveLength(7)
    expect(batches.map(b => [b.rows.length, b.dispatch_only, b.send_invite])).toEqual([[7, false, false], [3, true, true], [3, true, true], [3, true, true], [1, true, true]])
    expect(timers.mock.calls.filter(call => call[1] === 30_000)).toHaveLength(5)
    timers.mockRestore()
  })
  it('sends 60 rows sequentially in 25-row requests and merges row numbers', async () => {
    const sizes: number[] = []
    const fetchMock = vi.fn().mockImplementation(async (_url, options) => {
      const rows = JSON.parse(options.body).rows as Array<{ email: string }>
      sizes.push(rows.length)
      return { ok: true, status: 200, text: async () => JSON.stringify({ results: rows.map((r, i) => ({ ...r, row: i + 1, status: 'enrolled' })) }) }
    })
    vi.stubGlobal('fetch', fetchMock)
    const progress = vi.fn()
    const response = await api.bulkEnroll(2, Array.from({ length: 60 }, (_, i) => ({ email: `synthetic${i}@example.test` })), true, progress)
    expect(sizes).toEqual([25, 25, 10, ...Array(20).fill(3)])
    expect(response.data?.results.map(r => r.row)).toEqual(Array.from({ length: 60 }, (_, i) => i + 1))
    expect(progress).toHaveBeenLastCalledWith(60, 'inviting')
  })
})

it('uses a request-local session selector and exposes the schools in the selection error', async () => {
  const schools = [{ id: 1, slug: 'csg' }, { id: 2, slug: 'other' }]
  const fetchMock = successfulFetch().mockResolvedValueOnce({
    ok: false, status: 403,
    json: async () => ({ error: 'Select a school to continue', code: 'school_selection_required', schools }),
  })
  vi.stubGlobal('fetch', fetchMock)
  setAuthTokenGetter(async () => 'token')
  setApiSchoolSlug('csg')

  expect(await api.createSession({ schoolSlug: 'other' })).toMatchObject({ status: 403, errorCode: 'school_selection_required', schools })
  await api.getProfile()
  expect(fetchMock.mock.calls.map((call) => call[1].headers['X-School-Slug'])).toEqual(['other', 'csg'])
})

it('keeps a late read from restoring the departed school cache', async () => {
  const scope = 'clerk:viewer:school:other'
  const endpoint = '/api/v1/resources'
  const legacyKey = `csg-api-cache:clerk:viewer:${endpoint}`
  const schoolKey = `csg-api-cache:${scope}:${endpoint}`
  const storage = { [legacyKey]: 'CSG', [schoolKey]: 'old other school' }
  vi.stubGlobal('localStorage', storage)
  Object.defineProperties(storage, {
    removeItem: { value: (key: keyof typeof storage) => { delete storage[key] } },
    setItem: { value: (key: keyof typeof storage, value: string) => { storage[key] = value } },
  })
  setApiCacheScope(scope)
  let finish!: () => void
  vi.stubGlobal('fetch', vi.fn().mockImplementation(() => new Promise(resolve => {
    finish = () => resolve({ ok: true, status: 200, text: async () => '{"resources":[]}' })
  })))
  const pending = api.getResources()
  await Promise.resolve()
  clearApiCache(scope)
  setApiCacheScope('clerk:viewer')
  finish()
  await pending
  expect(storage[schoolKey]).toBeUndefined()
  expect(storage[legacyKey]).toBe('CSG')
})

describe('a response whose body stalls after its headers arrive', () => {
  // Headers arrive at once; the body never does, and its read fails only
  // when the request's own signal aborts, as fetch's body streams do.
  function stalledBodyFetch(status = 200, headers: Record<string, string> = {}) {
    const stalled = (signal?: AbortSignal | null) => new Promise<never>((_resolve, reject) => {
      signal?.addEventListener('abort', () => reject(new DOMException('The operation was aborted.', 'AbortError')), { once: true })
    })
    return vi.fn((_url: string, options: RequestInit) => Promise.resolve({
      ok: status < 300,
      status,
      headers: new Headers(headers),
      text: () => stalled(options.signal),
      json: () => stalled(options.signal),
    }))
  }

  it("is canceled by the caller's signal while the body is still being read", async () => {
    const fetchMock = stalledBodyFetch()
    vi.stubGlobal('fetch', fetchMock)
    const controller = new AbortController()

    const request = api.getStudyHelperTurn('turn-1', controller.signal)
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledOnce())
    await Promise.resolve()
    controller.abort()

    await expect(request).resolves.toMatchObject({ data: null, error: 'Request canceled' })
    expect(fetchMock).toHaveBeenCalledOnce()
    expect((fetchMock.mock.calls[0][1] as RequestInit).signal?.aborted).toBe(true)
  })

  it.each([403, 409])("is canceled by the caller's signal while a %i body is still being read", async (status) => {
    const fetchMock = stalledBodyFetch(status)
    vi.stubGlobal('fetch', fetchMock)
    const controller = new AbortController()

    const request = api.sendStudyHelperMessage({ cohort_id: 1, content_block_id: 2, client_request_id: 'turn-3', message: 'Help?' }, controller.signal)
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledOnce())
    await Promise.resolve()
    controller.abort()

    await expect(request).resolves.toMatchObject({ data: null, error: 'Request canceled' })
    await expect(request).resolves.not.toHaveProperty('status')
  })

  it('times out when a non-2xx body never arrives, instead of answering with an empty error', async () => {
    vi.useFakeTimers()
    const fetchMock = stalledBodyFetch(409)
    vi.stubGlobal('fetch', fetchMock)

    const request = api.sendStudyHelperMessage({ cohort_id: 1, content_block_id: 2, client_request_id: 'turn-4', message: 'Help?' })
    await vi.advanceTimersByTimeAsync(STUDY_HELPER_TURN_TIMEOUT_MS + 1)

    await expect(request).resolves.toMatchObject({ data: null, errorKind: 'timeout' })
    expect(fetchMock).toHaveBeenCalledOnce()
  })

  it('reads a maintenance 503 whose body never arrives as maintenance, so sign-in can fall back to the read-only session', async () => {
    vi.useFakeTimers()
    vi.stubGlobal('fetch', stalledBodyFetch(503, { 'X-Maintenance-Mode': 'true' }))

    const request = api.createSession()
    await vi.advanceTimersByTimeAsync(12_001)

    await expect(request).resolves.toMatchObject({ data: null, status: 503, errorCode: 'maintenance' })
  })

  it("is still canceled by the caller's signal while a maintenance 503 body is being read", async () => {
    const fetchMock = stalledBodyFetch(503, { 'X-Maintenance-Mode': 'true' })
    vi.stubGlobal('fetch', fetchMock)
    const controller = new AbortController()

    const request = api.createSession({ signal: controller.signal })
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledOnce())
    await Promise.resolve()
    controller.abort()

    await expect(request).resolves.toMatchObject({ data: null, error: 'Request canceled' })
  })

  it('times out when a plain 503 body never arrives', async () => {
    vi.useFakeTimers()
    vi.stubGlobal('fetch', stalledBodyFetch(503))

    const request = api.createSession()
    await vi.advanceTimersByTimeAsync(12_001)

    await expect(request).resolves.toMatchObject({ data: null, errorKind: 'timeout' })
  })

  it('times out when the body never arrives', async () => {
    vi.useFakeTimers()
    const fetchMock = stalledBodyFetch()
    vi.stubGlobal('fetch', fetchMock)

    const request = api.sendStudyHelperMessage({ cohort_id: 1, content_block_id: 2, client_request_id: 'turn-2', message: 'Help?' })
    await vi.advanceTimersByTimeAsync(STUDY_HELPER_TURN_TIMEOUT_MS + 1)

    await expect(request).resolves.toMatchObject({ data: null, errorKind: 'timeout' })
    expect(fetchMock).toHaveBeenCalledOnce()
  })
})
