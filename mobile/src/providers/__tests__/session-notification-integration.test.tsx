import AsyncStorage from '@react-native-async-storage/async-storage';
import { act, render, waitFor } from '@testing-library/react-native';
import { useEffect } from 'react';
import { Text } from 'react-native';
import { NotificationObserver } from '@/components/notification-observer';
import { queueIncomingLink, takeIncomingLink, peekIncomingLink } from '@/lib/incoming-link';
import { ApiError } from '@/lib/api';
import { HELD_NOTIFICATION_KEY } from '@/lib/held-notification';
import { notificationStack, type NavigationState } from '@/lib/notification-navigation';
import type { SessionUser, SessionEnrollment } from '@/lib/types';
import { SCHOOL_SELECTION_REQUIRED_CODE } from '@/lib/school-context';
import { SessionProvider, useSession } from '../session-provider';
const mockAuthState = {
  current: {
    loaded: false,
    signedIn: true,
    subject: 'account-a' as string | null,
    demo: false,
    getToken: async () => 'token',
    signOut: async () => undefined,
  },
};
const mockSession = jest.fn();
const mockUnregisterDevice = jest.fn().mockResolvedValue(undefined);

let mockLast: unknown = null;
let mockReceive: (response: unknown) => void;
const mockDispatch = jest.fn();
let mockState: NavigationState;
const mockNavigation = { getRootState: () => mockState, dispatch: mockDispatch, addListener: () => () => {} };
jest.mock('expo-router', () => ({ useNavigationContainerRef: () => mockNavigation, useRootNavigationState: () => mockState }));
jest.mock('expo-notifications', () => ({ dismissAllNotificationsAsync: jest.fn().mockResolvedValue(undefined), clearLastNotificationResponseAsync: jest.fn().mockResolvedValue(undefined), getLastNotificationResponseAsync: async () => mockLast, addNotificationResponseReceivedListener: (receive: typeof mockReceive) => { mockReceive = receive; return { remove: jest.fn() }; } }));
jest.mock('../auth-provider', () => ({ useCsgAuth: () => mockAuthState.current }));
jest.mock('@/lib/api', () => ({
  ...jest.requireActual('@/lib/api'),
  CsgApi: jest.fn().mockImplementation(() => ({
    session: mockSession,
    unregisterDevice: mockUnregisterDevice,
  })),
}));
jest.mock('@/lib/push-notifications', () => ({
  PUSH_TOKEN_KEY: 'csg.push-token',
  registerPushNotifications: jest.fn().mockResolvedValue(null),
}));
jest.mock('@react-native-async-storage/async-storage', () => jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'));

const mockedRegisterPushNotifications = jest.requireMock('@/lib/push-notifications').registerPushNotifications as jest.Mock;

const userA: SessionUser = {
  id: 7,
  full_name: 'Student A',
  email: 'a@example.com',
  role: 'student',
  avatar_url: null,
  is_admin: false,
  is_staff: false,
  clerk_id: 'account-a',
  first_name: 'Student',
  last_name: 'A',
  github_username: null,
};

const userB: SessionUser = { ...userA, id: 8, full_name: 'Student B', email: 'b@example.com', clerk_id: 'account-b', last_name: 'B' };
type ObservedSession = {
  user: SessionUser | null;
  enrollments: SessionEnrollment[];
  accessDenied: boolean;
  schoolSelectionRequired: boolean;
  refresh: () => Promise<void>;
  selectSchool: ReturnType<typeof useSession>['selectSchool'];
  signOut: () => Promise<void>;
};

let observedSession: ObservedSession | null = null;

function SessionObserver() {
  const session = useSession();
  useEffect(() => { observedSession = session; }, [session]);
  return <Text>{session.user?.id || 'none'}</Text>;
}

beforeEach(async () => {
  mockAuthState.current = {
    ...mockAuthState.current,
    loaded: false,
    signedIn: false,
    subject: null,
    signOut: async () => undefined,
  };
  observedSession = null;
  takeIncomingLink();
  mockLast = null; mockDispatch.mockClear();
  mockState = { routes: [{ name: '(app)', state: { key: 'app-stack', routes: [{ name: '(tabs)' }] } }], routeNames: ['(app)'] };
  await AsyncStorage.clear();
  jest.restoreAllMocks();
  mockSession.mockReset();
  mockedRegisterPushNotifications.mockClear();
});


const tree = () => <SessionProvider><SessionObserver /><NotificationObserver /></SessionProvider>;
async function signedOutRefresh(screen: ReturnType<typeof render>) {
  mockAuthState.current = { ...mockAuthState.current, loaded: true };
  screen.rerender(tree());
  await act(async () => { await observedSession!.refresh(); });
  expect(mockDispatch).not.toHaveBeenCalled();
}
async function signIn(screen: ReturnType<typeof render>, subject = 'account-a', user = userA) {
  mockAuthState.current = { ...mockAuthState.current, signedIn: true, subject };
  mockSession.mockResolvedValue({ user, enrollments: [] });
  screen.rerender(tree());
  await act(async () => { await observedSession!.refresh(); });
}
it.each(['', '&school_slug=actualize', '&school_slug=old%20school'])('keeps a cold lesson link through sign-in with query suffix %s', async suffix => {
  queueIncomingLink(`/lessons/42?cohort_id=2${suffix}`);
  const screen = render(tree());
  await signedOutRefresh(screen);
  expect(peekIncomingLink()).toBe('/lesson/42?cohort_id=2');
  await signIn(screen);
  await waitFor(() => expect(mockDispatch).toHaveBeenCalledTimes(1));
  expect(mockDispatch.mock.calls[0][0].payload).toEqual(expect.objectContaining(notificationStack('/lesson/42?cohort_id=2')));
});
it('clears a held link when a different Clerk subject replaces the signed-in account', async () => {
  const screen = render(tree()); await signedOutRefresh(screen); await signIn(screen);
  mockState = { routes: [{ name: '(auth)' }], routeNames: ['(app)', '(auth)'] };
  act(() => queueIncomingLink('/lessons/42'));
  await signIn(screen, 'account-b', userB);
  expect(peekIncomingLink()).toBeNull();
  mockState = { routes: [{ name: '(app)', state: { key: 'app-stack', routes: [{ name: '(tabs)' }] } }], routeNames: ['(app)'] };
  screen.rerender(tree()); await act(async () => {});
  expect(mockDispatch).not.toHaveBeenCalled();
});
it('keeps a tapped push held while signed out and opens it only for its recipient', async () => {
  mockLast = { notification: { request: { identifier: 'cold-push', content: { data: { recipient_user_id: userA.id, path: '/lesson/42' } } } } };
  const screen = render(tree());
  await signedOutRefresh(screen);
  await waitFor(async () => expect(await AsyncStorage.getItem(HELD_NOTIFICATION_KEY)).not.toBeNull());
  await signIn(screen);
  await waitFor(() => expect(mockDispatch).toHaveBeenCalledTimes(1));
  expect(mockDispatch.mock.calls[0][0].payload).toEqual(expect.objectContaining(notificationStack('/lesson/42')));
});

it('clears a held link on real sign-out even when Clerk retains the subject', async () => {
  const screen = render(tree()); await signedOutRefresh(screen); await signIn(screen);
  mockState = { routes: [{ name: '(auth)' }], routeNames: ['(app)', '(auth)'] };
  act(() => queueIncomingLink('/lessons/42'));
  mockAuthState.current = { ...mockAuthState.current, signedIn: false };
  screen.rerender(tree()); await act(async () => {});
  expect(peekIncomingLink()).toBeNull();
});

const schools = [
  { id: 1, slug: 'csg', name: 'Code School of Guam' },
  { id: 2, slug: 'actualize', name: 'Actualize' },
];
function scopedSession(user: SessionUser, slug = 'csg') {
  const school = schools.find((choice) => choice.slug === slug);
  return { user, school, schools, enrollments: [] };
}
function schoolPush(recipient: number) {
  return { notification: { request: { identifier: 'school-push', content: {
    data: { recipient_user_id: recipient, school_slug: 'actualize', path: '/lesson/42' },
  } } } };
}

it.each(['push', 'app link'])('switches the real session before navigating a cross-school %s', async source => {
  mockAuthState.current = { ...mockAuthState.current, loaded: true, signedIn: true, subject: 'account-a' };
  let completeSwitch!: (value: ReturnType<typeof scopedSession>) => void;
  mockSession.mockImplementation((slug?: string) => slug === 'actualize'
    ? new Promise(resolve => { completeSwitch = resolve; })
    : Promise.resolve(scopedSession(userA)));
  const screen = render(tree());
  await waitFor(() => expect(observedSession?.user?.id).toBe(userA.id));
  if (source === 'push') {
    await act(async () => { mockReceive(schoolPush(userA.id)); });
    await waitFor(async () => expect(await AsyncStorage.getItem(HELD_NOTIFICATION_KEY)).not.toBeNull());
  } else {
    act(() => queueIncomingLink('/lessons/42?school_slug=actualize'));
  }
  await waitFor(() => expect(mockSession).toHaveBeenCalledWith('actualize'));
  expect(mockDispatch).not.toHaveBeenCalled();
  await act(async () => { completeSwitch(scopedSession(userA, 'actualize')); });
  await waitFor(() => expect(mockDispatch).toHaveBeenCalledTimes(1));
  expect(mockDispatch.mock.calls[0][0].payload).toEqual(expect.objectContaining(notificationStack('/lesson/42')));
  screen.unmount();
});

it('waits for the picker to establish the account and discards a different recipient', async () => {
  mockAuthState.current = { ...mockAuthState.current, loaded: true, signedIn: true, subject: 'account-b' };
  mockSession.mockRejectedValue(new ApiError('Choose a school', 403, SCHOOL_SELECTION_REQUIRED_CODE, schools));
  render(tree());
  await waitFor(() => expect(observedSession?.schoolSelectionRequired).toBe(true));
  await act(async () => { mockReceive(schoolPush(userA.id)); });
  expect(mockSession).not.toHaveBeenCalledWith('actualize');
  expect(mockDispatch).not.toHaveBeenCalled();

  mockSession.mockResolvedValue(scopedSession(userB));
  await act(async () => { await observedSession!.selectSchool('csg'); });
  await waitFor(async () => expect(await AsyncStorage.getItem(HELD_NOTIFICATION_KEY)).toBeNull());
  expect(mockSession).not.toHaveBeenCalledWith('actualize');
  expect(mockDispatch).not.toHaveBeenCalled();
});
