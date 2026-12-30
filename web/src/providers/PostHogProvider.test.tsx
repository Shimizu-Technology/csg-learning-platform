// @vitest-environment jsdom
// @vitest-environment-options {"url":"https://learn.codeschoolofguam.com/"}
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { PostHogPageView } from './PostHogProvider'

const { auth, setIdentity, capture } = vi.hoisted(() => ({
  auth: { isLoading: true, isSignedIn: false, schoolSlug: '' },
  setIdentity: vi.fn(),
  capture: vi.fn(),
}))
vi.mock('../contexts/AuthContext', () => ({ useAuthContext: () => auth }))
vi.mock('../lib/posthogClient', () => ({
  isPostHogEnabled: true, setPostHogIdentity: setIdentity, withPostHog: capture,
}))

it('waits for signed-out confirmation and revokes public analytics on sign-in', async () => {
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
  const root = createRoot(document.createElement('div'))
  const render = () => act(async () => root.render(<MemoryRouter><PostHogPageView /></MemoryRouter>))
  try {
    await render()
    expect(capture).not.toHaveBeenCalled()
    auth.isLoading = false
    await render()
    expect(setIdentity).toHaveBeenCalledWith({ kind: 'anonymous' })
    expect(capture).toHaveBeenCalledOnce()
    auth.isSignedIn = true
    await render()
    expect(setIdentity).toHaveBeenLastCalledWith(null)
    auth.schoolSlug = 'actualize'
    await render()
    expect(capture).toHaveBeenCalledOnce()
  } finally {
    act(() => root.unmount())
    vi.unstubAllGlobals()
  }
})
