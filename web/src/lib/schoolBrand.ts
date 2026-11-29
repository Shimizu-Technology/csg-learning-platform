/// <reference lib="dom" />
import { useSyncExternalStore } from 'react'
import { brand, publicBrand, surfaceForPath } from './brand'
import { schoolPalette } from './schoolPalette'
import type { components } from '../types/api.generated'

/**
 * The signed-in app's school brand (Hafa Class W3-A). The session's
 * `school.brand` replaces the build brand in place when the API resolves one
 * school for this person; otherwise the build brand (CSG's) stays. Public,
 * sign-in and legal pages keep `publicBrand`. Colour tokens apply on the app
 * surface only (index.css `data-school-brand`).
 *
 * The last session's brand is remembered per identity: a reload on an app page
 * stays neutral (no school, no CSG) until the signed-in Clerk user is known,
 * then uses the hint only if it belongs to that user. Sign-out, an account
 * switch, a failed session and a sign-out in another tab all clear it.
 */
export type SessionSchoolBrand = components['schemas']['SchoolBrand']

/** index.html reads this key and the same identity hash before the bundle loads. */
export const SCHOOL_BRAND_HINT_KEY = 'csg-learn:school-brand'
const ACCENT = /^#[0-9a-f]{6}$/
const LOCAL_LOGO = /^\/[A-Za-z0-9._-][A-Za-z0-9._/-]*$/

type BrandFields = Pick<SessionSchoolBrand, 'name' | 'product_name' | 'short_name' | 'abbreviation' | 'support_email' | 'logo_url' | 'accent_color' | 'action_color' | 'platform_name' | 'platform_byline'>
interface Hint { subject: string; brand: BrandFields }

const listeners = new Set<() => void>()
let version = 0
let pending = false

/** An https:// URL with a host and no credentials, or an app path. */
export function safeLogoUrl(value: string | null | undefined): string {
  if (!value) return ''
  if (LOCAL_LOGO.test(value)) return value
  // A host must follow https:// in the text itself; URL() would read https:///x as host "x".
  if (!/^https:\/\/[^/\s@]+(\/|$)/.test(value)) return ''
  try {
    const url = new URL(value)
    return url.protocol === 'https:' && url.hostname && !url.username && !url.password && !/\s/.test(value) ? value : ''
  } catch {
    return ''
  }
}

/** Short, stable, non-reversible tag for a Clerk user id (FNV-1a). index.html computes the same. */
export function identityTag(subject: string): string {
  let hash = 0x811c9dc5
  for (let i = 0; i < subject.length; i += 1) {
    hash ^= subject.charCodeAt(i)
    hash = Math.imul(hash, 0x01000193) >>> 0
  }
  return hash.toString(36)
}

function storage(): Storage | null {
  try {
    return typeof window === 'undefined' ? null : window.localStorage
  } catch {
    return null
  }
}

function readHint(): Hint | null {
  try {
    const hint = JSON.parse(storage()?.getItem(SCHOOL_BRAND_HINT_KEY) || 'null') as Hint | null
    return hint && typeof hint.subject === 'string' && typeof hint.brand?.name === 'string' && typeof hint.brand.support_email === 'string' ? hint : null
  } catch {
    return null
  }
}

function writeHint(hint: Hint | null) {
  try {
    if (hint) storage()?.setItem(SCHOOL_BRAND_HINT_KEY, JSON.stringify(hint))
    else storage()?.removeItem(SCHOOL_BRAND_HINT_KEY)
  } catch {
    // Private mode or blocked storage: the session still brands this load.
  }
}

const currentDocument = () => (typeof document === 'undefined' ? undefined : document)

function assign(school: BrandFields | null, doc = currentDocument()) {
  pending = false
  if (school) {
    Object.assign(brand, {
      source: 'school', schoolName: school.name, productName: school.product_name, schoolShortName: school.short_name,
      schoolAbbreviation: school.abbreviation, supportEmail: school.support_email, platformName: school.platform_name,
      platformByline: typeof school.platform_byline === 'string' ? school.platform_byline : '',
      logoSrc: safeLogoUrl(school.logo_url),
      accentColor: school.accent_color && ACCENT.test(school.accent_color) ? school.accent_color : null,
      actionColor: school.action_color && ACCENT.test(school.action_color) ? school.action_color : null,
    })
  } else {
    Object.assign(brand, publicBrand, { source: 'deployment', accentColor: null, actionColor: null, platformName: '', platformByline: '' })
  }
  if (doc) applyColors(doc)
  notify()
}

function notify() {
  version += 1
  listeners.forEach((listener) => listener())
}

const TOKENS = ['action', 'hover', 'pressed', 'ink', 'soft', 'softLine', 'softInk', 'indicator'] as const
const cssName = (theme: string, token: string) => `--school-${theme}-${token.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)}`

function applyColors(doc: Document) {
  const root = doc.documentElement
  for (const theme of ['light', 'dark'] as const) for (const token of TOKENS) root.style.removeProperty(cssName(theme, token))
  if (brand.source === 'school' && brand.accentColor) {
    const palette = schoolPalette(brand.accentColor)
    root.dataset.schoolBrand = 'school'
    root.style.setProperty('--school-accent', brand.accentColor)
    root.style.setProperty('--school-action', palette.light.action)
    for (const theme of ['light', 'dark'] as const) for (const token of TOKENS) root.style.setProperty(cssName(theme, token), palette[theme][token])
  } else {
    delete root.dataset.schoolBrand
    root.style.removeProperty('--school-accent')
    root.style.removeProperty('--school-action')
  }
}

/** Apply the session's brand (or none) and remember it for this Clerk user's next load. */
export function applySchoolBrand(school?: SessionSchoolBrand | null, subject?: string | null, doc = currentDocument()) {
  const own = school?.source === 'school' ? school : null
  assign(own, doc)
  writeHint(own && subject ? { subject: identityTag(subject), brand: pickFields(own) } : null)
}

/** Back to the build brand, and forget the hint on this device. */
export function resetSchoolBrand(doc = currentDocument()) {
  assign(null, doc)
  writeHint(null)
}

/**
 * For signOutViewer: clear the brand synchronously before Clerk redirects.
 * The returned undo restores it if the sign-out fails.
 */
export function beginSchoolBrandSignOut(doc = currentDocument()): () => void {
  const hint = readHint()
  const school = brand.source === 'school' ? currentFields() : null
  resetSchoolBrand(doc)
  return () => {
    if (school) assign(school, doc)
    if (hint) writeHint(hint)
  }
}

/** Startup, before the first render: an app page with a remembered brand stays neutral until identity is known. */
export function startSchoolBrand(pathname: string) {
  if (surfaceForPath(pathname) !== 'app' || !readHint()) return
  pending = true
  notify()
}

/** Clerk knows the user: use the hint only if it is theirs; otherwise drop it. */
export function resolveSchoolBrandIdentity(subject: string, doc = currentDocument()) {
  const hint = readHint()
  if (hint && hint.subject === identityTag(subject)) {
    assign(hint.brand, doc)
  } else {
    if (hint) writeHint(null)
    if (pending || brand.source === 'school') assign(null, doc)
  }
}

/** True while a reload waits to learn whose brand the hint was. */
export function isSchoolBrandPending() {
  return pending
}

function currentFields(): BrandFields {
  return {
    name: brand.schoolName, product_name: brand.productName, short_name: brand.schoolShortName, abbreviation: brand.schoolAbbreviation,
    support_email: brand.supportEmail, logo_url: brand.logoSrc || null, accent_color: brand.accentColor, action_color: brand.actionColor,
    platform_name: brand.platformName, platform_byline: brand.platformByline,
  }
}

function pickFields(school: SessionSchoolBrand): BrandFields {
  const { name, product_name, short_name, abbreviation, support_email, logo_url, accent_color, action_color, platform_name, platform_byline } = school
  return { name, product_name, short_name, abbreviation, support_email, logo_url, accent_color, action_color, platform_name, platform_byline }
}

// A sign-out (or account switch) in another tab removes the hint: follow it here.
if (typeof window !== 'undefined') {
  window.addEventListener('storage', (event) => {
    if (event.key === SCHOOL_BRAND_HINT_KEY && event.newValue === null && brand.source === 'school') assign(null)
    if (event.key === null && brand.source === 'school') assign(null)
  })
}

/** The school's tab icon on signed-in app pages; the build's icon everywhere else. */
const originalIcons = new Map<HTMLLinkElement, string>()
export function applySchoolFavicon(pathname: string, doc: Document = document) {
  const links = Array.from(doc.querySelectorAll<HTMLLinkElement>('link[rel~="icon"]'))
  links.forEach((link) => { if (!originalIcons.has(link)) originalIcons.set(link, link.getAttribute('href') || '') })
  const school = brand.source === 'school' && surfaceForPath(pathname) === 'app'
  const href = school ? (brand.logoSrc || initialTile(brand.schoolShortName || brand.schoolName, brand.accentColor ? schoolPalette(brand.accentColor).light.action : '#334155')) : null
  links.forEach((link) => {
    const next = href ?? originalIcons.get(link) ?? ''
    if (link.getAttribute('href') !== next) link.setAttribute('href', next)
  })
}

function initialTile(name: string, fill: string) {
  const letter = (name.trim().charAt(0) || '·').toUpperCase().replace(/[<>&"']/g, '')
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" rx="12" fill="${fill}"/><text x="32" y="44" font-family="system-ui,sans-serif" font-size="36" font-weight="700" text-anchor="middle" fill="#fff">${letter}</text></svg>`
  return `data:image/svg+xml,${encodeURIComponent(svg)}`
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
