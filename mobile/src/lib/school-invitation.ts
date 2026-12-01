import * as SecureStore from 'expo-secure-store';
import { brand } from './brand';

export type SchoolInvitation = { slug: string; token: string };

const storageKey = 'csg-school-invitation';
let pending: SchoolInvitation | null | undefined;
let pendingLoad: Promise<SchoolInvitation | null> | undefined;
let storageWrite = Promise.resolve();
const listeners = new Set<() => void>();

function parseInvitation(params: URLSearchParams): SchoolInvitation | null {
  const slug = params.get('school');
  const token = params.get('invite');
  return slug && /^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(slug) && token && /^[\w=+/-]{1,1024}$/.test(token)
    ? { slug, token }
    : null;
}

function saveInvitation(invitation: SchoolInvitation | null) {
  storageWrite = storageWrite.then(() => {
    if (!invitation) return SecureStore.deleteItemAsync(storageKey);
    const value = new URLSearchParams({ school: invitation.slug, invite: invitation.token }).toString();
    return SecureStore.setItemAsync(storageKey, value);
  }).catch(() => undefined); // The current process can still redeem from memory.
  return storageWrite;
}

export function holdSchoolInvitation(path: string): boolean {
  try {
    const url = new URL(path, brand.appUrl);
    const web = url.origin === new URL(brand.appUrl).origin;
    const native = ['csglearn:', 'csgconnect:', 'hafaclass:'].includes(url.protocol);
    const pathname = native && url.host ? '/' + url.host + url.pathname.replace(/^\/$/, '') : url.pathname;
    if (!(web || native) || !['/school-invitation', '/sign-in'].includes(pathname)) return false;
    const invitation = parseInvitation(url.searchParams);
    if (!invitation) return false;
    if (pending?.slug !== invitation.slug || pending.token !== invitation.token) {
      pending = invitation;
      saveInvitation(invitation);
      listeners.forEach(listener => listener());
    }
    return true;
  } catch {
    return false;
  }
}

export function peekSchoolInvitation() { return pending; }

export async function loadSchoolInvitation(): Promise<SchoolInvitation | null> {
  if (pending !== undefined) return pending;
  pendingLoad ??= SecureStore.getItemAsync(storageKey)
    .then((value) => parseInvitation(new URLSearchParams(value ?? '')))
    .catch(() => null)
    .then((stored) => {
      if (pending === undefined) pending = stored;
      return pending;
    });
  return pendingLoad;
}

export function clearSchoolInvitation(invitation?: SchoolInvitation) {
  if (invitation && pending !== invitation) return;
  pending = null;
  return saveInvitation(null);
}

export function subscribeSchoolInvitation(listener: () => void) {
  listeners.add(listener);
  return () => { listeners.delete(listener); };
}
