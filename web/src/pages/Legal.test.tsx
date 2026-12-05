// @vitest-environment jsdom
import { renderToStaticMarkup } from 'react-dom/server'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, expect, it, vi } from 'vitest'
import { applySchoolBrand, resetSchoolBrand, type SessionSchoolBrand } from '../lib/schoolBrand'
import { AccountDeletionPage, PrivacyPolicyPage, TermsPage } from './Legal'

const auth = vi.hoisted(() => ({
  isSignedIn: false,
  isLoading: false,
  schoolSlug: null as string | null,
  user: null as { community_policy?: { privacy_url?: string; terms_url?: string } } | null,
}))
vi.mock('../contexts/AuthContext', () => ({ useAuthContext: () => auth }))
vi.mock('../lib/studentExperience', () => ({ useStudentExperience: () => ({ v2: false }) }))

const school = {
  source: 'school', name: 'Demo School', product_name: 'Demo School', short_name: 'Demo',
  abbreviation: 'DS', support_email: 'demo@example.test', platform_name: 'Hafa Class',
} as SessionSchoolBrand

afterEach(() => {
  Object.assign(auth, { isSignedIn: false, isLoading: false, schoolSlug: null, user: null })
  resetSchoolBrand()
})

function pages() {
  return renderToStaticMarkup(<MemoryRouter><PrivacyPolicyPage /><TermsPage /><AccountDeletionPage /></MemoryRouter>)
}

it('renders platform legal copy and the home link for signed-out visitors', () => {
  const html = pages()
  expect(html).toContain('Back to home')
  expect(html).toContain('Hafa Class for participating schools')
  expect(html).toContain('mailto:support@shimizu-technology.com')
})

it.each(['csg', null])('keeps CSG legal copy and local navigation for a signed-in CSG session with slug %s', (schoolSlug) => {
  Object.assign(auth, { isSignedIn: true, schoolSlug, user: { community_policy: { privacy_url: 'https://example.test/privacy', terms_url: 'https://example.test/terms' } } })
  const html = pages()
  expect(html).toContain('Code School of Guam mobile app')
  expect(html).toContain('href="/privacy"')
  expect(html).not.toContain('https://example.test')
  expect(html).not.toContain('Hafa Class support')
})

it.each([
  { isLoading: true, schoolSlug: null },
  { isLoading: false, schoolSlug: 'demo' },
])('uses platform policy copy while session scope or school branding is unresolved (%j)', (state) => {
  const policy = { privacy_url: 'https://example.test/privacy', terms_url: 'https://example.test/terms' }
  Object.assign(auth, { isSignedIn: true, user: { community_policy: policy } }, state)
  const html = pages()
  expect(html).toContain('Hafa Class for participating schools')
  expect(html).not.toContain('Code School of Guam mobile app')
  expect(html).not.toContain('https://example.test')
})

it('presents published non-CSG policies under the school brand', () => {
  applySchoolBrand(school)
  Object.assign(auth, { isSignedIn: true, schoolSlug: 'demo', user: { community_policy: { privacy_url: 'https://example.test/privacy', terms_url: 'https://example.test/terms' } } })
  const html = pages()
  expect(html).toContain('Demo School home')
  expect(html).toContain('href="https://example.test/privacy"')
  expect(html).toContain('href="https://example.test/terms"')
  expect(html).not.toContain('Who operates')
  expect(html).toContain('Hafa Class support (Shimizu Technology)')
})

it.each([
  ['no published URLs', undefined],
  ['links back to local legal routes', { privacy_url: `${location.origin}/privacy`, terms_url: `${location.origin}/terms/` }],
])('uses the Hafa Class app in non-CSG fallback copy with %s', (_, policy) => {
  applySchoolBrand(school)
  Object.assign(auth, { isSignedIn: true, schoolSlug: 'demo', user: { community_policy: policy } })
  const html = pages()
  expect(html).toContain('Who operates Demo School')
  expect(html).toContain('in the Hafa Class app')
  expect(html).toContain('Community expectations')
  expect(html).not.toContain(`href="${location.origin}`)
})

it('dates the privacy policy separately from the terms', () => {
  const privacy = renderToStaticMarkup(<MemoryRouter><PrivacyPolicyPage /></MemoryRouter>)
  const terms = renderToStaticMarkup(<MemoryRouter><TermsPage /></MemoryRouter>)
  expect(privacy).toContain('Effective and last updated December 3, 2026')
  expect(privacy).toContain('approximate location (city or region) from your IP address')
  expect(terms).toContain('Effective and last updated August 17, 2026')
})

it('uses the same accurate mobile and web account deletion paths on privacy and account deletion pages', () => {
  const privacy = renderToStaticMarkup(<MemoryRouter><PrivacyPolicyPage /></MemoryRouter>)
  const deletion = renderToStaticMarkup(<MemoryRouter><AccountDeletionPage /></MemoryRouter>)
  for (const html of [privacy, deletion]) {
    expect(html).toContain('You → Privacy &amp; safety → Request account deletion')
    expect(html).toContain('Profile and settings → Privacy &amp; safety → Request account deletion')
    expect(html).not.toContain('Privacy &amp; account')
    expect(html).not.toContain('Privacy & account')
    expect(html).not.toContain('in-app Profile screen')
  }
})
