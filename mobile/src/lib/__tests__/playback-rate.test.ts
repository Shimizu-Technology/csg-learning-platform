import AsyncStorage from '@react-native-async-storage/async-storage';
import { renderHook, waitFor } from '@testing-library/react-native';
import { rememberPlaybackRate, useSavedPlaybackRate } from '../playback-rate';

jest.mock('@react-native-async-storage/async-storage', () => jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'));

const key = 'csg:playback-rate:v1:17';

afterEach(async () => {
  await AsyncStorage.clear();
});

it.each(['3', '0', 'NaN', 'abc'])('falls back to normal speed for stored %s', async value => {
  await AsyncStorage.setItem(key, value);
  const { result } = renderHook(() => useSavedPlaybackRate(17));
  await waitFor(() => expect(result.current).toBe(1));
});

it('keeps playback usable if storage throws on read or write', async () => {
  jest.mocked(AsyncStorage.setItem).mockImplementationOnce(() => { throw new Error('Storage denied'); });
  jest.mocked(AsyncStorage.getItem).mockImplementationOnce(() => { throw new Error('Storage denied'); });
  rememberPlaybackRate(17, 1.5);
  const { result, rerender } = renderHook((loadKey: string) => useSavedPlaybackRate(17, loadKey), { initialProps: 'first-video' });
  await waitFor(() => expect(result.current).toBe(1));

  rememberPlaybackRate(17, 1.75);
  rerender('second-video');
  await waitFor(() => expect(result.current).toBe(1.75));
});
