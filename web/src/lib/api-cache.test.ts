// @vitest-environment jsdom

import { afterEach, describe, expect, it, vi } from 'vitest'
import { api, clearApiCacheForAccount, setApiCacheScope, setAuthTokenGetter } from './api'

const lessonCacheKey = 'csg-api-cache:staff:9:/api/v1/lessons/42'

function unavailableFetch() {
  return vi.fn().mockResolvedValue({
    ok: false,
    status: 503,
    json: async () => ({ error: 'Unavailable' }),
  })
}

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  localStorage.clear()
  setApiCacheScope(null)
  setAuthTokenGetter(async () => null)
})

describe('lesson response cache compatibility', () => {
  it('sends the student preview selector only for a school-scoped session', async () => {
    setAuthTokenGetter(async () => 'token')
    const fetchMock = vi.fn().mockResolvedValue({ ok: true, status: 200, text: async () => '{}' })
    vi.stubGlobal('fetch', fetchMock)
    setApiCacheScope('clerk:csg-staff', 'admin', false)
    await api.getLesson(42, 7, { view: 'student' })
    expect(fetchMock).toHaveBeenLastCalledWith(expect.stringMatching(/\/lessons\/42\?cohort_id=7$/), expect.not.objectContaining({ cache: 'no-store' }))

    setApiCacheScope('clerk:csg-staff', 'admin', true)
    await api.getLesson(42, 7, { view: 'student' })
    expect(fetchMock).toHaveBeenLastCalledWith(expect.stringMatching(/\/lessons\/42\?cohort_id=7&view=student$/), expect.objectContaining({ cache: 'no-store' }))
  })

  it('ignores legacy cached lessons that cannot support guarded editing', async () => {
    vi.useFakeTimers()
    setApiCacheScope('staff:9')
    localStorage.setItem(lessonCacheKey, JSON.stringify({
      data: { lesson: { id: 42, title: 'Legacy lesson' } },
      savedAt: Date.now(),
    }))
    vi.stubGlobal('fetch', unavailableFetch())

    const resultPromise = api.getLesson(42)
    await vi.runAllTimersAsync()
    const result = await resultPromise

    expect(result).toMatchObject({ data: null, error: 'Unavailable', status: 503 })
    expect(result.fromCache).toBeUndefined()
  })

  it('retains current cached lessons as an offline fallback', async () => {
    vi.useFakeTimers()
    setApiCacheScope('staff:9')
    const cachedLesson = {
      lesson: {
        id: 42,
        title: 'Current lesson',
        updated_at: '2026-09-12T10:15:00.123456Z',
      },
    }
    localStorage.setItem(lessonCacheKey, JSON.stringify({ data: cachedLesson, savedAt: Date.now() }))
    vi.stubGlobal('fetch', unavailableFetch())

    const resultPromise = api.getLesson(42)
    await vi.runAllTimersAsync()
    const result = await resultPromise

    expect(result.data).toEqual(cachedLesson)
    expect(result.fromCache).toBe(true)
  })

  it('serves a cached CSG lesson on 503 when storage quota prevents recording the role', async () => {
    vi.useFakeTimers()
    setAuthTokenGetter(async () => 'token')
    const scope = 'clerk:csg-learner'
    const cachedLesson = { lesson: { id: 42, title: 'Saved lesson', updated_at: '2026-11-29T10:00:00Z' } }
    localStorage.setItem(`csg-api-cache:${scope}:/api/v1/lessons/42`, JSON.stringify({ data: cachedLesson, savedAt: Date.now() }))
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new DOMException('Storage is full', 'QuotaExceededError')
    })
    setApiCacheScope(scope, 'student')
    expect(localStorage.getItem(`csg-api-cache-role:${scope}`)).toBeNull()
    vi.stubGlobal('fetch', unavailableFetch())

    const resultPromise = api.getLesson(42)
    await vi.runAllTimersAsync()
    expect(await resultPromise).toMatchObject({ data: cachedLesson, fromCache: true })
  })

  it('clears only the signed-out account’s role marker and cached lesson', () => {
    setApiCacheScope('clerk:csg-learner', 'student')
    setApiCacheScope('clerk:csg-other', 'instructor')
    localStorage.setItem('csg-api-cache:clerk:csg-learner:/api/v1/lessons/42', 'cached lesson')

    clearApiCacheForAccount('csg-learner')

    expect(localStorage.getItem('csg-api-cache-role:clerk:csg-learner')).toBeNull()
    expect(localStorage.getItem('csg-api-cache:clerk:csg-learner:/api/v1/lessons/42')).toBeNull()
    expect(localStorage.getItem('csg-api-cache-role:clerk:csg-other')).toBe('instructor')
  })
})

describe('GitHub connection status never uses the offline cache', () => {
  it.each([
    ['getGithubAppInstallations', '/api/v1/cohorts/1/github_app_installations'],
    ['getGithubRepositoryBindings', '/api/v1/enrollments/1/github_repository_bindings'],
  ] as const)('%s bypasses old cached status and never caches a live response', async (method, endpoint) => {
    vi.useFakeTimers()
    setApiCacheScope('staff:9')
    setAuthTokenGetter(async () => 'synthetic')
    const fetchMock = vi.fn().mockResolvedValueOnce({ ok: true, status: 200, text: async () => JSON.stringify({ installations: [] }) })
    vi.stubGlobal('fetch', fetchMock)
    await api[method](1)
    const key = `csg-api-cache:staff:9:${endpoint}`
    expect(localStorage.getItem(key)).toBeNull()
    localStorage.setItem(key, JSON.stringify({ data: { stale: true }, savedAt: Date.now() }))
    fetchMock.mockResolvedValue({ ok: false, status: 503, json: async () => ({ error: 'Unavailable' }) })
    const failed = api[method](1)
    await vi.runAllTimersAsync()
    expect(await failed).toMatchObject({ data: null, error: 'Unavailable' })
    expect((await failed).fromCache).toBeUndefined()
    expect(fetchMock.mock.calls.every(([, options]) => options.cache === 'no-store')).toBe(true)
  })
})

describe('staff answer-key and demotion cache isolation', () => {
  it('never caches staff lesson solutions/answer keys or serves them on 503 after demotion to student', async () => {
    vi.useFakeTimers()
    setAuthTokenGetter(async () => 'token')
    setApiCacheScope('clerk:user-demoted:school:actualize:role:admin')

    const staffLesson = {
      lesson: {
        id: 42,
        title: 'Loops',
        updated_at: '2026-11-29T10:00:00.000000Z',
        content_blocks: [
          { id: 1, block_type: 'exercise', solution: 'SECRET_SOLUTION' },
          {
            id: 2,
            block_type: 'checkpoint',
            knowledge_check: {
              id: 5,
              prompt: 'Pick one',
              options: ['A', 'B'],
              correct_option: 0,
              explanation: 'SECRET_EXPLANATION',
              learning_objective_id: 9,
            },
          },
        ],
      },
    }

    // Even if a proxy stripped Cache-Control or if Cache-Control: no-store is present,
    // staff-only payloads must never be persisted.
    const fetchMock = vi.fn()
      .mockResolvedValueOnce({
        ok: true,
        status: 200,
        headers: new Headers({ 'Cache-Control': 'no-store' }),
        text: async () => JSON.stringify(staffLesson),
      })
      .mockResolvedValueOnce({
        ok: true,
        status: 200,
        headers: new Headers(),
        text: async () => JSON.stringify(staffLesson),
      })
      .mockResolvedValue({
        ok: false,
        status: 503,
        json: async () => ({ error: 'Unavailable' }),
      })
    vi.stubGlobal('fetch', fetchMock)

    await api.getLesson(42)
    await api.getLesson(42)
    expect(Object.keys(localStorage).filter((k) => k.startsWith('csg-api-cache:'))).toEqual([])

    // A staff-shaped payload under a non-CSG student key is rejected on fallback.
    setApiCacheScope('clerk:user-demoted:school:actualize:role:student')
    const studentKey = 'csg-api-cache:clerk:user-demoted:school:actualize:role:student:/api/v1/lessons/42'
    localStorage.setItem(studentKey, JSON.stringify({ data: staffLesson, savedAt: Date.now() }))

    const refetchedPromise = api.getLesson(42)
    await vi.runAllTimersAsync()
    const refetched = await refetchedPromise

    expect(refetched).toMatchObject({ data: null, error: 'Unavailable', status: 503 })
    expect(refetched.fromCache).toBeUndefined()
    expect(localStorage.getItem(studentKey)).toBeNull()
    expect(JSON.stringify(refetched)).not.toContain('SECRET_SOLUTION')
    expect(JSON.stringify(refetched)).not.toContain('SECRET_EXPLANATION')
  })

  it('writes the legacy CSG staff payload unchanged and discards a late cache write after demotion', async () => {
    vi.useFakeTimers()
    setAuthTokenGetter(async () => 'token')
    const scope = 'clerk:csg-staff'
    const key = `csg-api-cache:${scope}:/api/v1/lessons/42`
    const staffLesson = { lesson: { id: 42, updated_at: '2026-11-29T10:00:00Z', content_blocks: [{ solution: 'staff answer' }] } }
    const success = { ok: true, status: 200, headers: new Headers(), text: async () => JSON.stringify(staffLesson) }
    const fetchMock = vi.fn().mockResolvedValueOnce(success)
    vi.stubGlobal('fetch', fetchMock)
    setApiCacheScope(scope, 'instructor')

    await api.getLesson(42)
    expect(localStorage.getItem(key)).toBe(JSON.stringify({ data: staffLesson, savedAt: Date.now() }))

    let completeRequest!: (response: typeof success) => void
    fetchMock.mockReturnValueOnce(new Promise<typeof success>((resolve) => { completeRequest = resolve }))
    const lateStaffRequest = api.getLesson(42)
    await vi.advanceTimersByTimeAsync(0)
    expect(fetchMock).toHaveBeenCalledTimes(2)
    const foreignKey = `csg-api-cache:${scope}:school:actualize:role:student:/api/v1/lessons/42`
    localStorage.setItem(foreignKey, 'separate partition')
    setApiCacheScope(scope, 'student')
    completeRequest(success)
    await lateStaffRequest

    expect(localStorage.getItem(key)).toBeNull()
    expect(localStorage.getItem(foreignKey)).toBe('separate partition')
  })

  it('preserves learner lesson offline cache including post-attempt feedback while keeping staff keys excluded', async () => {
    vi.useFakeTimers()
    setAuthTokenGetter(async () => 'token')
    setApiCacheScope('clerk:learner-1')

    const learnerLesson = {
      lesson: {
        id: 43,
        title: 'Functions',
        updated_at: '2026-11-29T10:00:00.000000Z',
        content_blocks: [
          {
            id: 10,
            block_type: 'checkpoint',
            knowledge_check: {
              id: 7,
              prompt: 'Pick one',
              options: ['A', 'B'],
              attempt_count: 1,
              latest_attempt: {
                id: 99,
                selected_option: 1,
                correct: false,
                correct_option: 0,
                explanation: 'A is right',
              },
            },
          },
        ],
      },
    }

    const fetchMock = vi.fn()
      .mockResolvedValueOnce({
        ok: true,
        status: 200,
        headers: new Headers(),
        text: async () => JSON.stringify(learnerLesson),
      })
      .mockResolvedValue({
        ok: false,
        status: 503,
        json: async () => ({ error: 'Unavailable' }),
      })
    vi.stubGlobal('fetch', fetchMock)

    const live = await api.getLesson(43)
    expect(live.data).toEqual(learnerLesson)

    const fallbackPromise = api.getLesson(43)
    await vi.runAllTimersAsync()
    const fallback = await fallbackPromise
    expect(fallback.fromCache).toBe(true)
    expect(fallback.data).toEqual(learnerLesson)
  })
})
