import { brand } from './brand'
/**
 * Hafa Code lesson starter links (see hafa-code docs/LEARN_STARTER_LINKS.md).
 *
 * Course content links to a starter without knowing the Learn lesson id. When
 * the link renders inside a lesson, Learn appends `return` (the lesson's web
 * URL) and `returnLabel` (the lesson title) to the link's hash. Hafa Code only
 * shows its lesson bar, including "Copy code for Learn", when a valid `return`
 * is present, and it only accepts https://learn.codeschoolofguam.com. Mirrors
 * the web app's `hafaStarterLinks`.
 */
export const HAFA_CODE_ORIGIN = 'https://code.shimizu-technology.com';
export const LEARN_WEB_ORIGIN = `${brand.appUrl}`;

export interface LessonReturn {
  url: string;
  label?: string | null;
  /** The server says the study helper is available on this block now (`study_helper_panel`). Adds `helper=1`. */
  helper?: boolean;
}

function parseHafaUrl(href: string): URL | null {
  let url: URL;
  try {
    url = new URL(href);
  } catch {
    return null;
  }
  if (url.protocol !== 'https:' || url.origin !== HAFA_CODE_ORIGIN || url.username || url.password) return null;
  return url;
}

function linkParams(url: URL) {
  return {
    hash: new URLSearchParams(url.hash.replace(/^#/, '')),
    query: new URLSearchParams(url.search),
  };
}

/** True for an https://code.shimizu-technology.com link that opens a project or lesson starter. */
export function isHafaStarterLink(href: string | null | undefined): href is string {
  if (!href) return false;
  const url = parseHafaUrl(href.trim());
  if (!url) return false;
  const { hash, query } = linkParams(url);
  return hash.has('project') || hash.has('starter') || query.has('project') || query.has('starter');
}

/** The web lesson URL Hafa Code's "Back to your lesson" points to, at the block when given. */
export function webLessonUrl(lessonId: number, cohortId?: number | null, blockId?: number | null) {
  const query = cohortId && Number.isInteger(cohortId) && cohortId > 0 ? `?cohort_id=${cohortId}` : '';
  const anchor = blockId && Number.isInteger(blockId) && blockId > 0 ? `#block-${blockId}` : '';
  return `${LEARN_WEB_ORIGIN}/lessons/${lessonId}${query}${anchor}`;
}

function cleanLabel(label: string | null | undefined) {
  const value = (label ?? '').replace(/[\u0000-\u001f\u007f-\u009f]/g, ' ').replace(/\s+/g, ' ').trim();
  return value ? Array.from(value).slice(0, 80).join('') : null;
}

/**
 * An authored `return` to this same lesson on the Learn origin, pointed at the
 * lesson return's block. Keeps the authored `cohort_id` when it is a positive
 * integer, otherwise uses the lesson return's. Null for any other return.
 */
function sameLessonReturn(authored: string | null, lessonReturn: URL): string | null {
  let url: URL;
  try {
    url = new URL(authored ?? '');
  } catch {
    return null;
  }
  const learnOrigin = new URL(LEARN_WEB_ORIGIN).origin;
  if (url.origin !== learnOrigin || lessonReturn.origin !== learnOrigin || url.username || url.password) return null;
  if (!/^\/lessons\/[1-9]\d*$/.test(url.pathname) || url.pathname !== lessonReturn.pathname) return null;
  const cohorts = url.searchParams.getAll('cohort_id');
  const target = new URL(lessonReturn.href);
  if (cohorts.length === 1 && /^[1-9]\d{0,9}$/.test(cohorts[0])) target.search = `?cohort_id=${cohorts[0]}`;
  return target.href;
}

const paramKey = (part: string) => new URLSearchParams(part).keys().next().value;

/** Drops any authored `helper` from a query or hash string, leaving every other part byte-for-byte. */
function dropHelper(params: string) {
  return params.split('&').filter((part) => paramKey(part) !== 'helper').join('&');
}

/** Replaces each `return` in a query or hash string and drops any `helper`, leaving every other part byte-for-byte. */
function replaceReturn(params: string, returnUrl: string, helper: boolean) {
  let placed = false;
  const parts = dropHelper(params).split('&').flatMap((part) => {
    if (paramKey(part) !== 'return') return [part];
    const next = [new URLSearchParams({ return: returnUrl }).toString(), ...(helper && !placed ? ['helper=1'] : [])];
    placed = true;
    return next;
  });
  return parts.join('&');
}

/**
 * Adds `return`, `returnLabel` and, when the helper is available, `helper=1` to
 * a Hafa starter link's hash. A link that already names a return to this same
 * lesson on the Learn origin gets this block's anchor and the flag instead; any
 * other authored return is left alone. An authored `helper` is always dropped,
 * so only the server's availability turns on Get a hint. Returns the link
 * unchanged when it is not a Hafa starter link.
 */
export function withLessonReturn(href: string, lessonReturn: LessonReturn | null | undefined): string {
  if (!isHafaStarterLink(href)) return href;
  const source = href.trim();
  const url = parseHafaUrl(source);
  if (!url) return href;

  // Rewrite in place so the project payload stays byte-for-byte intact.
  const hashIndex = source.indexOf('#');
  const base = hashIndex === -1 ? source : source.slice(0, hashIndex);
  const existing = hashIndex === -1 ? '' : source.slice(hashIndex + 1).replace(/&+$/, '');
  const queryIndex = base.indexOf('?');
  const path = queryIndex === -1 ? base : base.slice(0, queryIndex);
  const search = queryIndex === -1 ? '' : base.slice(queryIndex + 1);
  const { hash, query } = linkParams(url);
  const searchWithout = query.has('helper') ? dropHelper(search) : search;
  const hashWithout = hash.has('helper') ? dropHelper(existing) : existing;
  const withoutHelper = query.has('helper') || hash.has('helper')
    ? `${path}${searchWithout ? `?${searchWithout}` : ''}${hashIndex === -1 || !hashWithout ? '' : `#${hashWithout}`}`
    : href;
  if (!lessonReturn) return withoutHelper;

  let returnUrl: URL;
  try {
    returnUrl = new URL(lessonReturn.url);
  } catch {
    return withoutHelper;
  }
  if (returnUrl.protocol !== 'https:' && returnUrl.protocol !== 'http:') return withoutHelper;

  const helper = lessonReturn.helper === true;
  if (hash.has('return') || query.has('return')) {
    const authored = sameLessonReturn(hash.has('return') ? hash.get('return') : query.get('return'), returnUrl);
    if (!authored) return withoutHelper;
    const nextSearch = query.has('return') ? replaceReturn(search, authored, helper && !hash.has('return')) : searchWithout;
    const nextHash = hash.has('return') ? replaceReturn(existing, authored, helper) : hashWithout;
    return `${path}${nextSearch ? `?${nextSearch}` : ''}${hashIndex === -1 && !nextHash ? '' : `#${nextHash}`}`;
  }

  const extra = new URLSearchParams({ return: returnUrl.href });
  const label = cleanLabel(lessonReturn.label);
  if (label) extra.set('returnLabel', label);
  if (helper) extra.set('helper', '1');

  // Append rather than re-serialize so the project payload stays byte-for-byte intact.
  return `${path}${searchWithout ? `?${searchWithout}` : ''}#${hashWithout ? `${hashWithout}&` : ''}${extra.toString()}`;
}

export const DEFAULT_STARTER_LABEL = 'Open starter in Hafa Code';

/** Hints under the starter button: the learner returns with Done, not Hafa's web link. */
export const STARTER_HINTS = {
  submit: 'Run it there, tap Copy code for Learn, then tap Done and paste it here.',
  practice: 'Run it there and try a change. Tap Done to come back to this lesson.',
} as const;

export type StarterHint = keyof typeof STARTER_HINTS;
