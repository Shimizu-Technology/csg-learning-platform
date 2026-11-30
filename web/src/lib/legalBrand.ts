import { hafaClassBrand, hostPublicBrand, publicBrand, type Brand } from './brand'

export function isNonCsgSchool(slug?: string | null) {
  return Boolean(slug && slug !== 'csg')
}

export function legalBrandForSchool(slug: string | null | undefined, schoolBrand: Readonly<Brand>): Readonly<Brand> {
  if (!slug) return hostPublicBrand
  if (!isNonCsgSchool(slug)) return publicBrand
  return {
    ...schoolBrand,
    siteUrl: hafaClassBrand.siteUrl,
    siteHost: hafaClassBrand.siteHost,
    privacyEmail: hafaClassBrand.privacyEmail,
  }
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
