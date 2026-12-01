// @vitest-environment jsdom

import { act, useEffect, useState } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { AuthProvider, useAuthContext } from './AuthContext'
import { api, setApiCacheScope, setAuthTokenGetter } from '../lib/api'

const authState = vi.hoisted(() => ({
  isLoaded: true,
  isSignedIn: true,
  clerkUserId: 'csg-upgrade-user',
}))

vi.mock('@clerk/clerk-react', () => ({
  useAuth: () => ({
    getToken: vi.fn().mockResolvedValue('token'),
    isLoaded: authState.isLoaded,
    isSignedIn: authState.isSignedIn,
    userId: authState.clerkUserId,
    signOut: vi.fn(),
  }),
  useUser: () => ({ user: authState.clerkUserId ? { id: authState.clerkUserId } : null }),
}))

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

let root: Root | null = null
let container: HTMLDivElement | null = null

afterEach(async () => {
  if (root) {
    await act(async () => { root?.unmount() })
    root = null
  }
  container?.remove()
  container = null
  vi.useRealTimers()
  vi.unstubAllGlobals()
  localStorage.clear()
  setApiCacheScope(null)
  setAuthTokenGetter(async () => null)
  authState.isSignedIn = true
  authState.clerkUserId = 'csg-upgrade-user'
})

function FirstLoadProbe() {
  const { user } = useAuthContext()
  const [lessonTitle, setLessonTitle] = useState<string>('')
  const [dashboardReady, setDashboardReady] = useState<string>('')
  const [submission, setSubmission] = useState<string>('')

  useEffect(() => {
    if (!user) return
    void api.getDashboard().then((res) => {
      if (res.data?.dashboard?.enrolled) {
        setDashboardReady(res.fromCache ? 'dashboard-from-cache' : 'dashboard-live')
      } else {
        setDashboardReady('dashboard-missing')
      }
    })
    void api.getLesson(42).then((res) => {
      if (res.data?.lesson?.title) {
        setLessonTitle(`${res.data.lesson.title}${res.fromCache ? ' (cached)' : ''}`)
      } else {
        setLessonTitle('lesson-missing')
      }
    })
    void api.getSubmission(43).then((res) => setSubmission(JSON.stringify(res)))
  }, [user])

  return (
    <div>
      <p data-testid="dashboard">{dashboardReady}</p>
      <p data-testid="lesson">{lessonTitle}</p>
      <p data-testid="submission">{submission}</p>
    </div>
  )
}

describe('AuthProvider + api.ts post-deploy CSG offline fallback upgrade', () => {
  it('renders cached legacy CSG dashboard and lesson when the first post-deploy request returns 503', async () => {
    vi.useFakeTimers()
    const savedAt = Date.now()
    localStorage.setItem(
      'csg-api-cache:clerk:csg-upgrade-user:/api/v1/dashboard',
      JSON.stringify({ data: { dashboard: { enrolled: true, modules: [] } }, savedAt }),
    )
    localStorage.setItem(
      'csg-api-cache:clerk:csg-upgrade-user:/api/v1/lessons/42',
      JSON.stringify({
        data: {
          lesson: {
            id: 42,
            title: 'Offline Loops Lesson',
            updated_at: '2026-11-29T10:00:00.000000Z',
            content_blocks: [{ id: 1, block_type: 'text', body: 'Saved reading' }],
          },
        },
        savedAt,
      }),
    )

    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.endsWith('/api/v1/sessions')) {
        return {
          ok: true,
          status: 200,
          headers: new Headers(),
          text: async () => JSON.stringify({
            user: { id: 10, clerk_id: 'csg-upgrade-user', role: 'student' },
            enrollments: [],
            school: { slug: 'csg', brand: { slug: 'csg' } },
          }),
        }
      }
      return {
        ok: false,
        status: 503,
        headers: new Headers(),
        json: async () => ({ error: 'Temporarily unavailable' }),
      }
    })
    vi.stubGlobal('fetch', fetchMock)

    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)

    await act(async () => {
      root?.render(<AuthProvider><FirstLoadProbe /></AuthProvider>)
      await Promise.resolve()
    })
    await act(async () => {
      await vi.runAllTimersAsync()
    })

    expect(container.querySelector('[data-testid="dashboard"]')?.textContent).toBe('dashboard-from-cache')
    expect(container.querySelector('[data-testid="lesson"]')?.textContent).toBe('Offline Loops Lesson (cached)')
    expect(localStorage.getItem('csg-api-cache-role:clerk:csg-upgrade-user')).toBe('student')
  })

  it.each(['student', 'observer'])('purges a cached grading response before the first 503 fallback for a CSG %s', async (role) => {
    vi.useFakeTimers()
    authState.clerkUserId = 'csg-demoted-user'
    const cacheKey = 'csg-api-cache:clerk:csg-demoted-user:/api/v1/submissions/43'
    const roleKey = 'csg-api-cache-role:clerk:csg-demoted-user'
    localStorage.setItem(roleKey, 'instructor')
    localStorage.setItem(cacheKey, JSON.stringify({
      data: { submission: { id: 43, solution: 'STAFF_GRADING_SOLUTION' } },
      savedAt: Date.now(),
    }))

    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.endsWith('/api/v1/sessions')) {
        return {
          ok: true,
          status: 200,
          headers: new Headers(),
          text: async () => JSON.stringify({
            user: { id: 11, clerk_id: 'csg-demoted-user', role },
            enrollments: [],
            school: { slug: 'csg', brand: { slug: 'csg' } },
          }),
        }
      }
      return {
        ok: false,
        status: 503,
        headers: new Headers(),
        json: async () => ({ error: 'Temporarily unavailable' }),
      }
    })
    vi.stubGlobal('fetch', fetchMock)

    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)

    await act(async () => {
      root?.render(<AuthProvider><FirstLoadProbe /></AuthProvider>)
      await Promise.resolve()
    })
    await act(async () => {
      await vi.runAllTimersAsync()
    })

    const submission = JSON.parse(container.querySelector('[data-testid="submission"]')!.textContent!)
    expect(submission).toMatchObject({ data: null, status: 503 })
    expect(submission.fromCache).toBeUndefined()
    expect(localStorage.getItem(cacheKey)).toBeNull()
    expect(localStorage.getItem(roleKey)).toBe(role)
  })
})
