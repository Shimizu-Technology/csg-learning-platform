import { Platform } from 'react-native';
import * as SecureStore from 'expo-secure-store';
import type { TokenCache } from '@clerk/expo';

// Same keychain access as @clerk/expo's own cache, so a session it saved is still found here.
const options = { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK };
const retries = [100, 300];
const pause = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

/**
 * @clerk/expo's cache deletes the session token when a keychain read fails, which signs the user out.
 * This one retries briefly, then answers null and leaves the token in place. It doesn't throw: Clerk's
 * load treats that as fatal. Saves and clears go straight through.
 */
export function createClerkTokenCache(wait = pause): TokenCache {
  return {
    getToken: async (key) => {
      for (const delay of retries) {
        try {
          return await SecureStore.getItemAsync(key, options);
        } catch {
          await wait(delay);
        }
      }
      return SecureStore.getItemAsync(key, options).catch(() => null);
    },
    saveToken: (key, token) => SecureStore.setItemAsync(key, token, options),
    clearToken: (key) => SecureStore.deleteItemAsync(key, options),
  };
}

// Undefined on web, like the package's: Clerk keeps the token in memory there.
export const clerkTokenCache = Platform.OS === 'web' ? undefined : createClerkTokenCache();
