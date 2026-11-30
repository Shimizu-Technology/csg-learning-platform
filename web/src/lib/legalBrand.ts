import { hafaClassBrand, hostPublicBrand, publicBrand, type Brand } from './brand'
import { sanitizeUrl } from './sanitizeUrl'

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

export function publishedPolicyUrl(url?: string | null) {
  return url && /^https?:\/\//i.test(url) && sanitizeUrl(url) !== '#' ? url : undefined
}
