import { brand } from './brand';
import { mobileNotificationPath } from './notification-path';
import { normalizeSchoolSlug } from './school-context';
type IncomingTarget = { path: string; schoolSlug: string | null };
let pending: IncomingTarget | null = null;
const listeners = new Set<() => void>();
export function peekIncomingTarget() { return pending; }
export function peekIncomingLink() { return pending?.path ?? null; }
export function takeIncomingLink() { const path = peekIncomingLink(); pending = null; return path; }
export function subscribeIncomingLink(listener: () => void) { listeners.add(listener); return () => { listeners.delete(listener); }; }
// A Hafa Code hand-off carries a learner's code in its fragment. It belongs in the
// browser; the app never keeps the fragment, the hint marker or the hand-off ids.
const HANDOFF_FRAGMENT = /^#handoff=/i;
const HANDOFF_ID = /^[1-9][0-9]{0,17}$/;
const isHandoffPath = (pathname: string) => ['/hint-handoff', '/hint-handoff/'].includes(pathname.toLowerCase());
function handoffParam(url: URL, key: string) {
  const values = url.searchParams.getAll(key);
  return values.length === 1 && HANDOFF_ID.test(values[0]) ? values[0] : null;
}
/** The lesson a hand-off opens, at its block, with nothing from the hand-off itself; null when the lesson is invalid. */
function handoffLessonPath(url: URL) {
  const lesson = handoffParam(url, 'lesson');
  if (!lesson) return null;
  const cohort = handoffParam(url, 'cohort_id');
  const block = handoffParam(url, 'block');
  return `/lessons/${lesson}${cohort ? `?cohort_id=${cohort}` : ''}${block ? `#block-${block}` : ''}`;
}

function incomingTarget(path: string): IncomingTarget {
  const unavailable = { path: '/link-unavailable', schoolSlug: null };
  try {
    let value = path;
    if (!path.startsWith('/')) {
      const url = new URL(path);
      if (url.protocol === 'https:' && url.origin === new URL(brand.appUrl).origin) value = url.pathname + url.search + url.hash;
      else if (['csglearn:', 'csgconnect:', 'hafaclass:'].includes(url.protocol)) value = (url.host ? '/' + url.host : '') + url.pathname + url.search + url.hash;
      else return unavailable;
    }
    const url = new URL(value, brand.appUrl);
    if (url.origin !== new URL(brand.appUrl).origin || value.startsWith('//')) return unavailable;
    if (isHandoffPath(url.pathname)) {
      const lessonPath = handoffLessonPath(url);
      return { path: lessonPath ? mobileNotificationPath(lessonPath) : unavailable.path, schoolSlug: null };
    }
    // Strip on every URL, not only the expected ones, so no fallback path can carry hand-off data.
    const dropHash = HANDOFF_FRAGMENT.test(url.hash) || (/^\/lessons\/[1-9]\d*$/.test(url.pathname) && url.hash !== '' && !/^#block-[1-9]\d*$/.test(url.hash));
    const dropHint = url.searchParams.has('hint');
    if (dropHash || dropHint) {
      if (dropHash) url.hash = '';
      if (dropHint) url.searchParams.delete('hint');
      value = url.pathname + url.search + url.hash;
    }
    const rawSchool = url.searchParams.get('school_slug');
    // The same rule the web fallback uses: anything that looks like hand-off data drops the link.
    if (rawSchool !== null && /handoff=/i.test(rawSchool)) return unavailable;
    // Defer school validation until the session reveals whether selection is enabled.
    const schoolSlug = normalizeSchoolSlug(rawSchool) ?? rawSchool;
    if (rawSchool !== null) {
      url.searchParams.delete('school_slug');
      value = url.pathname + url.search + url.hash;
    }
    const destination = mobileNotificationPath(value);
    return { path: destination, schoolSlug: destination === '/link-unavailable' ? null : schoolSlug };
  } catch { return unavailable; }
}
export function incomingPath(path: string) { return incomingTarget(path).path; }
export function queueIncomingLink(path: string) { pending = incomingTarget(path); listeners.forEach(listener => listener()); }

export function clearIncomingLink() { pending = null; listeners.forEach(listener => listener()); }
