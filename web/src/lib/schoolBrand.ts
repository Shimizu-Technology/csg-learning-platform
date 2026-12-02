/// <reference lib="dom" />
import { useSyncExternalStore } from 'react'
import { HAFA_CLASS_SUPPORT_ICON, brand, hostPublicBrand, isSupportPath, surfaceForPath } from './brand'
import { schoolPalette } from './schoolPalette'
import type { components } from '../types/api.generated'

/**
 * The signed-in app's school brand (Hafa Class W3-A). The session's
 * `school.brand` replaces the build brand in place when the API resolves one
 * school for this person; otherwise the host brand stays. Colour tokens apply on the app
 * surface only (index.css `data-school-brand`).
 *
 * index.html may use a matching hint in the boot shell. Once React starts,
 * only the current Rails session can apply a school brand.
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

function writeHint(hint: Hint | null, { onlyIfEmpty = false } = {}) {
  try {
    const target = storage()
    if (!target || (onlyIfEmpty && target.getItem(SCHOOL_BRAND_HINT_KEY) !== null)) return
    if (hint) target.setItem(SCHOOL_BRAND_HINT_KEY, JSON.stringify(hint))
    else target.removeItem(SCHOOL_BRAND_HINT_KEY)
  } catch {
    // Private mode or blocked storage: the session still brands this load.
  }
}

const currentDocument = () => (typeof document === 'undefined' ? undefined : document)

function assign(school: BrandFields | null, doc = currentDocument(), awaitingSession = false) {
  pending = awaitingSession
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
    Object.assign(brand, hostPublicBrand, { source: 'deployment', accentColor: null, actionColor: null, platformName: '', platformByline: '' })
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
  const wasPending = pending
  resetSchoolBrand(doc)
  const signOutVersion = version
  return () => {
    if (version !== signOutVersion) return
    if (school || wasPending) assign(school, doc, wasPending)
    if (hint) writeHint(hint, { onlyIfEmpty: true })
  }
}

/** Clear a school-branded boot shell before React starts. */
export function startSchoolBrand(pathname: string, doc = currentDocument()) {
  if (surfaceForPath(pathname) !== 'app') return
  if (brand.source !== 'school' && doc?.documentElement.dataset.bootBrand !== 'school') return
  awaitSchoolBrandSession(null, doc)
  if (doc) {
    doc.documentElement.dataset.bootBrand = 'neutral'
    doc.getElementById('boot-shell')?.removeAttribute('data-branded')
    doc.title = 'Loading…'
  }
}

export function awaitSchoolBrandSession(subject?: string | null, doc = currentDocument()) {
  const matchingHint = Boolean(subject && readHint()?.subject === identityTag(subject))
  const brandedBoot = doc?.documentElement.dataset.bootBrand === 'school'
  assign(null, doc, pending || brand.source === 'school' || brandedBoot || matchingHint)
}

/** Cached pages may have missed a sign-out or account switch in another tab. */
export function schoolBrandNeedsRecheck(subject: string) {
  return (pending || brand.source === 'school') && readHint()?.subject !== identityTag(subject)
}

/** True while a school-branded view waits for its current Rails session. */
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
    if (brand.source === 'school' && (event.key === null || (event.key === SCHOOL_BRAND_HINT_KEY && event.newValue === null))) {
      awaitSchoolBrandSession()
    }
  })
}

/** The school's tab icon on signed-in app pages and the platform's on Support. */
const ICON_ATTRIBUTES = ['href', 'type', 'sizes'] as const
type IconAttributes = Record<(typeof ICON_ATTRIBUTES)[number], string | null>
const originalIcons = new WeakMap<HTMLLinkElement, IconAttributes>()
const neutralIcon = 'data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22/%3E'
export function applySchoolFavicon(pathname: string, doc: Document = document) {
  const app = surfaceForPath(pathname) === 'app'
  const href = app && pending ? neutralIcon : app && brand.source === 'school'
    ? brand.logoSrc || initialTile(brand.schoolShortName || brand.schoolName, brand.accentColor ? schoolPalette(brand.accentColor).light.action : '#334155')
    : null
  const icon = isSupportPath(pathname) ? { href: HAFA_CLASS_SUPPORT_ICON, type: 'image/png', sizes: '48x48' }
    : href ? { href, type: null, sizes: null } : null
  doc.querySelectorAll<HTMLLinkElement>('link[rel~="icon"]').forEach((link) => {
    let original = originalIcons.get(link)
    if (!original) {
      original = { href: link.getAttribute('href'), type: link.getAttribute('type'), sizes: link.getAttribute('sizes') }
      originalIcons.set(link, original)
    }
    const next = icon ?? original
    for (const attribute of ICON_ATTRIBUTES) {
      const value = next[attribute]
      if (link.getAttribute(attribute) === value) continue
      if (value === null) link.removeAttribute(attribute)
      else link.setAttribute(attribute, value)
    }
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
