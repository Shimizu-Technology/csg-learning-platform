import AsyncStorage from '@react-native-async-storage/async-storage';
import { useEffect, useState } from 'react';
import { userStorageCleanupIsCurrent, userStorageGeneration, userStorageGenerationIsCurrent, type UserStorageCleanup } from './user-storage-lifecycle';

import { isPlaybackRate } from './video-progress';

const storageKey = (userId: number) => `csg:playback-rate:v1:${userId}`;
const pendingWrites = new Map<number, Promise<void>>();

export async function readPlaybackRate(userId: number): Promise<number> {
  const generation = userStorageGeneration(userId);
  await pendingWrites.get(userId);
  try {
    const rate = Number(await AsyncStorage.getItem(storageKey(userId)));
    return userStorageGenerationIsCurrent(userId, generation) && isPlaybackRate(rate) ? rate : 1;
  } catch {
    return 1;
  }
}

export function useSavedPlaybackRate(userId?: number, loadKey?: string | number) {
  const [loaded, setLoaded] = useState<{ userId: number; loadKey?: string | number; rate: number }>();
  useEffect(() => {
    if (userId === undefined) return;
    let current = true;
    void readPlaybackRate(userId).then((rate) => {
      if (current) setLoaded({ userId, loadKey, rate });
    });
    return () => { current = false; };
  }, [loadKey, userId]);
  if (userId === undefined) return 1;
  return loaded?.userId === userId && loaded.loadKey === loadKey ? loaded.rate : null;
}

export function rememberPlaybackRate(userId: number | undefined, rate: number) {
  if (userId === undefined || !isPlaybackRate(rate)) return;
  const generation = userStorageGeneration(userId);
  const write = (pendingWrites.get(userId) ?? Promise.resolve()).then(async () => {
    if (userStorageGenerationIsCurrent(userId, generation)) await AsyncStorage.setItem(storageKey(userId), String(rate));
  }).catch(() => undefined);
  pendingWrites.set(userId, write);
  void write.then(() => { if (pendingWrites.get(userId) === write) pendingWrites.delete(userId); });
}

export async function clearPlaybackRate(cleanup: UserStorageCleanup) {
  await pendingWrites.get(cleanup.userId);
  if (userStorageCleanupIsCurrent(cleanup)) await AsyncStorage.removeItem(storageKey(cleanup.userId));
}
