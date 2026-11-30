import AsyncStorage from '@react-native-async-storage/async-storage';
import {
  legacyStorageKey,
  markScopedKeyCleared,
  markScopedKeyWritten,
  matchesUserExactScopedStorageKey,
  matchesUserScopedStorageKey,
  readWithLegacyFallback,
  resolveSchoolScope,
  scopedStorageKey,
  type SchoolScope,
} from './school-context';

const cleanupWrites = new Map<string, Promise<void>>();

export function legacyContentVideoCleanupKey(userId: number) {
  return legacyStorageKey('content-video-cleanup', String(userId));
}

export function contentVideoCleanupKey(userId: number, school?: SchoolScope | null) {
  return scopedStorageKey('content-video-cleanup', String(userId), school);
}

function validKeys(value: string | null) {
  if (!value) return [];
  try {
    const parsed = JSON.parse(value);
    if (!Array.isArray(parsed)) return [];
    return Array.from(new Set(parsed.filter((key): key is string => typeof key === 'string' && key.startsWith('content_videos/'))));
  } catch {
    return [];
  }
}

function enqueue(userId: number, school: SchoolScope, operation: (storageKey: string, legacyKey: string) => Promise<void>) {
  const storageKey = contentVideoCleanupKey(userId, school);
  const legacyKey = legacyContentVideoCleanupKey(userId);
  const previous = cleanupWrites.get(storageKey) || Promise.resolve();
  const write = previous.catch(() => undefined).then(() => operation(storageKey, legacyKey));
  cleanupWrites.set(storageKey, write);
  return write.finally(() => {
    if (cleanupWrites.get(storageKey) === write) cleanupWrites.delete(storageKey);
  });
}

async function locallyReferencedVideoKeys(userId: number, school: SchoolScope) {
  const draftKeys = (await AsyncStorage.getAllKeys()).filter((key) =>
    matchesUserScopedStorageKey(key, 'lesson-editor-draft', userId, school),
  );
  const referenced = new Set<string>();
  if (!draftKeys.length) return referenced;
  for (const [, value] of await AsyncStorage.multiGet(draftKeys)) {
    try {
      const s3Key = value ? JSON.parse(value)?.s3_video_key : null;
      if (typeof s3Key === 'string' && s3Key.startsWith('content_videos/')) referenced.add(s3Key);
    } catch { /* Malformed drafts are handled by the draft loader. */ }
  }
  return referenced;
}

export function queueContentVideoCleanup(userId: number, s3Key: string, school?: SchoolScope | null) {
  if (!s3Key.startsWith('content_videos/')) return Promise.reject(new Error('Only managed lesson videos can be queued for cleanup.'));
  const scope = resolveSchoolScope(school);
  return enqueue(userId, scope, async (storageKey, legacyKey) => {
    const keys = validKeys(await readWithLegacyFallback(storageKey, legacyKey, userId, scope));
    if (!keys.includes(s3Key)) keys.push(s3Key);
    markScopedKeyWritten(storageKey);
    await AsyncStorage.setItem(storageKey, JSON.stringify(keys));
  });
}

export function retryContentVideoCleanups(userId: number, abandon: (s3Key: string) => Promise<void>, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  return enqueue(userId, scope, async (storageKey, legacyKey) => {
    const keys = validKeys(await readWithLegacyFallback(storageKey, legacyKey, userId, scope));
    const referenced = await locallyReferencedVideoKeys(userId, scope);
    const remaining: string[] = [];
    for (const key of keys) {
      if (referenced.has(key)) { remaining.push(key); continue; }
      try { await abandon(key); }
      catch { remaining.push(key); }
    }
    markScopedKeyWritten(storageKey);
    if (remaining.length) await AsyncStorage.setItem(storageKey, JSON.stringify(remaining));
    else {
      await AsyncStorage.removeItem(storageKey);
      await markScopedKeyCleared(storageKey, legacyKey, userId, scope);
    }
  });
}

export async function clearUserContentVideoCleanups(userId: number, school?: SchoolScope | null) {
  const matches = (key: string) => matchesUserExactScopedStorageKey(key, 'content-video-cleanup', userId, school);
  const pending = Array.from(cleanupWrites.entries()).filter(([key]) => matches(key)).map(([, write]) => write.catch(() => undefined));
  await Promise.all(pending);
  const keys = (await AsyncStorage.getAllKeys()).filter(matches);
  if (keys.length) await AsyncStorage.multiRemove(keys);
}
