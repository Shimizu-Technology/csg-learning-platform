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
  const url = parseHafaUrl(href);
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

/**
 * The parameters Hafa Code reads (hafa-code#84): the query through `URL`, the hash
 * through `URLSearchParams(hash.replace(/^#/, ''))`, which drops one leading `?`.
 */
function hafaParams(link: string) {
  const url = new URL(link);
  return { hash: new URLSearchParams(url.hash.replace(/^#/, '')), query: url.searchParams };
}

/** A part's key where it sits, without the leading `?` URLSearchParams drops only from a whole string. */
const paramKey = (part: string) => new URLSearchParams(`&${part}`).keys().next().value;

/** Drops `&`-separated parameters by name, leaving every other part byte-for-byte as written. */
function withoutParams(params: string, names: string[]) {
  return params.split('&').filter((part) => {
    const name = paramKey(part);
    return !part || name === undefined || !names.includes(name);
  }).join('&');
}

/**
 * Percent-encodes a leading `?` in each part, so a `?return` or `?helper` key that
 * ends up first in the hash stays that key instead of losing its `?` to URLSearchParams.
 */
function literalKeys(params: string) {
  return params.split('&').map((part) => part.replace(/^\?/, '%3F')).join('&');
}

/** Replaces each `return` in a query or hash string, leaving every other part byte-for-byte. */
function replaceReturn(params: string, returnUrl: string, helper: boolean) {
  let placed = false;
  const parts = params.split('&').flatMap((part) => {
    if (paramKey(part) !== 'return') return [part];
    const next = [new URLSearchParams({ return: returnUrl }).toString(), ...(helper && !placed ? ['helper=1'] : [])];
    placed = true;
    return next;
  });
  return parts.join('&');
}

/**
 * The link with `helper=1` when asked for, as long as Hafa Code, reading that exact
 * link, finds one `helper` and no `return` but Learn's. Otherwise the link without it.
 */
function withCheckedFlag(link: (helper: boolean) => string, helper: boolean, returnUrl: string) {
  const flagged = link(helper);
  if (!helper) return flagged;
  const { hash, query } = hafaParams(flagged);
  const returns = [...hash.getAll('return'), ...query.getAll('return')];
  const helpers = [...hash.getAll('helper'), ...query.getAll('helper')];
  return helpers.length === 1 && returns.length > 0 && returns.every((value) => value === returnUrl) ? flagged : link(false);
}

/**
 * Adds `return`, `returnLabel` and, when the helper is available, `helper=1` to
 * a Hafa starter link's hash. A link whose every `return` points to this same
 * lesson on the Learn origin gets this block's anchor and the flag instead; a
 * link with any other `return` is left alone. An authored `helper` is always
 * dropped, so only the server's availability turns on Get a hint. Returns the
 * link exactly as written when it is not a Hafa starter link or nothing changes.
 */
export function withLessonReturn(href: string, lessonReturn: LessonReturn | null | undefined): string {
  if (!isHafaStarterLink(href)) return href;
  const url = parseHafaUrl(href);
  if (!url) return href;

  // Build from the parsed URL, which has already dropped the tabs and newlines the
  // browser ignores, so the output holds exactly the parameters read here. Edit
  // parameter by parameter rather than re-serialize so the project payload stays intact.
  const { hash, query } = linkParams(url);
  const search = withoutParams(url.search.slice(1), ['helper']);
  // Hafa Code's URLSearchParams drops one leading `?` from the hash; literalKeys keeps
  // any other `?` key from taking its place.
  const existing = withoutParams(url.hash.replace(/^#\??/, ''), ['helper']).replace(/&+$/, '');
  const build = (nextSearch: string, nextHash: string) => {
    const finalSearch = literalKeys(nextSearch);
    const finalHash = literalKeys(nextHash);
    return `${url.origin}${url.pathname}${finalSearch ? `?${finalSearch}` : ''}${finalHash ? `#${finalHash}` : ''}`;
  };
  const withoutHelper = hash.has('helper') || query.has('helper') ? build(search, existing) : href;
  if (!lessonReturn) return withoutHelper;

  let returnUrl: URL;
  try {
    returnUrl = new URL(lessonReturn.url);
  } catch {
    return withoutHelper;
  }
  if (returnUrl.protocol !== 'https:' && returnUrl.protocol !== 'http:') return withoutHelper;

  const helper = lessonReturn.helper === true;
  // Hafa Code reads the hash's return before the query's.
  const authored = [...hash.getAll('return'), ...query.getAll('return')];
  if (authored.length > 0) {
    const returns = authored.map((value) => sameLessonReturn(value, returnUrl));
    const target = returns[0];
    if (!target || !returns.every(Boolean)) return withoutHelper;
    return withCheckedFlag((flag) => build(
      query.has('return') ? replaceReturn(search, target, flag && !hash.has('return')) : search,
      hash.has('return') ? replaceReturn(existing, target, flag) : existing,
    ), helper, target);
  }

  return withCheckedFlag((flag) => {
    const extra = new URLSearchParams({ return: returnUrl.href });
    const label = cleanLabel(lessonReturn.label);
    if (label) extra.set('returnLabel', label);
    if (flag) extra.set('helper', '1');
    return build(search, [existing, extra.toString()].filter(Boolean).join('&'));
  }, helper, returnUrl.href);
}

export const DEFAULT_STARTER_LABEL = 'Open starter in Hafa Code';

/** Hints under the starter button: the learner returns with Done, not Hafa's web link. */
export const STARTER_HINTS = {
  submit: 'Run it there, tap Copy code for Learn, then tap Done and paste it here.',
  practice: 'Run it there and try a change. Tap Done to come back to this lesson.',
} as const;

export type StarterHint = keyof typeof STARTER_HINTS;
