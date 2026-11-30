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
    const rawSchool = url.searchParams.get('school_slug');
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
