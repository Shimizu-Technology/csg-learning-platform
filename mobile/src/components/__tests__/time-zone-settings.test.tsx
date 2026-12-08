import { act, fireEvent, render, renderHook, waitFor } from '@testing-library/react-native';
import { AppState, type AppStateStatus } from 'react-native';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { TimeZoneSettings } from '../time-zone-settings';
import { KeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';
import { LearnerLocalTime } from '../learner-local-time';
import { configureViewerTime, resolveClassTimeZone } from '@/lib/school-time';
import { useViewerTimeZone } from '@/lib/use-viewer-time-zone';

jest.mock('@react-native-async-storage/async-storage', () => jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'));
jest.mock('@/lib/haptics', () => ({ haptic: jest.fn() }));

const chicago = 'America/Chicago';
const mockGuam = resolveClassTimeZone();
const mockSave = jest.fn();
let mockPreference: { id: number; time_zone: string; time_zone_source: 'auto' | 'manual' };
jest.mock('@/providers/session-provider', () => ({
  useSession: () => ({ user: mockPreference, deviceZone: mockGuam, updateTimeZone: mockSave }),
}));

beforeEach(() => {
  mockPreference = { id: 12, time_zone: chicago, time_zone_source: 'manual' };
  mockSave.mockReset().mockResolvedValue(undefined);
  void AsyncStorage.clear();
});

afterEach(() => {
  configureViewerTime(null);
  jest.restoreAllMocks();
  jest.useRealTimers();
});

test('retains the learner’s manual zone on a different device and can return to Automatic', async () => {
  const profile = render(<TimeZoneSettings />);
  expect(profile.getByText('Central Time')).toBeTruthy();
  await act(async () => {});
  expect(profile.getByText('Your device is on Guam time. Times are shown in Central Time.')).toBeTruthy();
  fireEvent.press(profile.getByText('Dismiss'));
  expect(profile.queryByText(/Your device is on/)).toBeNull();
  profile.unmount();

  const reopened = render(<TimeZoneSettings />);
  await act(async () => {});
  expect(reopened.queryByText(/Your device is on/)).toBeNull();
  fireEvent.press(reopened.getByText('Change time zone'));
  fireEvent.changeText(reopened.getByLabelText('Search time zones'), 'denver');
  fireEvent.press(reopened.getByText('Mountain Time · Denver'));
  expect(mockSave).toHaveBeenLastCalledWith('America/Denver', 'manual');
  await waitFor(() => expect(reopened.queryByText('Close')).toBeNull());

  fireEvent.press(reopened.getByText('Change time zone'));
  fireEvent.press(reopened.getByText('Use automatic'));
  expect(mockSave).toHaveBeenLastCalledWith(mockGuam, 'auto');
  await waitFor(() => expect(reopened.queryByText('Close')).toBeNull());
});

test('shows the active automatic zone and the different detected device zone', () => {
  mockPreference = { ...mockPreference, time_zone_source: 'auto' };
  const profile = render(<TimeZoneSettings />);
  expect(profile.getByText('Automatic (Central Time)')).toBeTruthy();
  expect(profile.getByText('Detected device zone · Guam time')).toBeTruthy();
});

test('detects a changed device clock on foreground and preserves manual on later foregrounds', () => {
  jest.useFakeTimers();
  let foreground: ((status: AppStateStatus) => void) | undefined;
  const remove = jest.fn();
  jest.spyOn(AppState, 'addEventListener').mockImplementation((_event, handler) => {
    foreground = handler;
    return { remove };
  });
  const save = jest.fn().mockResolvedValue(undefined);
  const account = { id: 12, time_zone: mockGuam, time_zone_source: 'auto' as 'auto' | 'manual' };
  const view = renderHook(({ source }: { source: 'auto' | 'manual' }) => useViewerTimeZone({ ...account, time_zone_source: source }, 'learner', save), {
    initialProps: { source: account.time_zone_source },
  });
  expect(save).not.toHaveBeenCalled();

  const original = Intl.DateTimeFormat;
  jest.spyOn(Intl, 'DateTimeFormat').mockImplementation((locale, options) => new original(locale, options ?? { timeZone: chicago }));
  act(() => {
    foreground?.('active');
    jest.advanceTimersByTime(200);
    foreground?.('active');
    jest.advanceTimersByTime(399);
  });
  expect(save).not.toHaveBeenCalled();
  act(() => jest.advanceTimersByTime(1));
  expect(save).toHaveBeenCalledWith(chicago, 'auto', false, expect.anything());
  view.rerender({ source: 'manual' });
  act(() => { foreground?.('active'); jest.advanceTimersByTime(400); });
  expect(save).toHaveBeenCalledTimes(1);
  view.unmount();
  expect(remove).toHaveBeenCalled();
});

test.each([503, 422])('limits passive retries for HTTP %s without blocking a different zone', async (status) => {
  jest.useFakeTimers();
  let foreground: ((status: AppStateStatus) => void) | undefined;
  jest.spyOn(AppState, 'addEventListener').mockImplementation((_event, handler) => {
    foreground = handler;
    return { remove: jest.fn() };
  });
  let deviceZone = chicago;
  const original = Intl.DateTimeFormat;
  jest.spyOn(Intl, 'DateTimeFormat').mockImplementation((locale, options) => new original(locale, options ?? { timeZone: deviceZone }));
  const save = jest.fn().mockRejectedValueOnce(Object.assign(new Error('Save failed'), { status })).mockResolvedValue(undefined);
  const account = { id: 12, time_zone: mockGuam, time_zone_source: 'auto' as const };
  const view = renderHook(() => useViewerTimeZone(account, 'learner', save));
  await act(async () => { jest.advanceTimersByTime(400); });
  await act(async () => {
    foreground?.('active');
    jest.advanceTimersByTime(400);
  });
  expect(save).toHaveBeenCalledTimes(1);
  await act(async () => {
    jest.advanceTimersByTime(60_000);
    foreground?.('active');
    jest.advanceTimersByTime(400);
  });
  expect(save).toHaveBeenCalledTimes(status === 422 ? 1 : 2);
  deviceZone = 'America/Denver';
  await act(async () => {
    foreground?.('active');
    jest.advanceTimersByTime(400);
  });
  expect(save).toHaveBeenLastCalledWith(deviceZone, 'auto', false, expect.anything());
  view.unmount();
});

test('Leon sees the Chicago learner’s clock after the fall transition', () => {
  jest.useFakeTimers({ now: new Date('2027-11-08T04:30:00Z') });
  configureViewerTime({ time_zone: mockGuam, time_zone_source: 'manual' });
  const screen = render(<LearnerLocalTime name="Maya Rivera" zone={chicago} />);
  expect(screen.getByText("It's 10:30 PM for Maya Rivera")).toBeTruthy();
  screen.rerender(<LearnerLocalTime name="Maya Rivera" zone={mockGuam} />);
  expect(screen.queryByText(/Maya Rivera/)).toBeNull();
});

test('the time zone search takes the profile page’s keyboard props', async () => {
  const keep = { onFocus: jest.fn(), onContentSizeChange: jest.fn(), onChange: jest.fn() };
  const profile = render(<KeepInputAboveKeyboard value={keep}><TimeZoneSettings /></KeepInputAboveKeyboard>);
  await act(async () => {});
  fireEvent.press(profile.getByText('Change time zone'));
  expect(profile.getByLabelText('Search time zones').props).toEqual(expect.objectContaining(keep));
});
