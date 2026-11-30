import {
  isImplicitCsgScope,
  markScopedKeyCleared,
  markScopedKeyWritten,
  readWithLegacyFallback,
  resolveSchoolScope,
  type SchoolScope,
} from './school-context';

const memoryStore = new Map<string, string[]>();
const authoritativeKeys = new Set<string>();
const clearVersions = new Map<string, number>();

type StorageLike = {
  getItem: (key: string) => Promise<string | null>;
  setItem: (key: string, value: string) => Promise<void>;
  removeItem: (key: string) => Promise<void>;
  getAllKeys?: () => Promise<readonly string[]>;
  multiRemove?: (keys: readonly string[]) => Promise<void>;
};

function getAsyncStorage(): StorageLike | null {
  try {
    // Lazy require avoids crashing Jest suites that do not mock the native AsyncStorage module.
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const mod = require('@react-native-async-storage/async-storage');
    const storage = (mod?.default ?? mod) as StorageLike | undefined;
    if (storage && typeof storage.getItem === 'function') return storage;
    return null;
  } catch {
    return null;
  }
}

export function legacyRecentSearchesKey(userId: number) {
  return `csg-mobile-search-recent:${userId}`;
}

export function recentSearchesKey(userId: number, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  if (isImplicitCsgScope(scope)) return legacyRecentSearchesKey(userId);
  return `csg-mobile-search-recent:${scope}:${userId}`;
}

export async function loadRecentSearches(userId: number, school?: SchoolScope | null): Promise<string[]> {
  const scope = resolveSchoolScope(school);
  const key = recentSearchesKey(userId, scope);
  const legacyKey = legacyRecentSearchesKey(userId);
  if (authoritativeKeys.has(key)) return memoryStore.get(key) || [];
  const versionAtStart = clearVersions.get(key) ?? 0;
  const storage = getAsyncStorage();
  if (!storage) return memoryStore.get(key) || [];
  try {
    const raw = await readWithLegacyFallback(key, legacyKey, userId, scope, {
      shouldCommitCopy: () => !authoritativeKeys.has(key) && (clearVersions.get(key) ?? 0) === versionAtStart,
    });
    if (authoritativeKeys.has(key) || (clearVersions.get(key) ?? 0) !== versionAtStart) {
      return memoryStore.get(key) || [];
    }
    if (!raw) return memoryStore.get(key) || [];
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    const clean = parsed.filter((entry): entry is string => typeof entry === 'string' && entry.trim().length >= 2).slice(0, 5);
    memoryStore.set(key, clean);
    authoritativeKeys.add(key);
    return clean;
  } catch {
    return memoryStore.get(key) || [];
  }
}

export async function saveRecentSearches(userId: number, terms: string[], school?: SchoolScope | null): Promise<void> {
  const scope = resolveSchoolScope(school);
  const key = recentSearchesKey(userId, scope);
  const clean = terms.slice(0, 5);
  markScopedKeyWritten(key);
  memoryStore.set(key, clean);
  authoritativeKeys.add(key);
  const storage = getAsyncStorage();
  if (!storage) return;
  try {
    await storage.setItem(key, JSON.stringify(clean));
  } catch {
    // Persistence is optional; authoritative memory copy remains current.
  }
}

export async function addRecentSearch(userId: number, term: string, school?: SchoolScope | null): Promise<string[] | null> {
  const scope = resolveSchoolScope(school);
  const key = recentSearchesKey(userId, scope);
  const versionAtStart = clearVersions.get(key) ?? 0;
  const clean = term.trim();
  const current = await loadRecentSearches(userId, scope);
  if ((clearVersions.get(key) ?? 0) !== versionAtStart) return null;
  if (clean.length < 2) return current;
  const next = [clean, ...current.filter((entry) => entry.toLowerCase() !== clean.toLowerCase())].slice(0, 5);
  if ((clearVersions.get(key) ?? 0) !== versionAtStart) return null;
  await saveRecentSearches(userId, next, scope);
  return (clearVersions.get(key) ?? 0) === versionAtStart ? next : null;
}

export async function clearRecentSearches(userId: number, school?: SchoolScope | null): Promise<void> {
  const scope = resolveSchoolScope(school);
  const key = recentSearchesKey(userId, scope);
  const legacyKey = legacyRecentSearchesKey(userId);
  markScopedKeyWritten(key);
  clearVersions.set(key, (clearVersions.get(key) ?? 0) + 1);
  memoryStore.set(key, []);
  authoritativeKeys.add(key);
  const storage = getAsyncStorage();
  if (!storage) return;
  try {
    await storage.removeItem(key);
    await markScopedKeyCleared(key, legacyKey, userId, scope);
  } catch {
    // Persistence is optional; authoritative memory copy stays cleared.
  }
}

export function resetRecentSearchesMemoryCache(): void {
  memoryStore.clear();
  authoritativeKeys.clear();
  clearVersions.clear();
}

export async function clearAllUserRecentSearches(userId: number): Promise<void> {
  const suffix = `:${userId}`;
  const legacyKey = legacyRecentSearchesKey(userId);
  for (const key of Array.from(memoryStore.keys())) {
    if (key === legacyKey || (key.startsWith('csg-mobile-search-recent:') && key.endsWith(suffix))) {
      clearVersions.set(key, (clearVersions.get(key) ?? 0) + 1);
      memoryStore.delete(key);
      authoritativeKeys.delete(key);
    }
  }
  const storage = getAsyncStorage();
  if (!storage) return;
  try {
    if (typeof storage.getAllKeys === 'function' && typeof storage.multiRemove === 'function') {
      const keys = (await storage.getAllKeys()).filter(
        (key) => key === legacyKey || (key.startsWith('csg-mobile-search-recent:') && key.endsWith(suffix)),
      );
      if (keys.length) await storage.multiRemove(keys);
    } else {
      await storage.removeItem(legacyKey);
    }
  } catch {
    // Best-effort cleanup.
  }
}
