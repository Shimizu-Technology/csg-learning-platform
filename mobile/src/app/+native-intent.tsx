import { queueIncomingLink } from '@/lib/incoming-link';
import { holdSchoolInvitation } from '@/lib/school-invitation';
export function redirectSystemPath({ path }: { path: string; initial: boolean }) {
  // Clerk consumes this callback itself; it must not replace a held content link.
  if (path === '/' || /^(?:(?:csgconnect|csglearn|hafaclass|exp\+csg-connect):\/{2,3}|\/)oauth-callback(?:[?#]|$)/.test(path)) return '/';
  // A development build opens itself with its launcher URL; it is not a content link.
  if (/^exp\+csg-connect:\/\/expo-development-client(?:[/?#]|$)/.test(path)) return '/';
  if (holdSchoolInvitation(path)) return '/';
  queueIncomingLink(path);
  return '/';
}
