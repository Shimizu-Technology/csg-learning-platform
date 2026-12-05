import { expect, it } from 'vitest'
import { createBrand, hafaClassBrand, publicBrand } from './brand'
import { isNonCsgSchool, legalContextForViewer, publishedPolicyUrl } from './legalBrand'

const viewer = { isLoading: false, isSignedIn: true, user: {} }

it('uses the platform brand for unresolved sessions and the CSG brand for CSG sessions', () => {
  expect(isNonCsgSchool(undefined)).toBe(false)
  expect(isNonCsgSchool('csg')).toBe(false)
  expect(isNonCsgSchool('demo')).toBe(true)
  const school = { ...hafaClassBrand, source: 'deployment' } as const
  expect(legalContextForViewer({ ...viewer, isSignedIn: false, user: null }, school).brand).toBe(hafaClassBrand)
  expect(legalContextForViewer({ ...viewer, schoolSlug: 'csg' }, school).brand).toBe(publicBrand)
  expect(legalContextForViewer({ ...viewer, schoolSlug: null }, school).brand).toBe(publicBrand)
})

it.each(['demo', null])('keeps the school brand and platform contacts for a school session with slug %s', (schoolSlug) => {
  const school = {
    ...createBrand({ VITE_SCHOOL_NAME: 'Demo School', VITE_SUPPORT_EMAIL: 'school@example.test' }),
    source: 'school',
  } as const
  expect(legalContextForViewer({ ...viewer, schoolSlug }, school)).toMatchObject({
    nonCsgSchool: true,
    platformDeletion: true,
    brand: {
      schoolName: 'Demo School',
      supportEmail: 'school@example.test',
      privacyEmail: hafaClassBrand.privacyEmail,
      siteUrl: hafaClassBrand.siteUrl,
    },
  })
})

it.each([
  { isLoading: true, schoolSlug: null },
  { isLoading: false, schoolSlug: 'demo' },
])('uses platform policy defaults for an unresolved session or a missing school brand (%j)', (state) => {
  const school = { ...publicBrand, source: 'deployment' } as const
  expect(legalContextForViewer({ ...viewer, ...state }, school)).toEqual({
    brand: hafaClassBrand,
    nonCsgSchool: false,
    platformDeletion: true,
  })
})

const origin = 'https://class.shimizu-technology.com'
it.each([undefined, null, '/privacy', 'javascript:alert(1)', 'https://', `${origin}/privacy`, `${origin}/TERMS/?v=2#policy`, `${origin}/%70rivacy`])(
  'ignores a missing, invalid or self-referential policy URL (%s)',
  (url) => expect(publishedPolicyUrl(url, origin)).toBeUndefined(),
)

it.each(['https://school.example.test/privacy', `${origin}/published/privacy`])('keeps a published policy URL (%s)', (url) => {
  expect(publishedPolicyUrl(url, origin)).toBe(url)
})
