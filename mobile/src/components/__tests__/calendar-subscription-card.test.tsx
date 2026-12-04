import AsyncStorage from '@react-native-async-storage/async-storage';
import { act, fireEvent, render, waitFor } from '@testing-library/react-native';
import * as Clipboard from 'expo-clipboard';
import { Alert } from 'react-native';

import { CalendarSubscriptionCard } from '../calendar-subscription-card';
import { ApiError } from '@/lib/api';
import { activeSchoolFromSession } from '@/lib/school-context';

jest.mock('@react-native-async-storage/async-storage', () =>
  jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'),
);
jest.mock('expo-clipboard', () => ({
  setStringAsync: jest.fn().mockResolvedValue(undefined),
}));
jest.mock('@/lib/haptics', () => ({ haptic: jest.fn() }));
jest.mock('lucide-react-native', () =>
  new Proxy({}, { get: (_target, name) => (name === '__esModule' ? false : () => null) }),
);

let mockFocusCleanup: (() => void) | null = null;
let mockFocusCallback: (() => void | (() => void)) | null = null;
jest.mock('expo-router', () => {
  const React = jest.requireActual('react') as typeof import('react');
  return {
    useFocusEffect: (callback: () => void | (() => void)) => {
      mockFocusCallback = callback;
      React.useEffect(() => {
        const cleanup = callback();
        mockFocusCleanup = typeof cleanup === 'function' ? cleanup : null;
        return () => {
          if (typeof cleanup === 'function') cleanup();
          if (mockFocusCleanup === cleanup) mockFocusCleanup = null;
        };
      }, [callback]);
    },
  };
});

let mockDemo = false;
jest.mock('@/providers/auth-provider', () => ({
  useCsgAuth: () => ({ demo: mockDemo }),
}));

let mockSession: {
  api: Record<string, jest.Mock>;
  user: { id: number; role: string } | null;
  school: { id: number | null; slug: string | null; name: string | null; calendarSubscriptions?: boolean; explicit: boolean } | null;
  schoolScope: string;
};

jest.mock('@/providers/session-provider', () => ({
  useSession: () => mockSession,
}));

jest.mock('@/lib/school-brand', () => ({
  useSchoolBrand: () => ({ schoolName: 'Fallback School' }),
}));

beforeEach(() => {
  jest.clearAllMocks();
  void AsyncStorage.clear();
  mockDemo = false;
  mockFocusCleanup = null;
  mockFocusCallback = null;
  jest.spyOn(Alert, 'alert').mockImplementation(() => undefined);
  mockSession = {
    api: {
      calendarSubscription: jest.fn(),
      issueCalendarSubscription: jest.fn(),
      rotateCalendarSubscription: jest.fn(),
      revokeCalendarSubscription: jest.fn(),
    },
    user: { id: 12, role: 'student' },
    school: { id: 2, slug: 'harbor-academy', name: 'Harbor Academy', calendarSubscriptions: true, explicit: true },
    schoolScope: 'harbor-academy',
  };
});

afterEach(() => {
  jest.restoreAllMocks();
});

describe('CalendarSubscriptionCard (native)', () => {
  it('extracts calendarSubscriptions from session school features', () => {
    const enabled = activeSchoolFromSession(
      { id: 2, slug: 'harbor-academy', name: 'Harbor Academy', features: { calendar_subscriptions: true } },
      true,
    );
    expect(enabled?.calendarSubscriptions).toBe(true);

    const disabled = activeSchoolFromSession(
      { id: 3, slug: 'cedar-school', name: 'Cedar School', features: {} },
      true,
    );
    expect(disabled?.calendarSubscriptions).toBeUndefined();
  });

  it('stays hidden and does not fetch when the school switch is off, in demo mode, or for staff', () => {
    mockSession.school = { id: 3, slug: 'cedar-school', name: 'Cedar School', explicit: true };
    const offView = render(<CalendarSubscriptionCard />);
    expect(offView.queryByTestId('calendar-subscription-card')).toBeNull();
    expect(mockSession.api.calendarSubscription).not.toHaveBeenCalled();

    mockSession.school = { id: 2, slug: 'harbor-academy', name: 'Harbor Academy', calendarSubscriptions: true, explicit: true };
    mockSession.user = { id: 12, role: 'admin' };
    const staffView = render(<CalendarSubscriptionCard />);
    expect(staffView.queryByTestId('calendar-subscription-card')).toBeNull();

    mockSession.user = { id: 12, role: 'student' };
    mockDemo = true;
    const demoView = render(<CalendarSubscriptionCard />);
    expect(demoView.queryByTestId('calendar-subscription-card')).toBeNull();
  });

  it('subscribes, copies with expo-clipboard, rotates with confirmation, and revokes without persisting the URL', async () => {
    const firstUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=native_first_token_123456';
    const secondUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=native_second_token_123456';

    mockSession.api.calendarSubscription.mockResolvedValue({
      available: true,
      active: false,
      generation: 'gen-0',
    });
    mockSession.api.issueCalendarSubscription.mockResolvedValue({
      available: true,
      active: true,
      generation: 'gen-1',
      url: firstUrl,
    });
    mockSession.api.rotateCalendarSubscription.mockResolvedValue({
      available: true,
      active: true,
      generation: 'gen-2',
      url: secondUrl,
    });
    mockSession.api.revokeCalendarSubscription.mockResolvedValue({
      available: true,
      active: false,
      generation: 'gen-3',
    });

    const view = render(<CalendarSubscriptionCard />);
    await waitFor(() => expect(view.getByTestId('calendar-subscribe-button')).toBeTruthy());

    expect(view.getByText(/For Harbor Academy/)).toBeTruthy();
    expect(view.getByText(/calendar app controls how often events refresh/i)).toBeTruthy();

    fireEvent.press(view.getByTestId('calendar-subscribe-button'));
    await waitFor(() => expect(view.getByTestId('calendar-subscription-url')).toBeTruthy());
    expect(mockSession.api.issueCalendarSubscription).toHaveBeenCalledWith('gen-0', expect.any(AbortSignal));
    expect(view.getByText(firstUrl)).toBeTruthy();

    fireEvent.press(view.getByTestId('calendar-copy-button'));
    await waitFor(() => expect(Clipboard.setStringAsync).toHaveBeenCalledWith(firstUrl));
    expect(await AsyncStorage.getAllKeys()).toEqual([]);

    // Rotate with confirmation
    fireEvent.press(view.getByTestId('calendar-rotate-button'));
    const rotateAlert = jest.mocked(Alert.alert).mock.calls.find(([title]) => title === 'Replace calendar link?');
    expect(rotateAlert).toBeTruthy();
    expect(rotateAlert?.[1]).toContain('stop working');
    const confirmRotate = rotateAlert?.[2]?.find((button) => button.text === 'Replace link');
    act(() => { confirmRotate?.onPress?.(); });

    await waitFor(() => expect(view.getByText(secondUrl)).toBeTruthy());
    expect(mockSession.api.rotateCalendarSubscription).toHaveBeenCalledWith('gen-1', expect.any(AbortSignal));

    // Revoke with confirmation
    fireEvent.press(view.getByTestId('calendar-revoke-button'));
    const revokeAlert = jest.mocked(Alert.alert).mock.calls.find(([title]) => title === 'Revoke calendar link?');
    expect(revokeAlert).toBeTruthy();
    const confirmRevoke = revokeAlert?.[2]?.find((button) => button.text === 'Revoke link');
    act(() => { confirmRevoke?.onPress?.(); });

    await waitFor(() => expect(view.getByTestId('calendar-subscribe-button')).toBeTruthy());
    expect(mockSession.api.revokeCalendarSubscription).toHaveBeenCalledWith('gen-2', expect.any(AbortSignal));
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();
  });

  it('clears the bearer URL on leaving the screen and handles 409 stale generation', async () => {
    const firstUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=blur_secret_token_123456';
    mockSession.api.calendarSubscription
      .mockResolvedValueOnce({ available: true, active: false, generation: 'gen-0' })
      .mockResolvedValueOnce({ available: true, active: true, generation: 'gen-1' })
      .mockResolvedValueOnce({ available: true, active: true, generation: 'gen-fresh' });
    mockSession.api.issueCalendarSubscription.mockResolvedValue({
      available: true,
      active: true,
      generation: 'gen-1',
      url: firstUrl,
    });
    mockSession.api.rotateCalendarSubscription.mockRejectedValue(
      new ApiError('Calendar subscription changed', 409),
    );

    const view = render(<CalendarSubscriptionCard />);
    await waitFor(() => expect(view.getByTestId('calendar-subscribe-button')).toBeTruthy());

    fireEvent.press(view.getByTestId('calendar-subscribe-button'));
    await waitFor(() => expect(view.getByTestId('calendar-subscription-url')).toBeTruthy());

    // Leave the You tab: revealed URL must clear immediately
    act(() => {
      mockFocusCleanup?.();
    });
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();

    // Return to You tab: loads status without revealing the old URL
    act(() => {
      const cleanup = mockFocusCallback?.();
      mockFocusCleanup = typeof cleanup === 'function' ? cleanup : null;
    });
    await waitFor(() => expect(view.getByTestId('calendar-rotate-button')).toBeTruthy());
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();

    // Trigger 409 on rotate -> reloads fresh status and shows alert
    fireEvent.press(view.getByTestId('calendar-rotate-button'));
    const rotateAlert = jest.mocked(Alert.alert).mock.calls.find(([title]) => title === 'Replace calendar link?');
    const confirmRotate = rotateAlert?.[2]?.find((button) => button.text === 'Replace link');
    act(() => { confirmRotate?.onPress?.(); });

    await waitFor(() => expect(view.getByText(/changed in another session/i)).toBeTruthy());
    expect(mockSession.api.calendarSubscription).toHaveBeenCalledTimes(3);
  });

  it('ignores duplicate taps and clears state on school switch', async () => {
    let resolveIssue!: (value: unknown) => void;
    mockSession.api.calendarSubscription
      .mockResolvedValueOnce({ available: true, active: false, generation: 'gen-0' })
      .mockResolvedValueOnce({ available: true, active: false, generation: 'gen-other' });
    mockSession.api.issueCalendarSubscription.mockImplementation(
      () => new Promise((resolve) => { resolveIssue = resolve; }),
    );

    const view = render(<CalendarSubscriptionCard />);
    await waitFor(() => expect(view.getByTestId('calendar-subscribe-button')).toBeTruthy());

    const subscribeButton = view.getByTestId('calendar-subscribe-button');
    fireEvent.press(subscribeButton);
    fireEvent.press(subscribeButton);
    expect(mockSession.api.issueCalendarSubscription).toHaveBeenCalledTimes(1);

    // Switch school while issue is in flight: late response must be ignored
    mockSession.school = { id: 4, slug: 'other-school', name: 'Other School', calendarSubscriptions: true, explicit: true };
    mockSession.schoolScope = 'other-school';
    view.rerender(<CalendarSubscriptionCard />);

    await act(async () => {
      resolveIssue({
        available: true,
        active: true,
        generation: 'gen-1',
        url: 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=stale_school_token',
      });
    });

    await waitFor(() => expect(view.getByText(/For Other School/)).toBeTruthy());
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();
  });
});
