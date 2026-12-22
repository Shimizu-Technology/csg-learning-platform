// @vitest-environment jsdom
import { renderToStaticMarkup } from 'react-dom/server'
import { MemoryRouter } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'

const clerkState = vi.hoisted(() => ({ value: { loaded: true, __unstable__environment: { userSettings: { signUp: { mode: 'restricted' as string } } } } as Record<string, unknown> }))

vi.mock('@clerk/clerk-react', () => ({
  SignIn: (props: { signUpUrl: string; forceRedirectUrl?: string }) => <div data-testid="clerk-sign-in" data-switch={props.signUpUrl} data-return={props.forceRedirectUrl} />,
  SignUp: (props: { signInUrl: string; forceRedirectUrl?: string }) => <div data-testid="clerk-sign-up" data-switch={props.signInUrl} data-return={props.forceRedirectUrl} />,
  useClerk: () => clerkState.value,
  useUser: () => ({ user: null }),
  ClerkLoading: () => null,
  ClerkFailed: () => null,
}))
const auth = vi.hoisted(() => ({ isSignedIn: false, accessDenied: false, sessionError: null as string | null, sessionErrorCode: null as string | null, syncSession: () => Promise.resolve(false) }))
vi.mock('../contexts/AuthContext', () => ({ useAuthContext: () => auth }))

import { SignInPage, SignUpPage } from './SignIn'

function render(url: string) {
  return renderToStaticMarkup(<MemoryRouter initialEntries={[url]}><SignUpPage /></MemoryRouter>)
}
const withMode = (mode: string | undefined, loaded = true) => {
  clerkState.value = mode === undefined
    ? { loaded }
    : { loaded, __unstable__environment: { userSettings: { signUp: { mode } } } }
}
const showsHelp = (html: string) => html.includes('Use the link in your invitation email') && !html.includes('clerk-sign-up')
const showsWidget = (html: string) => html.includes('clerk-sign-up') && !html.includes('Use the link in your invitation email')

describe('SignUpPage branches', () => {
  beforeEach(() => withMode('restricted'))

  it('restricted mode without a ticket: invitation guidance instead of a dead-end widget', () => {
    expect(showsHelp(render('/sign-up'))).toBe(true)
  })

  it('restricted mode with an empty ticket is still treated as no invitation', () => {
    expect(showsHelp(render('/sign-up?__clerk_ticket='))).toBe(true)
  })

  it('restricted mode with a ticket: Clerk widget and "Accept your invitation."', () => {
    const html = render('/sign-up?__clerk_ticket=abc&__clerk_status=sign_up')
    expect(showsWidget(html)).toBe(true)
    expect(html).toContain('Accept your invitation.')
  })

  it('public mode: Clerk widget', () => {
    withMode('public')
    expect(showsWidget(render('/sign-up'))).toBe(true)
  })

  it('unknown mode (unreadable environment): Clerk widget', () => {
    withMode(undefined)
    expect(showsWidget(render('/sign-up'))).toBe(true)
  })

  it('before Clerk has loaded: no guidance yet', () => {
    withMode('restricted', false)
    expect(showsWidget(render('/sign-up'))).toBe(true)
  })
})


describe('course acquisition auth', () => {
  it('keeps the validated offering candidate through signup and sign-in switches', () => {
    withMode('public')
    const signup = render('/sign-up?offering_id=13')
    expect(signup).toContain('data-switch="/sign-in?offering_id=13"')
    expect(signup).toContain('data-return="/courses?offering_id=13"')
    const signin = renderToStaticMarkup(<MemoryRouter initialEntries={['/sign-in?offering_id=13']}><SignInPage /></MemoryRouter>)
    expect(signin).toContain('data-switch="/sign-up?offering_id=13"')
    expect(signin).toContain('data-return="/courses?offering_id=13"')
  })

  it('shows self-serve course fallback instead of invitation-email instructions when restricted mode blocks an offering signup', () => {
    withMode('restricted')
    const html = render('/sign-up?offering_id=13&offering_slug=python')
    expect(html).toContain('Self-serve sign-ups aren’t open right now')
    expect(html).toContain('href="/sign-in?offering_id=13&amp;offering_slug=python"')
    expect(html).toContain('Contact support')
    expect(html).not.toContain('Use the link in your invitation email')
  })
})

describe('deep-link auth configuration', () => {
  it.each(['redirect_url', 'redirect'])('preserves %s through sign-in and invitation acceptance', key => {
    const search = `?${new URLSearchParams({ [key]: '/lessons/42?cohort_id=2#block-8' })}`
    const signin = renderToStaticMarkup(<MemoryRouter initialEntries={[`/sign-in${search}`]}><SignInPage /></MemoryRouter>)
    expect(signin).toContain('data-return="/lessons/42?cohort_id=2#block-8"')
    expect(signin).toContain('data-switch="/sign-up?redirect_url=%2Flessons%2F42%3Fcohort_id%3D2%23block-8"')
    expect(render(`/sign-up${search}&__clerk_ticket=synthetic`)).toContain('data-return="/lessons/42?cohort_id=2#block-8"')
  })
  it('leaves the force override unset when there is no valid destination', () => {
    const signin = renderToStaticMarkup(<MemoryRouter initialEntries={['/sign-in?redirect_url=https%3A%2F%2Fevil.test']}><SignInPage /></MemoryRouter>)
    expect(signin).not.toContain('data-return=')
  })
})

it('leaves Clerk defaults intact with no destination and accepts same-origin handoffs', () => {
  for (const page of [<SignInPage />, <SignUpPage />]) {
    const html = renderToStaticMarkup(<MemoryRouter initialEntries={['/sign-in?__clerk_ticket=synthetic']}>{page}</MemoryRouter>)
    expect(html).not.toContain('data-return=')
    const search = new URLSearchParams({ redirect_url: `${window.location.origin}/lessons/3`, __clerk_ticket: 'synthetic' })
    expect(renderToStaticMarkup(<MemoryRouter initialEntries={[`/sign-in?${search}`]}>{page}</MemoryRouter>)).toContain('data-return="/lessons/3"')
  }
})

it('says "Welcome back" once: on the page, not again in the Clerk card (S-19)', async () => {
  const { clerkLocalization } = await import('../lib/clerkAppearance')
  const page = renderToStaticMarkup(<MemoryRouter initialEntries={['/sign-in']}><SignInPage /></MemoryRouter>)
  const clerkCard = JSON.stringify(clerkLocalization.signIn)
  const count = (text: string) => text.match(/welcome back/gi)?.length ?? 0
  expect(page).toContain('Use the email address for your Hafa Class account.')
  expect(page).toContain('aria-label="Hafa Class home"')
  expect(clerkLocalization.signIn.start.title).toBe('Sign in to Hafa Class')
  expect(count(page)).toBe(1)
  expect(count(clerkCard)).toBe(0)
})

it.each(['', '#/verify-email-address'])('keeps the same course through account creation and email confirmation %s', step => {
  withMode('public')
  const markup = render('/sign-up?offering_slug=course-python&offering_id=13&checkout=terms&redirect_url=https%3A%2F%2Foutside.test' + step)
  expect(markup).toContain('data-return="/courses/course-python?offering_id=13&amp;checkout=terms"')
  expect(markup).not.toContain('outside.test')
})

it('drops an external course destination on email confirmation', () => {
  withMode('public')
  const markup = render('/sign-up?offering_slug=%2F%2Foutside.test&redirect_url=%2F%2Foutside.test#/verify-email-address')
  expect(markup).not.toContain('outside.test')
  expect(markup).not.toContain('data-return=')
})

it.each([['?offering_id=13', true], ['', false]])('explains a refused account by where the person came from %s', (search, fromCourse) => {
  Object.assign(auth, { isSignedIn: true, accessDenied: true, sessionErrorCode: 'account_not_authorized', sessionSignupClosed: true, sessionError: 'Ask an administrator to invite this email address.' })
  try {
    const html = renderToStaticMarkup(<MemoryRouter initialEntries={[`/sign-in${search}`]}><SignInPage /></MemoryRouter>)
    expect(html.includes('Course sign-up is closed')).toBe(fromCourse)
    expect(html.includes('administrator')).toBe(!fromCourse)
    expect(html.includes('I’ve been invited')).toBe(!fromCourse)
    expect(html).toContain('Contact support')
  } finally { Object.assign(auth, { isSignedIn: false, accessDenied: false, sessionErrorCode: null, sessionSignupClosed: false, sessionError: null }) }
})

it('never says sign-up is closed to an account refused for another reason', () => {
  Object.assign(auth, { isSignedIn: true, accessDenied: true, sessionErrorCode: 'account_not_authorized', sessionSignupClosed: false, sessionError: 'Ask an administrator to invite this email address.' })
  try {
    const html = renderToStaticMarkup(<MemoryRouter initialEntries={['/sign-in?offering_id=13']}><SignInPage /></MemoryRouter>)
    expect(html).not.toContain('Course sign-up is closed')
    expect(html).toContain('administrator')
  } finally { Object.assign(auth, { isSignedIn: false, accessDenied: false, sessionErrorCode: null, sessionSignupClosed: false, sessionError: null }) }
})
