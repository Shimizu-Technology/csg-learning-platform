import AsyncStorage from '@react-native-async-storage/async-storage';
import { act, fireEvent, render, waitFor } from '@testing-library/react-native';
import * as Clipboard from 'expo-clipboard';
import { Alert, AppState, StyleSheet, type AppStateStatus } from 'react-native';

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

let mockAppStateListener: ((state: AppStateStatus) => void) | null = null;
const originalAppState = AppState.currentState;

beforeEach(() => {
  jest.clearAllMocks();
  void AsyncStorage.clear();
  mockDemo = false;
  mockFocusCleanup = null;
  mockFocusCallback = null;
  mockAppStateListener = null;
  AppState.currentState = 'active';
  jest.spyOn(AppState, 'addEventListener').mockImplementation((_event, listener) => {
    mockAppStateListener = listener;
    return { remove: jest.fn() };
  });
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
  AppState.currentState = originalAppState;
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
    const help = view.getByText(/calendar app controls how often events refresh/i);
    expect(help).toHaveTextContent(/Treat this link like a password; replace it if you shared it by mistake\./);
    expect(help).not.toHaveProp('numberOfLines');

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
    expect(rotateAlert?.[1]).toContain('Your calendar provider may keep events it already downloaded until you remove them.');
    expect(rotateAlert?.[1]).not.toContain('stay there');
    const confirmRotate = rotateAlert?.[2]?.find((button) => button.text === 'Replace link');
    act(() => { confirmRotate?.onPress?.(); });

    await waitFor(() => expect(view.getByText(secondUrl)).toBeTruthy());
    expect(mockSession.api.rotateCalendarSubscription).toHaveBeenCalledWith('gen-1', expect.any(AbortSignal));

    // Revoke with confirmation
    fireEvent.press(view.getByTestId('calendar-revoke-button'));
    const revokeAlert = jest.mocked(Alert.alert).mock.calls.find(([title]) => title === 'Revoke calendar link?');
    expect(revokeAlert).toBeTruthy();
    expect(revokeAlert?.[1]).toContain('Your calendar provider may keep events it already downloaded until you remove them.');
    expect(revokeAlert?.[1]).not.toContain('stay there');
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

  it('clears the bearer URL and blocks pending reveals as soon as AppState leaves active', async () => {
    const visibleUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=appstate_visible_token';
    const pendingUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=appstate_pending_token';
    let resolveRotate!: (value: unknown) => void;

    mockSession.api.calendarSubscription
      .mockResolvedValueOnce({ available: true, active: false, generation: 'gen-0' })
      .mockResolvedValueOnce({ available: true, active: true, generation: 'gen-1' })
      .mockResolvedValueOnce({ available: true, active: true, generation: 'gen-2' });
    mockSession.api.issueCalendarSubscription.mockResolvedValue({
      available: true,
      active: true,
      generation: 'gen-1',
      url: visibleUrl,
    });
    mockSession.api.rotateCalendarSubscription.mockImplementation(
      () => new Promise((resolve) => { resolveRotate = resolve; }),
    );

    const view = render(<CalendarSubscriptionCard />);
    await waitFor(() => expect(view.getByTestId('calendar-subscribe-button')).toBeTruthy());

    fireEvent.press(view.getByTestId('calendar-subscribe-button'));
    await waitFor(() => expect(view.getByTestId('calendar-subscription-url')).toBeTruthy());
    expect(view.getByText(visibleUrl)).toBeTruthy();

    // iOS fires 'inactive' before taking the app-switcher snapshot
    act(() => {
      mockAppStateListener?.('inactive');
    });
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();
    expect(view.queryByText(visibleUrl)).toBeNull();

    // Background and return to active: URL stays cleared and status refreshes
    act(() => {
      mockAppStateListener?.('background');
      mockAppStateListener?.('active');
    });
    await waitFor(() => expect(mockSession.api.calendarSubscription).toHaveBeenCalledTimes(2));
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();

    // Start a rotate, then leave active before it finishes: late response must not reveal URL
    fireEvent.press(view.getByTestId('calendar-rotate-button'));
    const rotateAlert = jest.mocked(Alert.alert).mock.calls.find(([title]) => title === 'Replace calendar link?');
    const confirmRotate = rotateAlert?.[2]?.find((button) => button.text === 'Replace link');
    act(() => { confirmRotate?.onPress?.(); });

    act(() => {
      mockAppStateListener?.('inactive');
    });

    await act(async () => {
      resolveRotate({
        available: true,
        active: true,
        generation: 'gen-2',
        url: pendingUrl,
      });
    });

    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();
    expect(view.queryByText(pendingUrl)).toBeNull();

    act(() => {
      mockAppStateListener?.('active');
    });
    await waitFor(() => expect(mockSession.api.calendarSubscription).toHaveBeenCalledTimes(3));
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();
  });

  it('allows the loading status copy to wrap beside the spinner at large text sizes', () => {
    mockSession.api.calendarSubscription.mockReturnValue(new Promise(() => undefined));

    const view = render(<CalendarSubscriptionCard />);
    const loadingText = view.getByText('Checking calendar status…');
    const style = StyleSheet.flatten(loadingText.props.style);

    expect(style.flex).toBe(1);
    expect(style.flexShrink).toBe(1);
    expect(style.minWidth).toBe(0);
  });

  it('clears an already-visible bearer URL on 409 conflict', async () => {
    const visibleUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=native_visible_409';
    mockSession.api.calendarSubscription
      .mockResolvedValueOnce({ available: true, active: false, generation: 'gen-0' })
      .mockResolvedValueOnce({ available: true, active: true, generation: 'gen-fresh' });
    mockSession.api.issueCalendarSubscription.mockResolvedValue({
      available: true,
      active: true,
      generation: 'gen-1',
      url: visibleUrl,
    });
    mockSession.api.rotateCalendarSubscription.mockRejectedValue(
      new ApiError('Calendar subscription changed', 409),
    );

    const view = render(<CalendarSubscriptionCard />);
    await waitFor(() => expect(view.getByTestId('calendar-subscribe-button')).toBeTruthy());

    fireEvent.press(view.getByTestId('calendar-subscribe-button'));
    await waitFor(() => expect(view.getByTestId('calendar-subscription-url')).toBeTruthy());
    expect(view.getByText(visibleUrl)).toBeTruthy();

    fireEvent.press(view.getByTestId('calendar-rotate-button'));
    const rotateAlert = jest.mocked(Alert.alert).mock.calls.find(([title]) => title === 'Replace calendar link?');
    const confirmRotate = rotateAlert?.[2]?.find((button) => button.text === 'Replace link');
    act(() => { confirmRotate?.onPress?.(); });

    await waitFor(() => expect(view.getByText(/changed in another session/i)).toBeTruthy());
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();
    expect(view.queryByText(visibleUrl)).toBeNull();
    expect(mockSession.api.calendarSubscription).toHaveBeenCalledTimes(2);
  });

  it('clears an already-visible bearer URL on account change and sign-out', async () => {
    const firstUserUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=native_user12_token';
    const secondUserUrl = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=native_user99_token';

    mockSession.api.calendarSubscription
      .mockResolvedValueOnce({ available: true, active: false, generation: 'gen-u12-0' })
      .mockResolvedValueOnce({ available: true, active: false, generation: 'gen-u99-0' })
      .mockResolvedValueOnce({ available: true, active: true, generation: 'gen-u99-1' });
    mockSession.api.issueCalendarSubscription
      .mockResolvedValueOnce({ available: true, active: true, generation: 'gen-u12-1', url: firstUserUrl })
      .mockResolvedValueOnce({ available: true, active: true, generation: 'gen-u99-1', url: secondUserUrl });

    const view = render(<CalendarSubscriptionCard />);
    await waitFor(() => expect(view.getByTestId('calendar-subscribe-button')).toBeTruthy());

    fireEvent.press(view.getByTestId('calendar-subscribe-button'));
    await waitFor(() => expect(view.getByTestId('calendar-subscription-url')).toBeTruthy());
    expect(view.getByText(firstUserUrl)).toBeTruthy();

    // Switch account while bearer URL is visible
    mockSession.user = { id: 99, role: 'student' };
    view.rerender(<CalendarSubscriptionCard />);
    await waitFor(() => expect(view.getByTestId('calendar-subscribe-button')).toBeTruthy());
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();
    expect(view.queryByText(firstUserUrl)).toBeNull();

    // Reveal a URL for user 99, then sign out
    fireEvent.press(view.getByTestId('calendar-subscribe-button'));
    await waitFor(() => expect(view.getByTestId('calendar-subscription-url')).toBeTruthy());
    expect(view.getByText(secondUserUrl)).toBeTruthy();

    mockSession.user = null;
    view.rerender(<CalendarSubscriptionCard />);
    expect(view.queryByTestId('calendar-subscription-card')).toBeNull();
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();

    // Signing back in does not re-reveal the previous URL
    mockSession.user = { id: 99, role: 'student' };
    view.rerender(<CalendarSubscriptionCard />);
    await waitFor(() => expect(view.getByTestId('calendar-rotate-button')).toBeTruthy());
    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();
    expect(view.queryByText(secondUserUrl)).toBeNull();
  });

  it('ignores stale clipboard completions after link replacement, blur, or AppState exit', async () => {
    const u1 = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=native_clip_u1';
    const u2 = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=native_clip_u2';
    const u3 = 'https://calendar-api.example.test/api/v1/calendar/feed.ics?token=native_clip_u3';

    let resolveCopy1!: () => void;
    let resolveCopy2!: () => void;
    let rejectCopy3!: (err: Error) => void;
    jest.mocked(Clipboard.setStringAsync)
      .mockImplementationOnce(() => new Promise<boolean>((resolve) => { resolveCopy1 = () => resolve(true); }))
      .mockImplementationOnce(() => new Promise<boolean>((resolve) => { resolveCopy2 = () => resolve(true); }))
      .mockImplementationOnce(() => new Promise<boolean>((_resolve, reject) => { rejectCopy3 = reject; }));

    mockSession.api.calendarSubscription
      .mockResolvedValueOnce({ available: true, active: false, generation: 'gen-0' })
      .mockResolvedValueOnce({ available: true, active: true, generation: 'gen-2' });
    mockSession.api.issueCalendarSubscription.mockResolvedValue({
      available: true,
      active: true,
      generation: 'gen-1',
      url: u1,
    });
    mockSession.api.rotateCalendarSubscription
      .mockResolvedValueOnce({
        available: true,
        active: true,
        generation: 'gen-2',
        url: u2,
      })
      .mockResolvedValueOnce({
        available: true,
        active: true,
        generation: 'gen-3',
        url: u3,
      });

    const view = render(<CalendarSubscriptionCard />);
    await waitFor(() => expect(view.getByTestId('calendar-subscribe-button')).toBeTruthy());

    fireEvent.press(view.getByTestId('calendar-subscribe-button'));
    await waitFor(() => expect(view.getByText(u1)).toBeTruthy());

    // Start copying U1, then rotate to U2 before U1 copy resolves
    fireEvent.press(view.getByTestId('calendar-copy-button'));
    fireEvent.press(view.getByTestId('calendar-rotate-button'));
    const rotateAlert = jest.mocked(Alert.alert).mock.calls.find(([title]) => title === 'Replace calendar link?');
    const confirmRotate = rotateAlert?.[2]?.find((button) => button.text === 'Replace link');
    act(() => { confirmRotate?.onPress?.(); });

    await waitFor(() => expect(view.getByText(u2)).toBeTruthy());

    await act(async () => {
      resolveCopy1();
    });

    expect(view.getByText('Copy link')).toBeTruthy();
    expect(view.queryByText('Copied')).toBeNull();
    expect(view.queryByText('Calendar link copied.')).toBeNull();

    // Start copying U2, then leave the screen (blur) before copy resolves -> cleared feedback stays cleared
    fireEvent.press(view.getByTestId('calendar-copy-button'));
    act(() => {
      mockFocusCleanup?.();
    });
    await act(async () => {
      resolveCopy2();
    });

    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();
    expect(view.queryByText('Calendar link copied.')).toBeNull();

    // Return to screen, rotate to U3, start copy, then background app before copy rejects -> no stale error
    act(() => {
      const cleanup = mockFocusCallback?.();
      mockFocusCleanup = typeof cleanup === 'function' ? cleanup : null;
    });
    await waitFor(() => expect(view.getByTestId('calendar-rotate-button')).toBeTruthy());

    fireEvent.press(view.getByTestId('calendar-rotate-button'));
    const rotateCalls = jest.mocked(Alert.alert).mock.calls.filter(([title]) => title === 'Replace calendar link?');
    const confirmRotate2 = rotateCalls.at(-1)?.[2]?.find((button) => button.text === 'Replace link');
    act(() => { confirmRotate2?.onPress?.(); });
    await waitFor(() => expect(view.getByText(u3)).toBeTruthy());

    fireEvent.press(view.getByTestId('calendar-copy-button'));
    act(() => {
      mockAppStateListener?.('inactive');
    });
    await act(async () => {
      rejectCopy3(new Error('Clipboard unavailable'));
    });

    expect(view.queryByTestId('calendar-subscription-url')).toBeNull();
    expect(view.queryByText(/Could not copy the link automatically/i)).toBeNull();
  });
});
