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

const AI_FEATURE_LABELS: Record<string, string> = {
  grading: 'AI Grading Assistant',
  study_helper: 'AI Study Helper',
}

export function aiFeatureLabel(featureKey: string): string {
  return AI_FEATURE_LABELS[featureKey] ?? featureKey.replace(/_/g, ' ')
}

export function formatDisclosureDate(isoDate: string): string {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(isoDate.trim())
  if (!match) return isoDate
  const year = Number(match[1])
  const month = Number(match[2])
  const day = Number(match[3])
  const utcDate = new Date(Date.UTC(year, month - 1, day))
  if (Number.isNaN(utcDate.getTime())) return isoDate
  return new Intl.DateTimeFormat('en-US', {
    month: 'long',
    day: 'numeric',
    year: 'numeric',
    timeZone: 'UTC',
  }).format(utcDate)
}

export function aiDisclosureQueryForViewer(
  viewer: LegalViewer,
  hostname = typeof window !== 'undefined' ? window.location.hostname : '',
): { ready: boolean; authenticated: boolean; schoolSlug: string | null; hostname: string | null } {
  if (viewer.isLoading) {
    return { ready: false, authenticated: false, schoolSlug: null, hostname: null }
  }
  if (viewer.isSignedIn && viewer.user) {
    return {
      ready: true,
      authenticated: true,
      schoolSlug: viewer.schoolSlug ?? null,
      hostname: null,
    }
  }
  const normalizedHost = hostname.trim().toLowerCase()
  return {
    ready: true,
    authenticated: false,
    schoolSlug: null,
    hostname: normalizedHost || null,
  }
}
