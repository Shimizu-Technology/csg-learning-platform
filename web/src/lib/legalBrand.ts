import { hafaClassBrand, publicBrand, type Brand } from './brand'

export function isNonCsgSchool(slug?: string | null) {
  return Boolean(slug && slug !== 'csg')
}

export function legalContextForViewer(
  hasSchoolSession: boolean,
  schoolSlug: string | null | undefined,
  schoolBrand: Readonly<Brand & { source: 'deployment' | 'school' }>,
) {
  if (!hasSchoolSession) {
    return { brand: hafaClassBrand, nonCsgSchool: false, platformDeletion: true }
  }

  // Legacy CSG sessions have an authenticated user but no school slug.
  const nonCsgSchool = schoolSlug ? isNonCsgSchool(schoolSlug) : schoolBrand.source === 'school'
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
