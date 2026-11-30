import { expect, it } from 'vitest'
import { createBrand, hafaClassBrand, hostPublicBrand, publicBrand } from './brand'
import { isNonCsgSchool, legalBrandForSchool, publishedPolicyUrl } from './legalBrand'

it('uses the host for unresolved sessions and the CSG brand for CSG sessions', () => {
  expect(isNonCsgSchool(undefined)).toBe(false)
  expect(isNonCsgSchool('csg')).toBe(false)
  expect(isNonCsgSchool('demo')).toBe(true)
  expect(legalBrandForSchool(null, hafaClassBrand)).toBe(hostPublicBrand)
  expect(legalBrandForSchool('csg', hafaClassBrand)).toBe(publicBrand)
})

it('keeps the school brand and uses the platform site and privacy contact', () => {
  const school = createBrand({ VITE_SCHOOL_NAME: 'Demo School', VITE_SUPPORT_EMAIL: 'school@example.test' })
  expect(legalBrandForSchool('demo', school)).toMatchObject({
    schoolName: 'Demo School',
    supportEmail: 'school@example.test',
    privacyEmail: hafaClassBrand.privacyEmail,
    siteUrl: hafaClassBrand.siteUrl,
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
