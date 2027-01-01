// @vitest-environment jsdom
// @vitest-environment-options {"url":"https://learn.codeschoolofguam.com/"}
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { PostHogPageView } from './PostHogProvider'

const { auth, setIdentity, capture, setDestination } = vi.hoisted(() => ({
  auth: { isLoading: true, isSignedIn: false, schoolSlug: '' },
  setIdentity: vi.fn(),
  capture: vi.fn(),
  setDestination: vi.fn(),
}))
vi.mock('../contexts/AuthContext', () => ({ useAuthContext: () => auth }))
vi.mock('../lib/posthogClient', () => ({
  setPostHogDestinationAllowed: setDestination, isPostHogEnabled: true, setPostHogIdentity: setIdentity, withPostHog: capture,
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


it.each(['redirect_url', 'redirect'])('blocks anonymous identity and pageviews for a second school inside %s', async key => {
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
  vi.clearAllMocks()
  Object.assign(auth, { isLoading: false, isSignedIn: false, schoolSlug: '' })
  const root = createRoot(document.createElement('div'))
  const render = (slug: string) => act(async () => {
    const params = new URLSearchParams({ [key]: `/messages/dm/6?school_slug=${slug}` })
    root.render(<MemoryRouter key={slug} initialEntries={[`/sign-in?${params}`]}><PostHogPageView /></MemoryRouter>)
  })
  try {
    await render('actualize')
    expect(setDestination).toHaveBeenLastCalledWith(false)
    expect(setIdentity).toHaveBeenLastCalledWith(null)
    expect(setIdentity).not.toHaveBeenCalledWith({ kind: 'anonymous' })
    expect(capture).not.toHaveBeenCalled()
    await render('csg')
    expect(setDestination).toHaveBeenLastCalledWith(true)
    expect(setIdentity).toHaveBeenCalledWith({ kind: 'anonymous' })
    expect(capture).toHaveBeenCalledOnce()
  } finally {
    act(() => root.unmount())
    vi.unstubAllGlobals()
  }
})
