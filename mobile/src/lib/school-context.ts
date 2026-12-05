type StorageLike = {
  getItem: (key: string) => Promise<string | null>;
  setItem: (key: string, value: string) => Promise<void>;
  removeItem: (key: string) => Promise<void>;
};

function getAsyncStorage(): StorageLike | null {
  try {
    // Lazy require avoids crashing Jest suites that do not mock the native AsyncStorage module.
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const mod = require('@react-native-async-storage/async-storage');
    const storage = (mod?.default ?? mod) as StorageLike | undefined;
    if (storage && typeof storage.getItem === 'function' && typeof storage.setItem === 'function' && typeof storage.removeItem === 'function') {
      return storage;
    }
    return null;
  } catch {
    return null;
  }
}

/**
 * Active school context for the native app (Hafa Wave 3).
 *
 * Today's production deployment has ACTIVE_SCHOOL_SLUGS unset, so sessions omit
 * `school.id` and `school.slug`. Those sessions map to the implicit CSG scope
 * (`'csg'`) for cache partitioning and send no `X-School-Slug` header.
 *
 * Once multi-school activation is enabled:
 * - Single-membership CSG users resolve implicitly and still send no header.
 * - Non-CSG single-membership users and multi-school users who picked a school
 *   send `X-School-Slug` on API requests.
 * - Every TanStack Query key, persisted SQLite cache row, and AsyncStorage
 *   draft/cache key is partitioned by `(schoolScope, userId)`.
 */

export const IMPLICIT_CSG_SCHOOL_SLUG = 'csg';
export const IMPLICIT_CSG_SCHOOL_ID = 1;
export const SCHOOL_SELECTOR_HEADER = 'X-School-Slug';
export const SCHOOL_SELECTION_REQUIRED_CODE = 'school_selection_required';
export const COMMUNITY_POLICY_NOT_CONFIGURED_CODE = 'community_policy_not_configured';
export const SCHOOL_ACTION_UNAVAILABLE_CODE = 'school_action_unavailable';
export const SCHOOL_ACCESS_REQUIRED_CODE = 'school_access_required';

export const SCHOOL_ACTION_UNAVAILABLE_MESSAGE =
  'This action isn’t available for your current school yet.';
export const SCHOOL_ACCESS_REJECTED_MESSAGE =
  "That school isn't available on this account. Choose another.";

export type SchoolScope = string;

export interface ActiveSchool {
  id: number | null;
  slug: string | null;
  name?: string | null;
  shortName?: string | null;
  voiceDictation?: boolean;
  calendarSubscriptions?: boolean;
  cohortEmails?: boolean;
  /** True when the user explicitly chose this school (picker or switcher). */
  explicit: boolean;
}

export interface SelectableSchool {
  id?: number | null;
  slug: string;
  name: string;
  short_name?: string | null;
  logo_url?: string | null;
  accent_color?: string | null;
  role?: string | null;
  unread_notification_count?: number;
  unread_dm_count?: number;
}

export interface SchoolIdentityLike {
  features?: Record<string, boolean> | null;
  id?: number | null;
  slug?: string | null;
  name?: string | null;
  short_name?: string | null;
  brand?: {
    school_id?: number | null;
    slug?: string | null;
    name?: string | null;
    short_name?: string | null;
  } | null;
}

const VALID_SLUG = /^[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?$/;

let activeSchoolScope: SchoolScope = IMPLICIT_CSG_SCHOOL_SLUG;
let legacyFallbackAllowed = true;

const scopedKeyWriteVersions = new Map<string, number>();
const fallbackCopyQueues = new Map<string, Promise<void>>();
const settledFallbackCache = new Map<string, Set<string>>();
const settledFallbackLoads = new Map<string, Promise<Set<string>>>();
const settledFallbackWrites = new Map<string, Promise<void>>();
let settledFallbackGeneration = 0;

export function legacyFallbackSettledStorageKey(school: SchoolScope, userId: number): string {
  return `csg.school.${normalizeSchoolScope(school)}.legacy-fallback-settled.${userId}`;
}

export function normalizeSchoolSlug(value: string | null | undefined): string | null {
  if (typeof value !== 'string') return null;
  const cleaned = value.trim().toLowerCase();
  if (!cleaned || !VALID_SLUG.test(cleaned)) return null;
  return cleaned;
}

export function normalizeSchoolScope(
  school?: string | { slug?: string | null; id?: number | null } | null,
): SchoolScope {
  if (typeof school === 'string') {
    return normalizeSchoolSlug(school) ?? IMPLICIT_CSG_SCHOOL_SLUG;
  }
  const slug = normalizeSchoolSlug(school?.slug);
  if (slug) return slug;
  if (
    typeof school?.id === 'number'
    && Number.isInteger(school.id)
    && school.id > 0
    && school.id !== IMPLICIT_CSG_SCHOOL_ID
  ) {
    return `id-${school.id}`;
  }
  return IMPLICIT_CSG_SCHOOL_SLUG;
}

export function isImplicitCsgScope(scope?: string | null): boolean {
  return normalizeSchoolScope(scope) === IMPLICIT_CSG_SCHOOL_SLUG;
}

export function getActiveSchoolScope(): SchoolScope {
  return activeSchoolScope;
}

export function isLegacyFallbackAllowed(): boolean {
  return legacyFallbackAllowed;
}

export function setActiveSchoolScope(
  school?: string | { slug?: string | null; id?: number | null; explicit?: boolean } | null,
  options?: { allowLegacyFallback?: boolean },
): SchoolScope {
  activeSchoolScope = normalizeSchoolScope(school);
  if (options?.allowLegacyFallback !== undefined) {
    legacyFallbackAllowed = options.allowLegacyFallback;
  } else if (typeof school === 'object' && school !== null && school.explicit === true) {
    legacyFallbackAllowed = false;
  } else {
    legacyFallbackAllowed = true;
  }
  return activeSchoolScope;
}

export function resetActiveSchoolScope(): void {
  activeSchoolScope = IMPLICIT_CSG_SCHOOL_SLUG;
  legacyFallbackAllowed = true;
  settledFallbackGeneration += 1;
  settledFallbackCache.clear();
  settledFallbackLoads.clear();
}

export function resolveSchoolScope(school?: string | null): SchoolScope {
  return school == null ? activeSchoolScope : normalizeSchoolScope(school);
}

/**
 * Returns the `X-School-Slug` header value to attach to API requests, or null
 * when no header should be sent (CSG-only users today and implicit CSG).
 */
export function headerSlugForActiveSchool(school: ActiveSchool | null | undefined): string | null {
  if (!school) return null;
  const slug = normalizeSchoolSlug(school.slug);
  if (!slug) return null;
  if (school.explicit) return slug;
  return slug === IMPLICIT_CSG_SCHOOL_SLUG ? null : slug;
}

/** Extract the active school snapshot from a session response's `school` payload. */
export function activeSchoolFromSession(
  school: SchoolIdentityLike | null | undefined,
  explicit: boolean,
): ActiveSchool | null {
  if (!school) return null;
  const id = typeof school.id === 'number' && Number.isInteger(school.id) && school.id > 0
    ? school.id
    : typeof school.brand?.school_id === 'number' && Number.isInteger(school.brand.school_id) && school.brand.school_id > 0
      ? school.brand.school_id
      : null;
  const slug = normalizeSchoolSlug(school.slug ?? school.brand?.slug ?? null);
  const name = typeof school.name === 'string' && school.name.trim()
    ? school.name.trim()
    : typeof school.brand?.name === 'string' && school.brand.name.trim()
      ? school.brand.name.trim()
      : null;
  const shortName = typeof school.short_name === 'string' && school.short_name.trim()
    ? school.short_name.trim()
    : typeof school.brand?.short_name === 'string' && school.brand.short_name.trim()
      ? school.brand.short_name.trim()
      : null;
  if (id === null && slug === null && !explicit) return null;
  const voiceDictation = school.features?.voice_dictation;
  const cohortEmails = school.features?.cohort_emails;
  const calendarSubscriptions = school.features?.calendar_subscriptions;
  return {
    id,
    slug,
    name,
    shortName,
    explicit,
    ...(typeof voiceDictation === 'boolean' ? { voiceDictation } : {}),
    ...(typeof cohortEmails === 'boolean' ? { cohortEmails } : {}),
    ...(typeof calendarSubscriptions === 'boolean' ? { calendarSubscriptions } : {}),
  };
}

export function activeSchoolStorageKey(subject: string): string {
  return `csg.school.active.${subject}`;
}

export async function loadStoredActiveSchool(subject: string): Promise<ActiveSchool | null> {
  if (!subject) return null;
  const storage = getAsyncStorage();
  if (!storage) return null;
  try {
    const raw = await storage.getItem(activeSchoolStorageKey(subject));
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Record<string, unknown>;
    if (!parsed || typeof parsed !== 'object') return null;
    const slug = normalizeSchoolSlug(typeof parsed.slug === 'string' ? parsed.slug : null);
    const id = typeof parsed.id === 'number' && Number.isInteger(parsed.id) && parsed.id > 0 ? parsed.id : null;
    const explicit = parsed.explicit === true;
    const name = typeof parsed.name === 'string' ? parsed.name : null;
    const shortName = typeof parsed.shortName === 'string' ? parsed.shortName : null;
    if (!slug && id === null) return null;
    return { id, slug, name, shortName, explicit };
  } catch {
    return null;
  }
}

export async function saveStoredActiveSchool(subject: string, school: ActiveSchool | null): Promise<void> {
  if (!subject) return;
  const storage = getAsyncStorage();
  if (!storage) return;
  const key = activeSchoolStorageKey(subject);
  try {
    if (!school || (!school.slug && school.id === null)) {
      await storage.removeItem(key);
      return;
    }
    await storage.setItem(key, JSON.stringify({
      id: school.id,
      slug: school.slug,
      name: school.name ?? null,
      shortName: school.shortName ?? null,
      explicit: school.explicit,
    }));
  } catch {
    // Storage failures never block an authenticated school session.
  }
}

export async function clearStoredActiveSchool(subject: string): Promise<void> {
  if (!subject) return;
  const storage = getAsyncStorage();
  if (!storage) return;
  try {
    await storage.removeItem(activeSchoolStorageKey(subject));
  } catch {
    // Best-effort cleanup.
  }
}

/** Parse a server-provided list of selectable schools (from 403 or session payloads). */
export function parseSelectableSchools(value: unknown): SelectableSchool[] {
  if (!Array.isArray(value)) return [];
  const seen = new Set<string>();
  const schools: SelectableSchool[] = [];
  for (const item of value) {
    if (!item || typeof item !== 'object') continue;
    const record = item as Record<string, unknown>;
    const slug = normalizeSchoolSlug(typeof record.slug === 'string' ? record.slug : null);
    const name = typeof record.name === 'string' ? record.name.trim() : '';
    if (!slug || !name || seen.has(slug)) continue;
    seen.add(slug);
    const id = typeof record.id === 'number' && Number.isInteger(record.id) && record.id > 0 ? record.id : null;
    const brand = record.brand && typeof record.brand === 'object' ? (record.brand as Record<string, unknown>) : null;
    const rawShortName = typeof record.short_name === 'string'
      ? record.short_name
      : typeof brand?.short_name === 'string'
        ? brand.short_name
        : null;
    const rawLogoUrl = typeof record.logo_url === 'string'
      ? record.logo_url
      : typeof brand?.logo_url === 'string'
        ? brand.logo_url
        : null;
    const rawAccentColor = typeof record.accent_color === 'string'
      ? record.accent_color
      : typeof brand?.accent_color === 'string'
        ? brand.accent_color
        : null;
    schools.push({
      id,
      slug,
      name,
      short_name: rawShortName ? rawShortName.trim() || null : null,
      logo_url: rawLogoUrl ? rawLogoUrl.trim() || null : null,
      accent_color: rawAccentColor ? rawAccentColor.trim().toLowerCase() || null : null,
      ...(typeof record.unread_notification_count === 'number' ? { unread_notification_count: record.unread_notification_count } : {}),
      ...(typeof record.unread_dm_count === 'number' ? { unread_dm_count: record.unread_dm_count } : {}),
      role: typeof record.role === 'string' ? record.role.trim() || null : null,
    });
  }
  return schools;
}

/**
 * Build an AsyncStorage key partitioned by school.
 *
 * For the implicit CSG scope, this returns the exact legacy key name
 * (`csg.<kind>.<rest>`) so CSG needs no migration and rollbacks lose nothing.
 * Only non-CSG schools use `csg.school.<scope>.<kind>.<rest>`.
 */
export function scopedStorageKey(kind: string, rest: string, school?: string | null): string {
  const scope = resolveSchoolScope(school);
  if (isImplicitCsgScope(scope)) return legacyStorageKey(kind, rest);
  return `csg.school.${scope}.${kind}.${rest}`;
}

export function legacyStorageKey(kind: string, rest: string): string {
  return `csg.${kind}.${rest}`;
}

/** Matches both legacy (`csg.<kind>.<userId>.`) and school-scoped (`csg.school.<slug>.<kind>.<userId>.`) keys. */
export function matchesUserScopedStorageKey(key: string, kind: string, userId: number, school?: string | null): boolean {
  if (school != null) {
    const scope = resolveSchoolScope(school);
    if (isImplicitCsgScope(scope)) return key.startsWith(`csg.${kind}.${userId}.`);
    return key.startsWith(`csg.school.${scope}.${kind}.${userId}.`);
  }
  if (key.startsWith(`csg.${kind}.${userId}.`)) return true;
  if (!key.startsWith('csg.school.')) return false;
  const remainder = key.slice('csg.school.'.length);
  const dot = remainder.indexOf('.');
  if (dot <= 0) return false;
  return remainder.slice(dot + 1).startsWith(`${kind}.${userId}.`);
}

export function matchesUserExactScopedStorageKey(key: string, kind: string, userId: number, school?: string | null): boolean {
  if (school != null) {
    const scope = resolveSchoolScope(school);
    if (isImplicitCsgScope(scope)) return key === `csg.${kind}.${userId}`;
    return key === `csg.school.${scope}.${kind}.${userId}`;
  }
  if (key === `csg.${kind}.${userId}`) return true;
  if (!key.startsWith('csg.school.')) return false;
  const remainder = key.slice('csg.school.'.length);
  const dot = remainder.indexOf('.');
  if (dot <= 0) return false;
  return remainder.slice(dot + 1) === `${kind}.${userId}`;
}

async function loadSettledFallbackKeys(
  storage: StorageLike,
  scope: SchoolScope,
  userId: number,
): Promise<Set<string>> {
  const storageKey = legacyFallbackSettledStorageKey(scope, userId);
  const cached = settledFallbackCache.get(storageKey);
  if (cached) return cached;
  const inflight = settledFallbackLoads.get(storageKey);
  if (inflight) return inflight;

  const generation = settledFallbackGeneration;
  const load = (async () => {
    const raw = await storage.getItem(storageKey).catch(() => null);
    const set = new Set<string>();
    if (raw) {
      try {
        const parsed = JSON.parse(raw);
        if (Array.isArray(parsed)) {
          for (const item of parsed) {
            if (typeof item === 'string') set.add(item);
          }
        }
      } catch {
        // Ignore corrupt marker; starts fresh.
      }
    }
    if (settledFallbackGeneration === generation) {
      settledFallbackCache.set(storageKey, set);
      settledFallbackLoads.delete(storageKey);
    }
    return set;
  })();

  settledFallbackLoads.set(storageKey, load);
  return load;
}

async function recordSettledFallbackKey(
  storage: StorageLike,
  scope: SchoolScope,
  userId: number,
  scopedKey: string,
): Promise<void> {
  const storageKey = legacyFallbackSettledStorageKey(scope, userId);
  const previous = settledFallbackWrites.get(storageKey) || Promise.resolve();
  const next = previous.catch(() => undefined).then(async () => {
    const set = await loadSettledFallbackKeys(storage, scope, userId);
    if (set.has(scopedKey)) return;
    set.add(scopedKey);
    await storage.setItem(storageKey, JSON.stringify(Array.from(set))).catch(() => undefined);
  });
  settledFallbackWrites.set(storageKey, next);
  try {
    await next;
  } finally {
    if (settledFallbackWrites.get(storageKey) === next) settledFallbackWrites.delete(storageKey);
  }
}

/**
 * Record that `scopedKey` was explicitly written or cleared so any in-flight
 * legacy fallback copy cannot overwrite a value saved in between.
 */
export function markScopedKeyWritten(scopedKey: string): void {
  scopedKeyWriteVersions.set(scopedKey, (scopedKeyWriteVersions.get(scopedKey) ?? 0) + 1);
}

/**
 * When a non-CSG key is explicitly cleared, ensure a pre-existing legacy draft
 * under `legacyKey` is not resurrected on a subsequent read (including after restart).
 */
export async function markScopedKeyCleared(
  scopedKey: string,
  legacyKey: string,
  userId: number,
  school?: string | null,
): Promise<void> {
  markScopedKeyWritten(scopedKey);
  if (scopedKey === legacyKey) return;
  const scope = resolveSchoolScope(school);
  if (isImplicitCsgScope(scope)) return;
  const storage = getAsyncStorage();
  if (!storage) return;
  try {
    const legacyValue = await storage.getItem(legacyKey);
    if (legacyValue !== null) {
      await recordSettledFallbackKey(storage, scope, userId, scopedKey);
    }
  } catch {
    // Best-effort marker update.
  }
}

export async function isScopedKeyFallbackSettled(
  scopedKey: string,
  userId: number,
  school?: string | null,
): Promise<boolean> {
  const scope = resolveSchoolScope(school);
  if (isImplicitCsgScope(scope)) return true;
  const storage = getAsyncStorage();
  if (!storage) return false;
  const set = await loadSettledFallbackKeys(storage, scope, userId);
  return set.has(scopedKey);
}

function enqueueFallbackCopy(scopedKey: string, operation: () => Promise<void>): Promise<void> {
  const previous = fallbackCopyQueues.get(scopedKey) || Promise.resolve();
  const next = previous.catch(() => undefined).then(operation);
  fallbackCopyQueues.set(scopedKey, next);
  return next.finally(() => {
    if (fallbackCopyQueues.get(scopedKey) === next) fallbackCopyQueues.delete(scopedKey);
  });
}

/**
 * Read an AsyncStorage entry.
 *
 * - For the implicit CSG scope (`scopedKey === legacyKey`), reads directly with
 *   no migration or deletion.
 * - For a non-CSG single-membership scope (`scopedKey !== legacyKey` and legacy
 *   fallback allowed), if `scopedKey` is empty and has not already settled,
 *   reads `legacyKey` as a first-time fallback and copies it to `scopedKey`
 *   without ever deleting `legacyKey`. The copy is serialized and version-checked
 *   so it can never overwrite a value saved or cleared in between.
 */
export async function readWithLegacyFallback(
  scopedKey: string,
  legacyKey: string,
  userId: number,
  school?: string | null,
  options?: {
    shouldCommitCopy?: () => boolean;
    enqueueCopy?: (operation: () => Promise<void>) => Promise<void>;
    allowLegacyFallback?: boolean;
  },
): Promise<string | null> {
  const storage = getAsyncStorage();
  if (!storage) return null;
  const value = await storage.getItem(scopedKey);
  if (value !== null) return value;
  if (scopedKey === legacyKey) return null;

  const scope = resolveSchoolScope(school);
  if (isImplicitCsgScope(scope)) return null;
  const allowFallback = options?.allowLegacyFallback ?? legacyFallbackAllowed;
  if (!allowFallback) return null;

  const versionAtStart = scopedKeyWriteVersions.get(scopedKey) ?? 0;
  const settled = await loadSettledFallbackKeys(storage, scope, userId);
  if (settled.has(scopedKey)) return null;

  const legacyValue = await storage.getItem(legacyKey);
  if (legacyValue === null) return null;

  if (options?.shouldCommitCopy && !options.shouldCommitCopy()) return null;

  let resolvedValue: string | null = legacyValue;
  const commit = async () => {
    // Re-check write version and storage inside the serialized write queue so
    // a concurrent save or clear can never be overwritten by the fallback copy.
    if ((scopedKeyWriteVersions.get(scopedKey) ?? 0) !== versionAtStart) {
      resolvedValue = await storage.getItem(scopedKey).catch(() => null);
      return;
    }
    if (options?.shouldCommitCopy && !options.shouldCommitCopy()) {
      resolvedValue = null;
      return;
    }
    const currentScoped = await storage.getItem(scopedKey).catch(() => null);
    if (currentScoped !== null) {
      resolvedValue = currentScoped;
      return;
    }
    await storage.setItem(scopedKey, legacyValue);
    await recordSettledFallbackKey(storage, scope, userId, scopedKey);
    resolvedValue = legacyValue;
  };

  try {
    if (options?.enqueueCopy) {
      await options.enqueueCopy(commit);
    } else {
      await enqueueFallbackCopy(scopedKey, commit);
    }
  } catch {
    // If copy persistence fails, return the legacy value without losing it.
  }

  return resolvedValue;
}
