import { fromWebPath, toNativeHref, toWebPath, type RecordDestination } from './record-destination';

/**
 * Where a file review notification opens in the app: the learner's Resources
 * or the staff Files screen, with the item to open. Null for anything else.
 */
export function cohortFileNotificationPath(path: unknown) {
  if (typeof path !== 'string') return null;
  const learner = path.match(/^\/resources\?cohort_id=([1-9]\d*)&file=([1-9]\d*)$/);
  if (learner) return path;
  const staff = path.match(/^\/admin\/cohorts\/([1-9]\d*)\?tab=files&student=([1-9]\d*)&file=([1-9]\d*)$/);
  if (staff) return `/staff/files?cohort_id=${staff[1]}&student=${staff[2]}&file=${staff[3]}`;
  return /^\/staff\/files\?cohort_id=[1-9]\d*&student=[1-9]\d*&file=[1-9]\d*$/.test(path) ? path : null;
}

const SIMPLE = new Set(['/', '/profile', '/meetings', '/learn', '/resources', '/recordings', '/updates', '/messages', '/staff/grading', '/staff/support']);
export function descriptorFromPath(value: string): RecordDestination | null {
  if (/[\s\\]/.test(value) || value.startsWith('//') || value.split('?').length > 2 || value.split('#').length > 2) return null;
  const web = fromWebPath(value);
  if (web) return web;
  const [base, query] = value.split('?');
  const params = new URLSearchParams(query);
  const routes: [RegExp, string][] = [
    [/^\/lesson\/([1-9]\d*)$/, '/lessons/'], [/^\/module\/([1-9]\d*)$/, '/modules/'],
    [/^\/conversation\/channel\/([1-9]\d*)$/, '/messages/'], [/^\/conversation\/dm\/([1-9]\d*)$/, '/messages/dm/'],
    [/^\/staff\/submission\/([1-9]\d*)$/, '/admin/submissions/'], [/^\/staff\/support\/([1-9]\d*)$/, '/admin/help-requests/'],
    [/^\/staff\/intervention\/([1-9]\d*)$/, '/admin/interventions/'], [/^\/cohort\/([1-9]\d*)$/, '/cohorts/'],
  ];
  for (const [pattern, prefix] of routes) {
    const match = base.match(pattern);
    if (!match) continue;
    const block = params.getAll('block_id').length === 1 ? params.get('block_id') : null;
    params.delete('block_id');
    return fromWebPath(`${prefix}${match[1]}?${params}${block && /^[1-9]\d*$/.test(block) ? `#block-${block}` : ''}`);
  }
  const recording = base.match(/^\/recording\/([1-9]\d*|legacy-[1-9]\d*-[1-9]\d*)$/);
  if (recording) return { kind: 'recording', id: recording[1], context: Object.fromEntries([...new Set(params.keys())].filter(key => params.getAll(key).length === 1).map(key => [key, params.get(key)])), anchor: {} };
  return null;
}

export function isAllowedNotificationPath(value: unknown): value is string {
  if (typeof value !== 'string') return false;
  if (value === '/link-unavailable' || /^\/thread\/[1-9]\d*$/.test(value) || /^\/cohort\/[1-9]\d*\/schedule$/.test(value)) return true;
  if (value.startsWith('/link-unavailable?path=')) return webFallbackPath(new URLSearchParams(value.split('?')[1]).get('path')) === value;
  if (SIMPLE.has(value) || /^\/staff\/student\/[1-9]\d*$/.test(value) || /^\/recording\/(?:recording|uploaded)-[1-9]\d*$/.test(value)) return true;
  if (cohortFileNotificationPath(value) === value) return true;
  const canonical = toNativeHref(descriptorFromPath(value)) ?? legacyNativePath(value);
  return canonical === value || canonical === value.replace('?messageId=', '?message_id=');
}

/** New descriptor first; legacy stored paths are parsed at this boundary. */
export function mobileNotificationPath(value: unknown, messageId?: unknown, legacyPath?: unknown): string {
  if (value === '/profile#download-my-work') return '/profile';
  // A file review notice opens the item itself, not just its cohort.
  const filePath = cohortFileNotificationPath(value);
  if (filePath) return filePath;
  const descriptor = typeof value === 'string' ? descriptorFromPath(value) : value;
  let canonical = toNativeHref(descriptor);
  if (!canonical && toWebPath(descriptor)) return webFallbackPath(toWebPath(descriptor));
  if (!canonical && legacyPath !== undefined) return mobileNotificationPath(legacyPath, messageId);
  if (canonical && descriptor && typeof descriptor === 'object' && 'kind' in descriptor && ['dm', 'channel'].includes(String(descriptor.kind)) && !/[?&]message_id=/.test(canonical) && /^[1-9]\d*$/.test(String(messageId))) canonical += `${canonical.includes('?') ? '&' : '?'}message_id=${messageId}`;
  if (canonical) return canonical;
  const legacy = legacyNativePath(value);
  if (legacy) return legacy;
  if (isAllowedNotificationPath(value)) return value;
  if (typeof value === 'string' && /^\/thread\/[1-9]\d*$/.test(value)) return value;
  if (typeof value === 'string' && /^\/cohort\/[1-9]\d*\/schedule$/.test(value)) return value;
  if (value === '/staff/curriculum') return '/learn';
  if (typeof value === 'string' && /^\/admin\/cohorts\/[1-9]\d*\/schedule$/.test(value)) return value.replace('/admin/cohorts/', '/cohort/');
  if (value === '/materials') return '/learn';
  if (value === '/admin/content') return '/learn';
  if (value === '/dashboard') return '/';
  if (value === '/admin/grading') return '/staff/grading';
  if (value === '/admin/support') return '/staff/support';
  const webPath = typeof value === 'string' ? value : toWebPath(value);
  return webFallbackPath(webPath);
}

/**
 * A readable notification title. Notifications created before the API used
 * the lesson title as a fallback can end in "requested a redo on" or
 * "graded : A" when the exercise had no title of its own.
 */
export function notificationTitle(item: { title?: string | null; notification_type?: string | null }) {
  const title = (item.title || '').trim();
  if (!title) return item.notification_type === 'redo' ? 'Redo requested' : 'New update';
  return title.replace(/ (requested a redo on|graded)\s*(?=:|$)/, ' $1 your exercise');
}

function legacyNativePath(value: unknown): string | null {
  if (typeof value === 'string' && !/[\s\\#]/.test(value)) {
    const [base, query] = value.split('?');
    if (base === '/updates' || /^\/recording\/(?:uploaded|recording)-[1-9]\d*$/.test(base)) {
      const input = new URLSearchParams(query);
      const params = new URLSearchParams();
      for (const key of base === '/updates' ? ['cohort_id', 'announcement_id'] : ['cohort_id']) {
        const entry = input.getAll(key);
        if (entry.length === 1 && /^[1-9]\d*$/.test(entry[0])) params.set(key, entry[0]);
      }
      return base + (params.size ? `?${params}` : '');
    }
  }
  return null;
}

// A path carrying a Hafa Code hand-off marker never reaches "Open on the web".
export function webFallbackPath(path: unknown): string {
  return typeof path === 'string' && path.startsWith('/') && !path.startsWith('//') && !/[\s\\]/.test(path) && !path.startsWith('/link-unavailable') && !/handoff=/i.test(path)
    ? `/link-unavailable?path=${encodeURIComponent(path)}` : '/link-unavailable';
}
// Native routes that only instructors and admins can use. Learners get the
// standard link fallback instead of a staff screen they cannot leave.
const STAFF_ONLY_ROUTE = /^\/(?:(?:staff|admin)(?:[/?#]|$)|cohort\/[1-9]\d*\/schedule(?:[?#]|$)|recordings\/(?:link|upload)(?:[?#]|$)|manage-communications(?:[?#]|$))/;
export function requiresStaff(path: string): boolean {
  const source = path.startsWith('/link-unavailable?') ? new URLSearchParams(path.split('?')[1]).get('path') || '' : path;
  return STAFF_ONLY_ROUTE.test(source);
}

/** The route a viewer may open: learners never land on a staff-only screen. */
export function routeForViewer(path: string, user: { is_staff?: boolean } | null | undefined): string {
  return !user?.is_staff && requiresStaff(path) ? '/link-unavailable' : path;
}
