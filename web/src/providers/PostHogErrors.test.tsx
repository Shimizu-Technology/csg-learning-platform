// @vitest-environment jsdom
// @vitest-environment-options {"url":"https://learn.codeschoolofguam.com/"}
import { act, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { createBrowserRouter, MemoryRouter, RouterProvider, useLocation } from 'react-router-dom'
import { expect, it, onTestFinished, vi } from 'vitest'
import { AppErrorBoundary, RouteErrorBoundary } from '../components/shared/AppErrorBoundary'
import { api } from '../lib/api'
import { captureSchoolInvitation, clearSchoolInvitation } from '../lib/schoolInvitation'
import { AuthProvider, useAuthContext } from '../contexts/AuthContext'
import { __testing, loadPostHog, withPostHog } from '../lib/posthogClient'
import { PostHogPageView } from './PostHogProvider'

vi.hoisted(() => vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test'))
const clerk = vi.hoisted(() => ({ isLoaded: true, isSignedIn: false, userId: 'viewer' }))
vi.mock('@clerk/clerk-react', () => ({
  useAuth: () => clerk,
  useUser: () => ({ user: null }),
}))

const excluded = '/sign-in?redirect_url=%2Fmessages%3Fschool_slug%3Dactualize'

async function mountPage({ school, failOn, rootBoundary = false }: {
  school?: string
  failOn?: 'session' | 'navigation'
  rootBoundary?: boolean
} = {}) {
  clerk.isLoaded = school !== 'unresolved'
  clerk.isSignedIn = !!school
  if (school) vi.spyOn(api, 'createSession').mockResolvedValue({ data: {
    school: { slug: school }, user: { id: 41, role: 'student' }, enrollments: [],
  } } as never)
  vi.stubEnv('DEV', false)
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
  vi.stubGlobal('requestIdleCallback', () => 1)
  vi.spyOn(console, 'error').mockImplementation(() => {})
  const sdk = {
    init: vi.fn(), identify: vi.fn(), reset: vi.fn(), capture: vi.fn(), captureException: vi.fn(),
    startSessionRecording: vi.fn(), stopSessionRecording: vi.fn(), set_config: vi.fn(),
  }
  __testing.reset(async () => ({ default: sdk as never }))
  const error = new Error('page failed')
  let crash: () => void
  function Page() {
    const [broken, setBroken] = useState(false)
    crash = () => setBroken(true)
    const { user } = useAuthContext()
    const location = useLocation()
    if (broken || (failOn === 'session' && user) || (failOn === 'navigation' && location.pathname !== '/')) throw error
    return <PostHogPageView />
  }
  const router = createBrowserRouter([{
    path: '*',
    element: <Page />,
    errorElement: <RouteErrorBoundary />,
  }])
  const container = document.createElement('div')
  const root = createRoot(container)
  onTestFinished(() => {
    act(() => root.unmount())
    clerk.isLoaded = true
    router.dispose()
    window.history.replaceState(null, '', '/')
    __testing.reset()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    vi.unstubAllEnvs()
  })
  await act(async () => root.render(
    <AppErrorBoundary>
      <AuthProvider>
        {rootBoundary ? <MemoryRouter><Page /></MemoryRouter> : <RouterProvider router={router} />}
      </AuthProvider>
    </AppErrorBoundary>,
  ))
  return {
    sdk, error,
    crash: () => act(() => crash()),
    navigate: (url: string) => act(async () => { await router.navigate(url) }),
    fallback: () => container.querySelector('#app-error-title'),
  }
}

it.each(['route', 'root', 'blocked redirect'])('gates anonymous errors at the %s boundary', async scenario => {
  const { sdk, error, crash, navigate, fallback } = await mountPage({ rootBoundary: scenario === 'root' })
  expect(__testing.queued()).toBe(1)
  if (scenario === 'blocked redirect') window.history.pushState(null, '', excluded)
  crash()
  expect(fallback()).toBeTruthy()
  await loadPostHog()
  if (scenario === 'blocked redirect') {
    expect(sdk.init).not.toHaveBeenCalled()
  } else {
    expect(sdk.startSessionRecording).toHaveBeenCalledOnce()
    expect(sdk.captureException).toHaveBeenCalledExactlyOnceWith(error, expect.objectContaining({ source: 'react_error_boundary' }))
  }
  if (scenario === 'route') {
    await navigate('/dashboard')
    expect(fallback()).toBeNull()
    expect(withPostHog(() => {})).toBe(false)
  }
})

it.each(['/sign-in?school_slug=actualize', excluded, '/dashboard'])('blocks an anonymous import after a root crash and navigation to %s', async destination => {
  window.history.replaceState(null, '', '/sign-in')
  const { sdk, crash } = await mountPage({ rootBoundary: true })
  crash()
  expect(__testing.queued()).toBe(2)
  const loading = loadPostHog()
  window.history.pushState(null, '', destination)
  await loading
  expect(sdk.init).not.toHaveBeenCalled()
  expect(sdk.startSessionRecording).not.toHaveBeenCalled()
  expect(sdk.capture).not.toHaveBeenCalled()
  expect(sdk.captureException).not.toHaveBeenCalled()
  expect(__testing.queued()).toBe(0)
})

it('rechecks the anonymous destination between a queued pageview and root exception', async () => {
  const { sdk, crash } = await mountPage({ rootBoundary: true })
  crash()
  sdk.capture.mockImplementationOnce(() => window.history.pushState(null, '', excluded))
  await loadPostHog()
  expect(sdk.capture).toHaveBeenCalledOnce()
  expect(sdk.captureException).not.toHaveBeenCalled()
  expect(sdk.stopSessionRecording).toHaveBeenCalledOnce()
  expect(__testing.queued()).toBe(0)
  expect(withPostHog(() => {})).toBe(false)
})

it.each(['ready', 'loading'])('reports a confirmed CSG dashboard crash at the root with the SDK %s', async state => {
  window.history.replaceState(null, '', '/dashboard')
  const { sdk, error, crash, fallback } = await mountPage({ rootBoundary: true, school: 'csg' })
  if (state === 'ready') await loadPostHog()
  crash()
  expect(fallback()).toBeTruthy()
  await loadPostHog()
  expect(sdk.identify).toHaveBeenCalledOnce()
  expect(sdk.captureException).toHaveBeenCalledExactlyOnceWith(error, expect.objectContaining({ source: 'react_error_boundary' }))
  expect(sdk.stopSessionRecording).toHaveBeenCalledOnce()
  expect(withPostHog(() => {})).toBe(false)
})

it.each(['/sign-in?school_slug=actualize', '/terms'])('cancels the root SDK import after navigating to %s', async destination => {
  window.history.replaceState(null, '', '/dashboard')
  const { sdk, crash } = await mountPage({ rootBoundary: true, school: 'csg' })
  crash()
  // The fallback removed the route gate. Change the URL before the
  // asynchronous importer resolves, without another React render.
  window.history.pushState(null, '', destination)
  await loadPostHog()
  expect(sdk.init).not.toHaveBeenCalled()
  expect(sdk.identify).not.toHaveBeenCalled()
  expect(sdk.captureException).not.toHaveBeenCalled()
  expect(withPostHog(() => {})).toBe(false)
})

it('rechecks invitation eligibility even when the URL stays the same', async () => {
  window.history.replaceState(null, '', '/sign-in')
  const { sdk, crash } = await mountPage({ rootBoundary: true, school: 'csg' })
  crash()
  window.history.replaceState(null, '', '/sign-in?school=actualize&invite=test')
  captureSchoolInvitation()
  onTestFinished(() => clearSchoolInvitation())
  expect(window.location.search).toBe('')
  await loadPostHog()
  expect(sdk.init).not.toHaveBeenCalled()
  expect(sdk.captureException).not.toHaveBeenCalled()
})

it('drops a root exception if the destination changes between SDK initialization and submission', async () => {
  window.history.replaceState(null, '', '/dashboard')
  const { sdk, crash } = await mountPage({ rootBoundary: true, school: 'csg' })
  sdk.identify.mockImplementationOnce(() => window.history.pushState(null, '', excluded))
  crash()
  await loadPostHog()
  expect(sdk.identify).toHaveBeenCalledOnce()
  expect(sdk.captureException).not.toHaveBeenCalled()
  expect(sdk.reset).toHaveBeenCalledOnce()
  expect(withPostHog(() => {})).toBe(false)
})

it.each(['actualize', 'unresolved', 'csg'])('blocks root reporting for %s on an excluded destination', async school => {
  window.history.replaceState(null, '', '/dashboard')
  const { sdk, crash, fallback } = await mountPage({ rootBoundary: true, school })
  if (school === 'csg') {
    await loadPostHog()
    window.history.pushState(null, '', excluded)
  }
  crash()
  expect(fallback()).toBeTruthy()
  await loadPostHog()
  expect(sdk.captureException).not.toHaveBeenCalled()
  expect(withPostHog(() => {})).toBe(false)
  if (school !== 'csg') expect(sdk.init).not.toHaveBeenCalled()
})

it('reports a first-commit CSG route failure once, after identification', async () => {
  const { sdk, error, fallback } = await mountPage({ school: 'csg', failOn: 'session' })
  expect(fallback()).toBeTruthy()
  expect(__testing.queued()).toBe(1)
  await loadPostHog()
  expect(sdk.identify).toHaveBeenCalledWith('41', { role: 'student' })
  expect(sdk.captureException).toHaveBeenCalledExactlyOnceWith(error, expect.anything())
  expect(sdk.identify).toHaveBeenCalledBefore(sdk.captureException)
})

it('drops a first-commit failure for a different school', async () => {
  const { sdk, fallback } = await mountPage({ school: 'actualize', failOn: 'session' })
  expect(fallback()).toBeTruthy()
  expect(__testing.queued()).toBe(0)
  await loadPostHog()
  expect(sdk.init).not.toHaveBeenCalled()
})

it.each([
  { from: 'CSG', school: 'csg', destination: excluded, allowed: false },
  { from: 'CSG', school: 'csg', destination: '/terms', allowed: true },
  { from: 'anonymous fallback', destination: excluded, allowed: false },
  { from: 'anonymous fallback', destination: '/terms', allowed: true },
  { from: 'anonymous fallback', destination: '/dashboard', allowed: false },
])('checks a failed navigation from $from to $destination', async ({ school, destination, allowed }) => {
  const { sdk, crash, navigate, fallback } = await mountPage({ school, failOn: 'navigation' })
  await loadPostHog()
  if (!school) {
    crash()
    expect(sdk.captureException).toHaveBeenCalledOnce()
    sdk.captureException.mockClear()
  }
  await navigate(destination)
  expect(fallback()).toBeTruthy()
  expect(sdk.captureException).toHaveBeenCalledTimes(allowed ? 1 : 0)
  expect(withPostHog(() => {})).toBe(allowed)
  if (!allowed) expect(sdk.stopSessionRecording).toHaveBeenCalledOnce()
})
