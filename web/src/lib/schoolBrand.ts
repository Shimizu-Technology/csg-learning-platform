/// <reference lib="dom" />
import { useSyncExternalStore } from 'react'
import { brand, publicBrand, surfaceForPath } from './brand'
import type { components } from '../types/api.generated'

/**
 * The signed-in app's school brand (Hafa Class W3-A). The session's
 * `school.brand` replaces the build brand in place when the API resolves one
 * school for this person; otherwise the build brand (CSG's) stays. Public,
 * sign-in and legal pages keep `publicBrand`. Accent tokens apply on the app
 * surface only (index.css `data-school-brand`).
 */
export type SessionSchoolBrand = components['schemas']['SchoolBrand']

/** Last session's school brand, so a reload paints it before the session returns. index.html reads it too. */
export const SCHOOL_BRAND_HINT_KEY = 'csg-learn:school-brand'
const ACCENT = /^#[0-9a-f]{6}$/
const LOGO = /^(https:\/\/\S+|\/[A-Za-z0-9._-][A-Za-z0-9._/-]*)$/

type Hint = Pick<SessionSchoolBrand, 'name' | 'product_name' | 'short_name' | 'abbreviation' | 'support_email' | 'logo_url' | 'accent_color' | 'action_color' | 'platform_name' | 'platform_byline'>

const listeners = new Set<() => void>()
let version = 0

function storage(): Storage | null {
  try {
    return typeof window === 'undefined' ? null : window.localStorage
  } catch {
    return null
  }
}

function assign(school: Hint | null, doc?: Document) {
  if (school) {
    Object.assign(brand, {
      source: 'school', schoolName: school.name, productName: school.product_name, schoolShortName: school.short_name,
      schoolAbbreviation: school.abbreviation, supportEmail: school.support_email, platformName: school.platform_name,
      platformByline: typeof school.platform_byline === 'string' ? school.platform_byline : '',
      logoSrc: school.logo_url && LOGO.test(school.logo_url) ? school.logo_url : '',
      accentColor: school.accent_color && ACCENT.test(school.accent_color) ? school.accent_color : null,
      actionColor: school.action_color && ACCENT.test(school.action_color) ? school.action_color : null,
    })
  } else {
    Object.assign(brand, publicBrand, { source: 'deployment', accentColor: null, actionColor: null, platformName: '', platformByline: '' })
  }
  if (doc) applyAccent(doc)
  version += 1
  listeners.forEach((listener) => listener())
}

function applyAccent(doc: Document) {
  const root = doc.documentElement
  if (brand.accentColor) {
    root.dataset.schoolBrand = 'school'
    root.style.setProperty('--school-accent', brand.accentColor)
    root.style.setProperty('--school-action', brand.actionColor || brand.accentColor)
  } else {
    delete root.dataset.schoolBrand
    root.style.removeProperty('--school-accent')
    root.style.removeProperty('--school-action')
  }
}

/** Apply the session's brand (or none) to the signed-in app and remember it for the next load. */
export function applySchoolBrand(school?: SessionSchoolBrand | null, doc: Document | undefined = typeof document === 'undefined' ? undefined : document) {
  const own = school?.source === 'school' ? school : null
  assign(own, doc)
  try {
    if (own) storage()?.setItem(SCHOOL_BRAND_HINT_KEY, JSON.stringify(pickHint(own)))
    else storage()?.removeItem(SCHOOL_BRAND_HINT_KEY)
  } catch {
    // Private mode or blocked storage: the session still brands this load.
  }
}

/** Signed out: back to the build brand, and forget the hint on this device. */
export function resetSchoolBrand(doc?: Document) {
  applySchoolBrand(null, doc)
}

/** On startup, before the first render: use the remembered brand on app pages only. */
export function applySchoolBrandHint(pathname: string, doc?: Document) {
  if (surfaceForPath(pathname) !== 'app') return
  try {
    const hint = JSON.parse(storage()?.getItem(SCHOOL_BRAND_HINT_KEY) || 'null') as Hint | null
    if (hint && typeof hint.name === 'string' && typeof hint.support_email === 'string') assign(hint, doc)
  } catch {
    // A corrupt hint is ignored; the session will brand the app.
  }
}

function pickHint(school: SessionSchoolBrand): Hint {
  const { name, product_name, short_name, abbreviation, support_email, logo_url, accent_color, action_color, platform_name, platform_byline } = school
  return { name, product_name, short_name, abbreviation, support_email, logo_url, accent_color, action_color, platform_name, platform_byline }
}

function subscribe(listener: () => void) {
  listeners.add(listener)
  return () => listeners.delete(listener)
}

const snapshot = () => version

/** Re-render when the school brand changes; returns the live brand. */
export function useSchoolBrand() {
  useSyncExternalStore(subscribe, snapshot, snapshot)
  return brand
}
