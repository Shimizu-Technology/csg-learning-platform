import * as SecureStore from 'expo-secure-store';
import { createClerkTokenCache } from '../clerk-token-cache';

jest.mock('expo-secure-store', () => ({
  AFTER_FIRST_UNLOCK: 'after-first-unlock',
  getItemAsync: jest.fn(),
  setItemAsync: jest.fn(),
  deleteItemAsync: jest.fn(),
}));

const getItem = SecureStore.getItemAsync as jest.Mock;
const options = { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK };

function cacheWithWaits() {
  const waits: number[] = [];
  const cache = createClerkTokenCache(async (ms) => { waits.push(ms); });
  return { cache, waits };
}

beforeEach(() => jest.resetAllMocks());

it('reads the token on the first try with after-first-unlock access', async () => {
  getItem.mockResolvedValueOnce('session-token');
  const { cache, waits } = cacheWithWaits();
  await expect(cache.getToken('__clerk_client_jwt')).resolves.toBe('session-token');
  expect(getItem).toHaveBeenCalledTimes(1);
  expect(getItem).toHaveBeenCalledWith('__clerk_client_jwt', options);
  expect(waits).toEqual([]);
});

it('recovers from a transient keychain error without deleting the token', async () => {
  getItem.mockRejectedValueOnce(new Error('User interaction is not allowed.')).mockResolvedValueOnce('session-token');
  const { cache, waits } = cacheWithWaits();
  await expect(cache.getToken('__clerk_client_jwt')).resolves.toBe('session-token');
  expect(getItem).toHaveBeenCalledTimes(2);
  expect(waits).toEqual([100]);
  expect(SecureStore.deleteItemAsync).not.toHaveBeenCalled();
});

it('answers null after the retries fail and keeps the token in the keychain', async () => {
  getItem.mockRejectedValue(new Error('User interaction is not allowed.'));
  const { cache, waits } = cacheWithWaits();
  await expect(cache.getToken('__clerk_client_jwt')).resolves.toBeNull();
  expect(getItem).toHaveBeenCalledTimes(3);
  expect(waits).toEqual([100, 300]);
  expect(SecureStore.deleteItemAsync).not.toHaveBeenCalled();
});

it('saves and clears with after-first-unlock access', async () => {
  const { cache } = cacheWithWaits();
  await cache.saveToken('__clerk_client_jwt', 'session-token');
  await cache.clearToken?.('__clerk_client_jwt');
  expect(SecureStore.setItemAsync).toHaveBeenCalledWith('__clerk_client_jwt', 'session-token', options);
  expect(SecureStore.deleteItemAsync).toHaveBeenCalledWith('__clerk_client_jwt', options);
});
