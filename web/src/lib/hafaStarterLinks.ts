/**
 * Hafa Code lesson starter links (see hafa-code docs/LEARN_STARTER_LINKS.md).
 *
 * Course content links to a starter without knowing the Learn lesson id. When the
 * link renders inside a lesson, Learn appends `return` (this lesson's URL) and
 * `returnLabel` (the lesson title) to the link's hash so Hafa Code can show
 * "Back to your lesson". The hash keeps the lesson URL out of Hafa server logs.
 *
 * When the hint helper is available for this learner on the block, Learn also adds
 * `helper=1` next to `return`, and Hafa Code shows Get a hint (hafa-code
 * docs/LEARN_STARTER_LINKS.md, "Get a hint"). Hafa Code reads the flag only with a
 * `/lessons/<id>#block-<id>` return.
 */
import { brand } from './brand'

export const HAFA_CODE_ORIGIN = 'https://code.shimizu-technology.com'

const COHORT_ID = /^[1-9]\d{0,9}$/
const LESSON_PATH = /^\/lessons\/[1-9]\d{0,17}$/
const BLOCK_HASH = /^#block-[1-9]\d{0,17}$/

export interface LessonReturn {
  /** Absolute lesson URL on this Learn origin. */
  url: string
  /** Lesson title shown next to "Back to your lesson". */
  label?: string | null
  /**
   * The hint helper is available for this learner on this block right now (the
   * lesson payload's `study_helper_panel`). Adds `helper=1`.
   */
  hintHelper?: boolean
}

function parseHafaUrl(href: string): URL | null {
  let url: URL
  try {
    url = new URL(href)
  } catch {
    return null
  }
  if (url.protocol !== 'https:' || url.origin !== HAFA_CODE_ORIGIN || url.username || url.password) return null
  return url
}

function linkParams(url: URL) {
  return {
    hash: new URLSearchParams(url.hash.replace(/^#/, '')),
    query: new URLSearchParams(url.search),
  }
}

/** True for an https://code.shimizu-technology.com link that opens a project or lesson starter. */
export function isHafaStarterLink(href: string | null | undefined): href is string {
  if (!href) return false
  const url = parseHafaUrl(href)
  if (!url) return false
  const { hash, query } = linkParams(url)
  return hash.has('project') || hash.has('starter') || query.has('project') || query.has('starter')
}

/**
 * The URL Hafa Code should send the learner back to: origin and path, the
 * non-secret `cohort_id` that keeps their cohort selected, and an optional block
 * anchor. Other query parameters and the current hash are dropped.
 */
export function lessonReturnUrl(location: Pick<Location, 'origin' | 'pathname' | 'search'>, anchor?: string | null) {
  const cohortId = new URLSearchParams(location.search).get('cohort_id')
  const query = cohortId && COHORT_ID.test(cohortId) ? `?cohort_id=${cohortId}` : ''
  const hash = anchor && /^[A-Za-z][\w-]{0,63}$/.test(anchor) ? `#${anchor}` : ''
  return `${location.origin}${location.pathname}${query}${hash}`
}

function cleanLabel(label: string | null | undefined) {
  // eslint-disable-next-line no-control-regex
  const value = (label ?? '').replace(/[\u0000-\u001f\u007f-\u009f]/g, ' ').replace(/\s+/g, ' ').trim()
  return value ? Array.from(value).slice(0, 80).join('') : null
}

function httpUrl(href: string) {
  try {
    const url = new URL(href)
    return url.protocol === 'https:' || url.protocol === 'http:' ? url : null
  } catch {
    return null
  }
}

/** A lesson return Hafa Code can send Get a hint back to: `/lessons/<id>#block-<id>`. */
function isBlockReturn(url: URL) {
  return LESSON_PATH.test(url.pathname) && BLOCK_HASH.test(url.hash)
}

/**
 * An authored `return` to this same lesson on an allowed Learn origin (the
 * configured Learn origin, or the page's own, which `lessonReturn` is built on),
 * pointed at this block. It keeps its own valid `cohort_id`, so a learner in two
 * cohorts returns to the starter link's cohort, or gets the page's. Null for any
 * other return.
 */
function sameLessonReturn(authored: string, lessonUrl: URL): URL | null {
  if (!isBlockReturn(lessonUrl)) return null
  const url = httpUrl(authored.trim())
  if (!url || url.username || url.password || url.pathname !== lessonUrl.pathname) return null
  if (url.origin !== lessonUrl.origin && url.origin !== new URL(brand.appUrl).origin) return null
  const cohortId = url.searchParams.get('cohort_id')
  if (!cohortId || !COHORT_ID.test(cohortId)) {
    const current = lessonUrl.searchParams.get('cohort_id')
    if (current && COHORT_ID.test(current)) url.searchParams.set('cohort_id', current)
    else url.searchParams.delete('cohort_id')
  }
  url.hash = lessonUrl.hash
  return url
}

/** Drops `&`-separated parameters by name, leaving every other one byte-for-byte as written. */
function withoutParams(params: string, names: string[]) {
  return params.split('&').filter((part) => {
    const name = new URLSearchParams(part).keys().next().value
    return !part || name === undefined || !names.includes(name)
  }).join('&')
}

/**
 * Adds `return` and `returnLabel` to a Hafa starter link's hash, and `helper=1`
 * when `lessonReturn.hintHelper` is set. A link whose every `return` points to this
 * same lesson gets the block anchor, a cohort and the flag in one return instead
 * (see sameLessonReturn); one with any other `return` is left as written, apart
 * from a `helper` flag, which only Learn sets. Returns the link unchanged when it
 * is not a Hafa starter link or the return URL is not an absolute http(s) URL.
 */
export function withLessonReturn(href: string, lessonReturn: LessonReturn | null | undefined): string {
  if (!lessonReturn || !isHafaStarterLink(href)) return href
  const url = parseHafaUrl(href)
  if (!url) return href
  const lessonUrl = httpUrl(lessonReturn.url)
  if (!lessonUrl) return href
  const { hash, query } = linkParams(url)
  // Hafa Code reads the hash's return before the query's.
  const authored = [...hash.getAll('return'), ...query.getAll('return')]
  const returns = authored.map((value) => sameLessonReturn(value, lessonUrl))
  const returnUrl = authored.length === 0 ? lessonUrl : returns.every(Boolean) ? returns[0] : null
  const dropped = returnUrl && authored.length > 0 ? ['return', 'helper'] : ['helper']
  if (!returnUrl && !hash.has('helper') && !query.has('helper')) return href

  const extra = new URLSearchParams()
  if (returnUrl) extra.set('return', returnUrl.href)
  const label = authored.length === 0 ? cleanLabel(lessonReturn.label) : null
  if (label) extra.set('returnLabel', label)
  if (returnUrl && lessonReturn.hintHelper && isBlockReturn(returnUrl)) extra.set('helper', '1')

  // Build from the parsed URL, which has already dropped the tabs and newlines the
  // browser ignores, so the output holds exactly the parameters read above. Edit
  // parameter by parameter rather than re-serialize so the project payload stays intact.
  const search = withoutParams(url.search.slice(1), dropped)
  const existing = withoutParams(url.hash.slice(1), dropped).replace(/&+$/, '')
  const fragment = [existing, extra.toString()].filter(Boolean).join('&')
  return `${url.origin}${url.pathname}${search ? `?${search}` : ''}${fragment ? `#${fragment}` : ''}`
}
