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

/**
 * A parsed URL's origin with the host in lowercase, or null when it has credentials
 * or a host the browser could still rewrite. React Native's URL polyfills skip the
 * browser's IDNA mapping, so they can leave a host mixed-case, percent-encoded or
 * non-ASCII (fullwidth letters, ideographic full stops, soft hyphens) that Safari
 * turns into another host. Those hosts are never ours here, so a link with one gets
 * no flag.
 */
function plainOrigin(url: URL) {
  if (url.username || url.password || !/^[\x21-\x7e]+$/.test(url.hostname) || url.hostname.includes('%')) return null;
  return `${url.protocol}//${url.hostname.toLowerCase()}${url.port ? `:${url.port}` : ''}`;
}

function parseHafaUrl(href: string): URL | null {
  let url: URL;
  try {
    url = new URL(href);
  } catch {
    return null;
  }
  return url.protocol === 'https:' && plainOrigin(url) === HAFA_CODE_ORIGIN ? url : null;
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
  const learnOrigin = plainOrigin(new URL(LEARN_WEB_ORIGIN));
  if (!learnOrigin || plainOrigin(url) !== learnOrigin || plainOrigin(lessonReturn) !== learnOrigin) return null;
  if (!/^\/lessons\/[1-9]\d*$/.test(url.pathname) || url.pathname !== lessonReturn.pathname) return null;
  const cohorts = url.searchParams.getAll('cohort_id');
  const target = new URL(`${LEARN_WEB_ORIGIN}${lessonReturn.pathname}${lessonReturn.search}${lessonReturn.hash}`);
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

/** A link to open and whether it carries the `helper=1` Learn placed, which the browser exit must keep. */
export interface StarterTarget {
  href: string;
  keepHelper: boolean;
}

/**
 * The link with `helper=1` when asked for, as long as Hafa Code, reading that exact
 * link, finds one `helper` and no `return` but Learn's. Otherwise the link without it.
 */
function withCheckedFlag(link: (helper: boolean) => string, helper: boolean, returnUrl: string): StarterTarget {
  const flagged = link(helper);
  if (!helper) return { href: flagged, keepHelper: false };
  const { hash, query } = hafaParams(flagged);
  const returns = [...hash.getAll('return'), ...query.getAll('return')];
  const helpers = [...hash.getAll('helper'), ...query.getAll('helper')];
  const checked = helpers.length === 1 && returns.length > 0 && returns.every((value) => value === returnUrl);
  return checked ? { href: flagged, keepHelper: true } : { href: link(false), keepHelper: false };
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
  return starterTarget(href, lessonReturn).href;
}

/**
 * What a link in authored content opens: a starter link through withLessonReturn,
 * keeping the flag only when Learn placed it itself. Every other link, whatever its
 * host, has its `helper` parameters removed when it leaves the app (withoutHelperParams).
 */
export function starterTarget(href: string, lessonReturn: LessonReturn | null | undefined): StarterTarget {
  const plain = { href, keepHelper: false };
  if (!isHafaStarterLink(href)) return plain;
  const url = parseHafaUrl(href);
  if (!url) return plain;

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
    return `${HAFA_CODE_ORIGIN}${url.pathname}${finalSearch ? `?${finalSearch}` : ''}${finalHash ? `#${finalHash}` : ''}`;
  };
  const withoutHelper = { href: hash.has('helper') || query.has('helper') ? build(search, existing) : href, keepHelper: false };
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

/** A parameter Hafa Code could read as `helper`, even behind a leading `?` or with control characters in the key. */
function isHelperPart(part: string) {
  const name = paramKey(part);
  return name !== undefined && name.replace(/[\u0000-\u001f\u007f]/g, '').replace(/^\?+/, '') === 'helper';
}

/**
 * The link without any `helper` parameter in its query or hash, for every link the
 * app opens outside itself except a starter link Learn flagged (starterTarget). It
 * reads the raw text the way the browser and Hafa Code would, without trusting the
 * app's URL parser or the host: the browser drops tabs and newlines and the leading
 * and trailing control characters, and Hafa Code drops one leading `?` from the hash.
 * Returns the link exactly as written when it has no `helper`.
 */
export function withoutHelperParams(href: string): string {
  const link = href.replace(/[\t\n\r]/g, '').replace(/^[\u0000-\u0020]+|[\u0000-\u0020]+$/g, '');
  const hashAt = link.indexOf('#');
  const beforeHash = hashAt < 0 ? link : link.slice(0, hashAt);
  const queryAt = beforeHash.indexOf('?');
  const base = queryAt < 0 ? beforeHash : beforeHash.slice(0, queryAt);
  const query = queryAt < 0 ? '' : beforeHash.slice(queryAt + 1);
  const hash = hashAt < 0 ? '' : link.slice(hashAt + 1).replace(/^\?/, '');
  if (!query.split('&').some(isHelperPart) && !hash.split('&').some(isHelperPart)) return href;
  const kept = (params: string) => literalKeys(params.split('&').filter((part) => !isHelperPart(part)).join('&').replace(/&+$/, ''));
  const finalSearch = kept(query);
  const finalHash = kept(hash);
  return `${base}${finalSearch ? `?${finalSearch}` : ''}${finalHash ? `#${finalHash}` : ''}`;
}

export const DEFAULT_STARTER_LABEL = 'Open starter in Hafa Code';

/** Hints under the starter button: the learner returns with Done, not Hafa's web link. */
export const STARTER_HINTS = {
  submit: 'Run it there, tap Copy code for Learn, then tap Done and paste it here.',
  practice: 'Run it there and try a change. Tap Done to come back to this lesson.',
} as const;

export type StarterHint = keyof typeof STARTER_HINTS;
