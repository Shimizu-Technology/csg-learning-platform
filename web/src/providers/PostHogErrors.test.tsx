// @vitest-environment jsdom
// @vitest-environment-options {"url":"https://learn.codeschoolofguam.com/"}
import { act, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { createBrowserRouter, MemoryRouter, RouterProvider } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { AppErrorBoundary, RouteErrorBoundary } from '../components/shared/AppErrorBoundary'
import { AuthProvider } from '../contexts/AuthContext'
import { __testing, loadPostHog, withPostHog } from '../lib/posthogClient'
import { PostHogPageView } from './PostHogProvider'

vi.hoisted(() => vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test'))
vi.mock('@clerk/clerk-react', () => ({
  useAuth: () => ({ isLoaded: true, isSignedIn: false }),
  useUser: () => ({ user: null }),
}))

it.each(['route', 'root', 'blocked redirect'])('gates anonymous errors at the %s boundary', async scenario => {
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
  vi.stubGlobal('requestIdleCallback', () => 1)
  vi.spyOn(console, 'error').mockImplementation(() => {})
  const sdk = {
    init: vi.fn(), reset: vi.fn(), capture: vi.fn(), captureException: vi.fn(),
    stopSessionRecording: vi.fn(), set_config: vi.fn(),
  }
  __testing.reset(async () => ({ default: sdk as never }))
  const error = new Error('page failed')
  let crash: () => void
  function Page() {
    const [broken, setBroken] = useState(false)
    crash = () => setBroken(true)
    if (broken) throw error
    return <PostHogPageView />
  }
  const router = createBrowserRouter([{
    path: '*',
    element: <Page />,
    errorElement: <RouteErrorBoundary />,
  }])
  const container = document.createElement('div')
  const root = createRoot(container)
  try {
    await act(async () => root.render(
      <AppErrorBoundary>
        <AuthProvider>
          {scenario === 'root' ? <MemoryRouter><Page /></MemoryRouter> : <RouterProvider router={router} />}
        </AuthProvider>
      </AppErrorBoundary>,
    ))
    expect(__testing.queued()).toBe(1)
    if (scenario === 'blocked redirect') {
      window.history.pushState(null, '', '/sign-in?redirect_url=%2Fmessages%3Fschool_slug%3Dactualize')
    }
    act(() => crash())
    expect(container.querySelector('#app-error-title')).toBeTruthy()
    await loadPostHog()
    if (scenario === 'blocked redirect') {
      expect(sdk.init).not.toHaveBeenCalled()
    } else {
      expect(sdk.captureException).toHaveBeenCalledExactlyOnceWith(error, expect.objectContaining({ source: 'react_error_boundary' }))
    }
    if (scenario === 'route') {
      await act(async () => { await router.navigate('/dashboard') })
      expect(container.querySelector('#app-error-title')).toBeNull()
      expect(withPostHog(() => {})).toBe(false)
    }
  } finally {
    act(() => root.unmount())
    router.dispose()
    window.history.replaceState(null, '', '/')
    __testing.reset()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  }
})
