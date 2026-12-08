import { Platform } from 'react-native';
import policy from '../../../api/config/web_handoff_policy.json';

// App Store Guideline 3.1.1: iOS never hands off to the course catalog or checkout.
const IOS_BLOCKED_PATH = /^\/courses(?:\/|$)/;

export function canHandoff(path: unknown, user: { is_staff?: boolean; is_admin?: boolean; is_platform_owner?: boolean } | null): path is string {
  if (!user || typeof path !== 'string') return false;
  // Hafa Code hand-off data stays in the browser it was sent to; it is never posted for a web hand-off.
  if (/handoff=/i.test(path)) return false;
  // The platform owner's worrying-message alert, exactly: it opens at any school, so only the owner hands off to it.
  if (new RegExp(`^(?:${policy.owner_only_pattern})$`).test(path)) return user.is_platform_owner === true;
  const base = path.split(/[?#]/, 1)[0];
  if (Platform.OS === 'ios' && IOS_BLOCKED_PATH.test(base)) return false;
  if (!(new RegExp(`^(?:${policy.path_pattern})$`).test(base) || new RegExp(`^(?:${policy.recording_pattern})$`).test(path))) return false;
  if (policy.admin_only_paths.includes(base) && !user.is_admin) return false;
  if (base.startsWith('/admin') && !user.is_staff) return false;
  if (base !== '/admin/meetings') return true;
  if (path.includes('#') || path.split('?').length > 2) return false;
  if (!path.includes('?')) return true;
  const pairs = [...new URLSearchParams(path.split('?')[1])];
  return pairs.length > 0 && new Set(pairs.map(([key]) => key)).size === pairs.length && pairs.every(([key, value]) => policy.meeting_query_keys.includes(key) && /^[1-9]\d*$/.test(value));
}
