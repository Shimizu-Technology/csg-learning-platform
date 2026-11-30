import { hashKey } from '@tanstack/react-query';
import type { PersistedClient, Persister } from '@tanstack/react-query-persist-client';
import * as SQLite from 'expo-sqlite';
import { IMPLICIT_CSG_SCHOOL_SLUG, isImplicitCsgScope, resolveSchoolScope, type SchoolScope } from './school-context';
import { containsStaffOnlyAuthoringFields, isStaffAuthoringQueryKey } from './server-state';
import { beginUserStorageCleanup, userStorageCleanupIsCurrent, userStorageGeneration, userStorageGenerationIsCurrent, type UserStorageCleanup } from './user-storage-lifecycle';

const CACHE_DATABASE = 'csg-connect.db';
const CACHE_TABLE = 'learning_query_cache';
const CACHE_VERSION = 1;

export function legacyLearningCacheKey(userId: number) {
  return `learning-v${CACHE_VERSION}:user:${userId}`;
}

export function learningCacheKey(userId: number, school?: SchoolScope | null, role?: string | null) {
  const scope = resolveSchoolScope(school);
  if (isImplicitCsgScope(scope)) {
    if (!role || role === 'student') return legacyLearningCacheKey(userId);
    return `learning-v${CACHE_VERSION}:school:${scope}:role:${role}:user:${userId}`;
  }
  if (role) {
    return `learning-v${CACHE_VERSION}:school:${scope}:role:${role}:user:${userId}`;
  }
  return `learning-v${CACHE_VERSION}:school:${scope}:user:${userId}`;
}

export function createRetryableInitializer<T>(initialize: () => Promise<T>) {
  let promise: Promise<T> | null = null;
  return () => {
    if (!promise) {
      promise = initialize().catch((error) => {
        promise = null;
        throw error;
      });
    }
    return promise;
  };
}

const database = createRetryableInitializer(async () => {
  const db = await SQLite.openDatabaseAsync(CACHE_DATABASE);
  await db.execAsync(`CREATE TABLE IF NOT EXISTS ${CACHE_TABLE} (cache_key TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL, updated_at INTEGER NOT NULL)`);
  return db;
});

type LearningDatabase = Pick<SQLite.SQLiteDatabase, 'getFirstAsync' | 'runAsync'>;

type NotificationPages = { pages?: { notifications?: { notification_type?: string }[] }[] };

const USERLESS_LEGACY_NAMESPACES = new Set(['staff-access', 'staff-github-access', 'staff-cohort-files']);

/** Upgrade a pre-school persisted query key into the implicit CSG partition. */
export function migrateLegacyQueryKey(key: readonly unknown[], userId: number, school: SchoolScope = IMPLICIT_CSG_SCHOOL_SLUG): readonly unknown[] {
  if (key.length < 2 || typeof key[0] !== 'string') return key;
  const scope = resolveSchoolScope(school);
  if (key[1] === scope) return key;
  if (USERLESS_LEGACY_NAMESPACES.has(key[0])) {
    if (typeof key[1] === 'string' && typeof key[2] === 'number') return key;
    return [key[0], scope, userId, ...key.slice(1)];
  }
  if (typeof key[1] === 'number') {
    return [key[0], scope, ...key.slice(1)];
  }
  return key;
}

export function migratePersistedClientToSchool(client: PersistedClient, userId: number, school: SchoolScope = IMPLICIT_CSG_SCHOOL_SLUG): PersistedClient {
  const scope = resolveSchoolScope(school);
  const queries = client.clientState.queries.map((query) => {
    const nextKey = migrateLegacyQueryKey(query.queryKey, userId, scope);
    if (nextKey === query.queryKey) return query;
    return {
      ...query,
      queryKey: nextKey,
      queryHash: hashKey(nextKey),
    };
  });
  return { ...client, clientState: { ...client.clientState, queries } };
}

/**
 * File review notices point at private folder items; they stay in memory
 * and never reach the offline cache, so access that ends can't leave them
 * readable on the device.
 */
export function withoutPrivateNotifications(client: PersistedClient): PersistedClient {
  const queries = client.clientState.queries.map((query) => {
    const key = query.queryKey;
    const data = query.state.data as NotificationPages | undefined;
    if (!(key[0] === 'updates' && (key[2] === 'notifications' || key[3] === 'notifications')) || !data?.pages) return query;
    const pages = data.pages.map((page) => ({ ...page, notifications: (page.notifications || []).filter((item) => item.notification_type !== 'cohort_file') }));
    return { ...query, state: { ...query.state, data: { ...data, pages } } };
  });
  return { ...client, clientState: { ...client.clientState, queries } };
}

export function withoutStaffAuthoringPayloads(client: PersistedClient): PersistedClient {
  const withoutPrivate = withoutPrivateNotifications(client);
  const queries = withoutPrivate.clientState.queries.filter(
    (query) => !isStaffAuthoringQueryKey(query.queryKey) && !containsStaffOnlyAuthoringFields(query.state.data),
  );
  return { ...withoutPrivate, clientState: { ...withoutPrivate.clientState, queries } };
}

export function createLearningPersister(
  userId: number,
  loadDatabaseOrSchool: (() => Promise<LearningDatabase>) | SchoolScope = database,
  roleOrLoadDatabase: string | (() => Promise<LearningDatabase>) | null = database,
  maybeLoadDatabase: () => Promise<LearningDatabase> = database,
): Persister {
  const school = typeof loadDatabaseOrSchool === 'string' ? resolveSchoolScope(loadDatabaseOrSchool) : resolveSchoolScope();
  const role = typeof roleOrLoadDatabase === 'string' ? roleOrLoadDatabase : null;
  const loadDatabase = typeof loadDatabaseOrSchool === 'function'
    ? loadDatabaseOrSchool
    : typeof roleOrLoadDatabase === 'function'
      ? roleOrLoadDatabase
      : maybeLoadDatabase;
  const cacheKey = learningCacheKey(userId, school, role);
  return {
    persistClient: async (client) => {
      const generation = userStorageGeneration(userId);
      if (!userStorageGenerationIsCurrent(userId, generation)) return;
      const db = await loadDatabase();
      if (!userStorageGenerationIsCurrent(userId, generation)) return;
      await db.runAsync(
        `INSERT OR REPLACE INTO ${CACHE_TABLE} (cache_key, payload, updated_at) VALUES (?, ?, ?)`,
        cacheKey,
        JSON.stringify(withoutStaffAuthoringPayloads(client)),
        Date.now(),
      );
    },
    restoreClient: async () => {
      const generation = userStorageGeneration(userId);
      if (!userStorageGenerationIsCurrent(userId, generation)) return undefined;
      const db = await loadDatabase();
      if (!userStorageGenerationIsCurrent(userId, generation)) return undefined;
      const row = await db.getFirstAsync<{ payload: string }>(`SELECT payload FROM ${CACHE_TABLE} WHERE cache_key = ?`, cacheKey);
      if (!userStorageGenerationIsCurrent(userId, generation)) return undefined;
      if (!row) return undefined;
      try {
        const parsed = JSON.parse(row.payload) as PersistedClient;
        if (isImplicitCsgScope(school)) {
          return withoutStaffAuthoringPayloads(migratePersistedClientToSchool(parsed, userId, school));
        }
        return withoutStaffAuthoringPayloads(parsed);
      } catch {
        if (userStorageGenerationIsCurrent(userId, generation)) {
          await db.runAsync(`DELETE FROM ${CACHE_TABLE} WHERE cache_key = ?`, cacheKey);
        }
        return undefined;
      }
    },
    removeClient: async () => {
      const generation = userStorageGeneration(userId);
      if (!userStorageGenerationIsCurrent(userId, generation)) return;
      const db = await loadDatabase();
      if (!userStorageGenerationIsCurrent(userId, generation)) return;
      await db.runAsync(`DELETE FROM ${CACHE_TABLE} WHERE cache_key = ?`, cacheKey);
    },
  };
}

export async function clearLearningCache(
  userId: number,
  cleanup: UserStorageCleanup = beginUserStorageCleanup(userId),
  loadDatabase: () => Promise<LearningDatabase> = database,
  school?: SchoolScope | null,
) {
  const db = await loadDatabase();
  if (!userStorageCleanupIsCurrent(cleanup)) return;
  if (school != null) {
    const scope = resolveSchoolScope(school);
    await db.runAsync(
      `DELETE FROM ${CACHE_TABLE} WHERE cache_key = ? OR cache_key LIKE ?`,
      learningCacheKey(userId, scope),
      `learning-v${CACHE_VERSION}:school:${scope}:role:%:user:${userId}`,
    );
    return;
  }
  await db.runAsync(
    `DELETE FROM ${CACHE_TABLE} WHERE cache_key = ? OR cache_key LIKE ?`,
    legacyLearningCacheKey(userId),
    `learning-v${CACHE_VERSION}:school:%:user:${userId}`,
  );
}
