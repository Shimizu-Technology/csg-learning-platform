import { hafaClassBrand, publicBrand, type Brand } from './brand'

export function isNonCsgSchool(slug?: string | null) {
  return Boolean(slug && slug !== 'csg')
}

interface LegalViewer {
  isLoading: boolean
  isSignedIn: boolean
  schoolSlug?: string | null
  user: object | null
}

export function legalContextForViewer(
  { isLoading, isSignedIn, schoolSlug, user }: LegalViewer,
  schoolBrand: Readonly<Brand & { source: 'deployment' | 'school' }>,
) {
  // A resolved legacy CSG session can have no slug. A scoped non-CSG session
  // needs a school brand before we can show that school's policies.
  const nonCsgSchool = schoolSlug ? isNonCsgSchool(schoolSlug) : schoolBrand.source === 'school'
  if (isLoading || !isSignedIn || !user || (nonCsgSchool && schoolBrand.source !== 'school')) {
    return { brand: hafaClassBrand, nonCsgSchool: false, platformDeletion: true }
  }

  const brand = nonCsgSchool
    ? {
      ...schoolBrand,
      siteUrl: hafaClassBrand.siteUrl,
      siteHost: hafaClassBrand.siteHost,
      privacyEmail: hafaClassBrand.privacyEmail,
    }
    : publicBrand
  return { brand, nonCsgSchool, platformDeletion: nonCsgSchool }
}

export function publishedPolicyUrl(url?: string | null, origin = globalThis.location?.origin) {
  if (!url || !/^https?:\/\//i.test(url)) return undefined
  try {
    const policy = new URL(url)
    // Both local legal routes use this helper. Reject either destination to avoid a loop.
    if (policy.origin === origin && /^\/(privacy|terms)\/*$/i.test(decodeURIComponent(policy.pathname))) return undefined
    return url
  } catch {
    return undefined
  }
}
