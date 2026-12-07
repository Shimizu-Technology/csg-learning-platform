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

/**
 * Drops `&`-separated parameters by name, leaving every other one byte-for-byte as
 * written. Each part is read as written: the leading `&` stops URLSearchParams
 * from dropping a part's own leading `?`, which only the start of the whole string loses.
 */
function withoutParams(params: string, names: string[]) {
  return params.split('&').filter((part) => {
    const name = new URLSearchParams(`&${part}`).keys().next().value
    return !part || name === undefined || !names.includes(name)
  }).join('&')
}

/**
 * True when Hafa Code, parsing `href` as hafa-code's readLessonLaunch does, reads
 * no `helper`, or, with `returnHref`, exactly one `helper=1` and no `return`
 * other than `returnHref`.
 */
function readsAsBuilt(href: string, returnHref: string | null) {
  let url: URL
  try {
    url = new URL(href)
  } catch {
    return false
  }
  const { hash, query } = linkParams(url)
  const helpers = [...hash.getAll('helper'), ...query.getAll('helper')]
  if (returnHref === null) return helpers.length === 0
  const returns = [...hash.getAll('return'), ...query.getAll('return')]
  return helpers.length === 1 && helpers[0] === '1' && returns.length > 0 && returns.every((value) => value === returnHref)
}

/**
 * Adds `return` and `returnLabel` to a Hafa starter link's hash, and `helper=1`
 * when `lessonReturn.hintHelper` is set. A link whose every `return` points to this
 * same lesson gets the block anchor, a cohort and the flag in one return instead
 * (see sameLessonReturn); one with any other `return` is left as written, apart
 * from a `helper` flag, which only Learn sets. The flag stays only when Hafa Code,
 * reading the finished link, finds it once and next to this lesson's return alone
 * (see readsAsBuilt). Returns the link unchanged when it is not a Hafa starter link
 * or the return URL is not an absolute http(s) URL.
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

  // Build from the parsed URL, which has already dropped the tabs and newlines the
  // browser ignores, so the output holds exactly the parameters read above. Edit
  // parameter by parameter rather than re-serialize so the project payload stays intact.
  // URLSearchParams drops one leading `?` from the hash, so drop it first and write a
  // `?` left at the front as `%3F`: a `?return` or `?helper` key stays that key.
  const search = withoutParams(url.search.slice(1), dropped)
  const existing = withoutParams(url.hash.replace(/^#\??/, ''), dropped).replace(/&+$/, '').replace(/^\?/, '%3F')
  const build = (params: URLSearchParams) => {
    const fragment = [existing, params.toString()].filter(Boolean).join('&')
    return `${url.origin}${url.pathname}${search ? `?${search}` : ''}${fragment ? `#${fragment}` : ''}`
  }

  // Keep the flag only if Hafa Code reads it next to this lesson's return and nothing else.
  if (returnUrl && lessonReturn.hintHelper && isBlockReturn(returnUrl)) {
    const flagged = new URLSearchParams(extra)
    flagged.set('helper', '1')
    const withFlag = build(flagged)
    if (readsAsBuilt(withFlag, returnUrl.href)) return withFlag
  }
  const plain = build(extra)
  if (readsAsBuilt(plain, null)) return plain
  // Last resort: re-serialize, which round-trips exactly through Hafa Code's parse.
  const { hash: hashOut, query: queryOut } = linkParams(url)
  for (const name of dropped) {
    hashOut.delete(name)
    queryOut.delete(name)
  }
  extra.forEach((value, name) => hashOut.append(name, value))
  const searchOut = queryOut.toString()
  const fragmentOut = hashOut.toString()
  return `${url.origin}${url.pathname}${searchOut ? `?${searchOut}` : ''}${fragmentOut ? `#${fragmentOut}` : ''}`
}
