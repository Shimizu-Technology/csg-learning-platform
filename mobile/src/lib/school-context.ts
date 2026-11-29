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
export const SCHOOL_ACTION_UNAVAILABLE_CODE = 'school_action_unavailable';
export const SCHOOL_ACCESS_REQUIRED_CODE = 'school_access_required';

export const SCHOOL_ACTION_UNAVAILABLE_MESSAGE =
  'This action isn’t available for your current school yet.';

export type SchoolScope = string;

export interface ActiveSchool {
  id: number | null;
  slug: string | null;
  name?: string | null;
  shortName?: string | null;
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
}

export interface SchoolIdentityLike {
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

export function setActiveSchoolScope(
  school?: string | { slug?: string | null; id?: number | null } | null,
): SchoolScope {
  activeSchoolScope = normalizeSchoolScope(school);
  return activeSchoolScope;
}

export function resetActiveSchoolScope(): void {
  activeSchoolScope = IMPLICIT_CSG_SCHOOL_SLUG;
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
  return { id, slug, name, shortName, explicit };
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
    schools.push({
      id,
      slug,
      name,
      short_name: typeof record.short_name === 'string' ? record.short_name.trim() || null : null,
      logo_url: typeof record.logo_url === 'string' ? record.logo_url.trim() || null : null,
      accent_color: typeof record.accent_color === 'string' ? record.accent_color.trim().toLowerCase() || null : null,
      role: typeof record.role === 'string' ? record.role.trim() || null : null,
    });
  }
  return schools;
}

/** Build a school-partitioned key for AsyncStorage items that used `csg.<kind>.<userId>...` previously. */
export function scopedStorageKey(kind: string, rest: string, school?: string | null): string {
  const scope = resolveSchoolScope(school);
  return `csg.school.${scope}.${kind}.${rest}`;
}

export function legacyStorageKey(kind: string, rest: string): string {
  return `csg.${kind}.${rest}`;
}

/** Matches both legacy (`csg.<kind>.<userId>.`) and school-scoped (`csg.school.<slug>.<kind>.<userId>.`) keys. */
export function matchesUserScopedStorageKey(key: string, kind: string, userId: number, school?: string | null): boolean {
  if (school != null) {
    const scope = resolveSchoolScope(school);
    if (key.startsWith(`csg.school.${scope}.${kind}.${userId}.`)) return true;
    return isImplicitCsgScope(scope) && key.startsWith(`csg.${kind}.${userId}.`);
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
    if (key === `csg.school.${scope}.${kind}.${userId}`) return true;
    return isImplicitCsgScope(scope) && key === `csg.${kind}.${userId}`;
  }
  if (key === `csg.${kind}.${userId}`) return true;
  if (!key.startsWith('csg.school.')) return false;
  const remainder = key.slice('csg.school.'.length);
  const dot = remainder.indexOf('.');
  if (dot <= 0) return false;
  return remainder.slice(dot + 1) === `${kind}.${userId}`;
}

/**
 * Read a school-scoped AsyncStorage entry, transparently migrating a legacy
 * un-scoped key into the implicit CSG partition on first read. Non-CSG schools
 * never read legacy CSG keys.
 */
export async function readWithCsgMigration(
  scopedKey: string,
  legacyKey: string,
  school?: string | null,
  options?: { shouldCommitMigration?: () => boolean },
): Promise<string | null> {
  const storage = getAsyncStorage();
  if (!storage) return null;
  const value = await storage.getItem(scopedKey);
  if (value !== null) return value;
  const scope = resolveSchoolScope(school);
  if (!isImplicitCsgScope(scope)) return null;
  const legacyValue = await storage.getItem(legacyKey);
  if (legacyValue === null) return null;
  if (!options?.shouldCommitMigration || options.shouldCommitMigration()) {
    try {
      const currentScoped = await storage.getItem(scopedKey);
      if (currentScoped === null && (!options?.shouldCommitMigration || options.shouldCommitMigration())) {
        await storage.setItem(scopedKey, legacyValue);
      }
      if (!options?.shouldCommitMigration || options.shouldCommitMigration()) {
        await storage.removeItem(legacyKey);
      }
    } catch {
      // If migration persistence fails, return the legacy value without losing it.
    }
  }
  return legacyValue;
}

/** Remove a legacy un-scoped CSG key only if it still exists on disk. */
export async function removeLegacyKeyIfPresent(legacyKey: string | null): Promise<void> {
  if (!legacyKey) return;
  const storage = getAsyncStorage();
  if (!storage) return;
  try {
    if ((await storage.getItem(legacyKey)) !== null) {
      await storage.removeItem(legacyKey);
    }
  } catch {
    // Best-effort cleanup.
  }
}
