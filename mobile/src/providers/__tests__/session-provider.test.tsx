import * as Notifications from 'expo-notifications';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { act, render, waitFor } from '@testing-library/react-native';
import { useEffect } from 'react';
import { AppState, Text, type AppStateStatus } from 'react-native';

import { ApiError } from '@/lib/api';
import { activateUserConversationStorage, loadConversationDraft, saveConversationDraft } from '@/lib/conversation-storage';
import { clearMaintenanceState, getMaintenanceState, resetMaintenanceStateForTests, setMaintenanceState } from '@/lib/maintenance-mode';
import type { ActiveSchool } from '@/lib/school-context';
import { serializeCachedSession, serializeCachedSessionUser } from '@/lib/session-access';
import type { SessionEnrollment, SessionUser } from '@/lib/types';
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
const mockReadSession = jest.fn();
const mockMaintenanceStatus = jest.fn();
const mockUpdateTimeZone = jest.fn();
const mockUnregisterDevice = jest.fn().mockResolvedValue(undefined);

jest.mock('expo-notifications', () => ({ dismissAllNotificationsAsync: jest.fn().mockResolvedValue(undefined), clearLastNotificationResponseAsync: jest.fn().mockResolvedValue(undefined) }));
jest.mock('../auth-provider', () => ({ useCsgAuth: () => mockAuthState.current }));
jest.mock('@/lib/api', () => ({
  ...jest.requireActual('@/lib/api'),
  CsgApi: jest.fn().mockImplementation(() => ({
    session: mockSession,
    readSession: mockReadSession,
    maintenanceStatus: mockMaintenanceStatus,
    updateTimeZone: mockUpdateTimeZone,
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
const bridgedUserA: SessionUser = { ...userA, clerk_id: 'legacy-account-a' };
const alumniEnrollment: SessionEnrollment = {
  id: 10,
  cohort: { id: 4, name: 'CSG Alumni', cohort_type: 'alumni', start_date: '2026-09-01', status: 'active' },
  status: 'active',
  access_expires_at: null,
  enrolled_at: '2026-09-01T00:00:00Z',
};

type ObservedSession = {
  user: SessionUser | null;
  enrollments: SessionEnrollment[];
  school: ActiveSchool | null;
  loading: boolean;
  error: string | null;
  accessDenied: boolean;
  accessRefreshError: boolean;
  refresh: () => Promise<void>;
  selectSchool: (slug: string, options?: { id?: number | null; name?: string | null; shortName?: string | null }) => Promise<void>;
  updateTimeZone?: (zone: string | null, source: 'auto' | 'manual') => Promise<void>;
  signOut: () => Promise<void>;
};

let observedSession: ObservedSession | null = null;

function SessionObserver() {
  const session = useSession();
  useEffect(() => { observedSession = session; }, [session]);
  return <Text>{session.user?.id || 'none'}</Text>;
}

function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((resolver) => { resolve = resolver; });
  return { promise, resolve };
}

beforeEach(async () => {
  mockAuthState.current = {
    ...mockAuthState.current,
    loaded: false,
    signedIn: true,
    subject: 'account-a',
    signOut: async () => undefined,
  };
  observedSession = null;
  activateUserConversationStorage(userA.id);
  activateUserConversationStorage(userB.id);
  await AsyncStorage.clear();
  jest.restoreAllMocks();
  mockSession.mockReset();
  mockReadSession.mockReset();
  mockMaintenanceStatus.mockReset();
  mockUpdateTimeZone.mockReset();
  mockedRegisterPushNotifications.mockClear();
});

it('exposes all session enrollments for cohort-aware navigation', async () => {
  const enrollments: SessionEnrollment[] = [
    {
      id: 10,
      cohort: { id: 4, name: 'CSG Alumni', cohort_type: 'alumni', start_date: '2026-09-01', status: 'active' },
      status: 'active',
      access_expires_at: null,
      enrolled_at: '2026-09-01T00:00:00Z',
    },
    {
      id: 11,
      cohort: { id: 5, name: 'Cohort 3', cohort_type: 'standard', start_date: '2026-06-01', status: 'active' },
      status: 'active',
      access_expires_at: null,
      enrolled_at: '2026-06-01T00:00:00Z',
    },
  ];
  mockSession.mockResolvedValueOnce({ user: userA, enrollments });

  render(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.refresh(); });

  expect(observedSession!.enrollments).toEqual(enrollments);
});

it('passes push registration a predicate that expires with the refresh', async () => {
  mockSession.mockResolvedValueOnce({ user: userA });
  const view = render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.refresh(); });
  await waitFor(() => expect(mockedRegisterPushNotifications).toHaveBeenCalledTimes(1));
  const isCurrentRefresh = mockedRegisterPushNotifications.mock.calls[0][1] as () => boolean;
  expect(isCurrentRefresh()).toBe(true);

  mockAuthState.current = { ...mockAuthState.current, subject: 'account-b' };
  view.rerender(<SessionProvider><SessionObserver /></SessionProvider>);
  expect(isCurrentRefresh()).toBe(false);
});

it('ignores an account A refresh that completes after account B', async () => {
  const accountA = deferred<{ user: SessionUser }>();
  mockSession
    .mockReturnValueOnce(accountA.promise)
    .mockResolvedValueOnce({ user: userB });
  const view = render(<SessionProvider><SessionObserver /></SessionProvider>);

  let staleRefresh!: Promise<void>;
  act(() => { staleRefresh = observedSession!.refresh(); });
  expect(mockSession).toHaveBeenCalledTimes(1);

  mockAuthState.current = { ...mockAuthState.current, subject: 'account-b' };
  view.rerender(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.refresh(); });
  expect(observedSession!.user?.id).toBe(userB.id);

  accountA.resolve({ user: userA });
  await act(async () => { await staleRefresh; });
  expect(observedSession!.user?.id).toBe(userB.id);
});

it('masks account A and rejects its response immediately after an account B render', async () => {
  const accountA = deferred<{ user: SessionUser }>();
  mockSession
    .mockResolvedValueOnce({ user: userA })
    .mockReturnValueOnce(accountA.promise)
    .mockResolvedValueOnce({ user: userB });
  const view = render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.refresh(); });
  expect(observedSession!.user?.id).toBe(userA.id);

  let staleRefresh!: Promise<void>;
  act(() => { staleRefresh = observedSession!.refresh(); });
  mockAuthState.current = { ...mockAuthState.current, subject: 'account-b' };
  view.rerender(<SessionProvider><SessionObserver /></SessionProvider>);
  expect(observedSession!.user).toBeNull();

  accountA.resolve({ user: userA });
  await act(async () => { await staleRefresh; });
  expect(observedSession!.user).toBeNull();

  await act(async () => { await observedSession!.refresh(); });
  expect(observedSession!.user?.id).toBe(userB.id);
});

it('ignores an in-flight refresh after sign-out', async () => {
  const accountA = deferred<{ user: SessionUser }>();
  mockSession.mockReturnValueOnce(accountA.promise);
  const view = render(<SessionProvider><SessionObserver /></SessionProvider>);

  let staleRefresh!: Promise<void>;
  act(() => { staleRefresh = observedSession!.refresh(); });
  mockAuthState.current = { ...mockAuthState.current, signedIn: false, subject: null };
  view.rerender(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.refresh(); });

  accountA.resolve({ user: userA });
  await act(async () => { await staleRefresh; });
  expect(observedSession!.user).toBeNull();
});

it.each([new ApiError('Offline'), new Error('Unexpected failure')])(
  'distinguishes an access denial from a failed retry (%s) and clears the failure on retry',
  async (failure) => {
    const retry = deferred<{ user: SessionUser }>();
    mockSession
      .mockRejectedValueOnce(new ApiError('No access', 403, 'account_not_authorized'))
      .mockRejectedValueOnce(failure)
      .mockReturnValueOnce(retry.promise);
    render(<SessionProvider><SessionObserver /></SessionProvider>);

    await act(async () => { await observedSession!.refresh(); });
    expect(observedSession).toMatchObject({ accessDenied: true, accessRefreshError: false });

    await act(async () => { await observedSession!.refresh(); });
    expect(observedSession).toMatchObject({ accessDenied: true, accessRefreshError: true });

    let refresh!: Promise<void>;
    act(() => { refresh = observedSession!.refresh(); });
    expect(observedSession).toMatchObject({ accessDenied: true, accessRefreshError: false });
    await act(async () => {
      retry.resolve({ user: userA });
      await refresh;
    });
    expect(observedSession).toMatchObject({ accessDenied: false, accessRefreshError: false });
  },
);

it('does not clear account A data when account B has an invalid cache entry', async () => {
  mockSession.mockResolvedValueOnce({ user: userA });
  const view = render(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.refresh(); });
  await saveConversationDraft(userA.id, 'channel', 3, 'Account A draft');

  await AsyncStorage.setItem('csg.session.user.account-b', '{"id":8}');
  mockAuthState.current = { ...mockAuthState.current, subject: 'account-b' };
  mockSession.mockRejectedValueOnce(new ApiError('No access', 403, 'account_not_authorized'));
  view.rerender(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.refresh(); });

  expect(observedSession!.accessDenied).toBe(true);
  expect(await loadConversationDraft(userA.id, 'channel', 3)).toBe('Account A draft');
  await act(async () => { await observedSession!.signOut(); });
  expect(await loadConversationDraft(userA.id, 'channel', 3)).toBe('Account A draft');
});

it('does not clear account A when sign-out happens before account B refreshes', async () => {
  mockSession.mockResolvedValueOnce({ user: userA });
  const view = render(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.refresh(); });
  await saveConversationDraft(userA.id, 'channel', 3, 'Keep account A draft');

  mockAuthState.current = { ...mockAuthState.current, subject: 'account-b' };
  view.rerender(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.signOut(); });

  expect(await loadConversationDraft(userA.id, 'channel', 3)).toBe('Keep account A draft');
});

it('keeps a valid server session when writing its cache fails', async () => {
  jest.spyOn(AsyncStorage, 'setItem').mockRejectedValueOnce(new Error('Storage unavailable'));
  mockSession.mockResolvedValueOnce({ user: userA });
  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.refresh(); });

  expect(observedSession!.user?.id).toBe(userA.id);
  expect(observedSession!.accessDenied).toBe(false);
});

it('accepts a server-authorized production identity whose legacy Clerk id is preserved', async () => {
  mockAuthState.current = { ...mockAuthState.current, subject: 'production-account-a' };
  mockSession.mockResolvedValueOnce({ user: bridgedUserA });
  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.refresh(); });

  expect(observedSession!.user).toEqual(bridgedUserA);
  await waitFor(async () => {
    const cached = JSON.parse((await AsyncStorage.getItem('csg.session.user.production-account-a'))!);
    expect(cached).toMatchObject({ version: 4, subject: 'production-account-a', user: bridgedUserA, enrollments: [] });
  });
});

it('restores a subject-bound bridged session during a transient outage', async () => {
  mockAuthState.current = { ...mockAuthState.current, subject: 'production-account-a' };
  await AsyncStorage.setItem(
    'csg.session.user.production-account-a',
    serializeCachedSessionUser(bridgedUserA, 'production-account-a'),
  );
  mockSession.mockRejectedValueOnce(new ApiError('Offline'));
  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.refresh(); });

  expect(observedSession!.user).toEqual(bridgedUserA);
});

it('restores cached enrollments during a transient outage', async () => {
  await AsyncStorage.setItem(
    'csg.session.user.account-a',
    serializeCachedSession(userA, [alumniEnrollment], 'account-a'),
  );
  mockSession.mockRejectedValueOnce(new ApiError('Offline'));
  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.refresh(); });

  expect(observedSession!.user).toEqual(userA);
  expect(observedSession!.enrollments).toEqual([alumniEnrollment]);
});

it('restores a saved time zone on offline startup without a successful session refresh', async () => {
  const previous: SessionUser = { ...userA, time_zone: 'America/Denver', time_zone_source: 'manual' };
  const preference = { time_zone: 'America/Chicago', time_zone_source: 'manual' };
  mockSession.mockResolvedValueOnce({ user: previous, enrollments: [alumniEnrollment] });
  mockUpdateTimeZone.mockResolvedValueOnce(preference);
  const online = render(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.refresh(); });
  await act(async () => { await observedSession!.updateTimeZone!('America/Chicago', 'manual'); });
  expect(observedSession!.user).toMatchObject(preference);
  online.unmount();

  mockAuthState.current = { ...mockAuthState.current, loaded: true };
  mockSession.mockRejectedValue(new ApiError('Offline'));
  observedSession = null;
  render(<SessionProvider><SessionObserver /></SessionProvider>);
  await waitFor(() => expect(observedSession?.user).toMatchObject(preference));
  expect(observedSession!.enrollments).toEqual([alumniEnrollment]);
  expect(mockUpdateTimeZone).toHaveBeenCalledTimes(1);
});

it('restores a matching cached session with an explicitly null community policy', async () => {
  const cachedUser: SessionUser = { ...userA, community_policy: null };
  await AsyncStorage.setItem('csg.session.user.account-a', JSON.stringify(cachedUser));
  mockSession.mockRejectedValueOnce(new ApiError('Offline'));
  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.refresh(); });

  expect(observedSession!.user).toEqual(cachedUser);
});

it('rejects an offline cache entry that belongs to another Clerk subject', async () => {
  await AsyncStorage.setItem('csg.session.user.account-a', JSON.stringify(userB));
  mockSession.mockRejectedValueOnce(new ApiError('Offline'));
  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.refresh(); });

  expect(observedSession!.user).toBeNull();
  expect(await AsyncStorage.getItem('csg.session.user.account-a')).toBeNull();
});

it('clears active account data on access denial even when its session cache is missing', async () => {
  mockSession.mockResolvedValueOnce({ user: userA });
  render(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.refresh(); });
  await saveConversationDraft(userA.id, 'channel', 3, 'Remove denied account draft');
  await AsyncStorage.removeItem('csg.session.user.account-a');
  mockSession.mockRejectedValueOnce(new ApiError('No access', 403, 'account_not_authorized'));

  await act(async () => { await observedSession!.refresh(); });

  expect(observedSession!.accessDenied).toBe(true);
  expect(await loadConversationDraft(userA.id, 'channel', 3)).toBe('');
});

it('reactivates authored storage after access returns for the same subject', async () => {
  mockSession.mockResolvedValueOnce({ user: userA });
  render(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.refresh(); });
  mockSession.mockRejectedValueOnce(new ApiError('No access', 403, 'account_not_authorized'));
  await act(async () => { await observedSession!.refresh(); });
  expect(observedSession!.accessDenied).toBe(true);

  mockSession.mockResolvedValueOnce({ user: userA });
  await act(async () => { await observedSession!.refresh(); });
  await saveConversationDraft(userA.id, 'channel', 3, 'Recovered account draft');

  expect(observedSession!.accessDenied).toBe(false);
  expect(await loadConversationDraft(userA.id, 'channel', 3)).toBe('Recovered account draft');
});

it('does not clear another account from a wrong-subject cache during sign-out', async () => {
  await saveConversationDraft(userB.id, 'channel', 3, 'Keep account B draft');
  await AsyncStorage.setItem('csg.session.user.account-a', JSON.stringify(userB));
  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.signOut(); });

  expect(await loadConversationDraft(userB.id, 'channel', 3)).toBe('Keep account B draft');
});

it('signs out of Clerk when local storage cleanup fails', async () => {
  const signOut = jest.fn().mockResolvedValue(undefined);
  mockAuthState.current = { ...mockAuthState.current, signOut };
  jest.spyOn(AsyncStorage, 'multiRemove').mockRejectedValueOnce(new Error('Storage unavailable'));
  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.signOut(); });

  expect(signOut).toHaveBeenCalledTimes(1);
});

it('removes a session cache write that finishes after sign-out', async () => {
  const originalSetItem = AsyncStorage.setItem.bind(AsyncStorage);
  let releaseCacheWrite = () => {};
  let markCacheWriteStarted = () => {};
  const cacheWriteGate = new Promise<void>((resolve) => { releaseCacheWrite = resolve; });
  const cacheWriteStarted = new Promise<void>((resolve) => { markCacheWriteStarted = resolve; });
  jest.spyOn(AsyncStorage, 'setItem').mockImplementationOnce(async (key, value) => {
    markCacheWriteStarted();
    await cacheWriteGate;
    await originalSetItem(key, value);
  });
  mockSession.mockResolvedValueOnce({ user: userA });
  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await act(async () => { await observedSession!.refresh(); });
  await cacheWriteStarted;
  await act(async () => { await observedSession!.signOut(); });
  releaseCacheWrite();

  await waitFor(async () => {
    expect(await AsyncStorage.getItem('csg.session.user.account-a')).toBeNull();
  });
});

it('does not clear account B when stale account A cache removal finishes later', async () => {
  await AsyncStorage.setItem('csg.session.user.account-a', '{"id":7}');
  let releaseRemoval = () => {};
  let markRemovalStarted = () => {};
  const removalGate = new Promise<void>((resolve) => { releaseRemoval = resolve; });
  const removalStarted = new Promise<void>((resolve) => { markRemovalStarted = resolve; });
  jest.spyOn(AsyncStorage, 'removeItem').mockImplementationOnce(async () => {
    markRemovalStarted();
    await removalGate;
  });
  mockSession.mockRejectedValueOnce(new ApiError('Offline')).mockResolvedValueOnce({ user: userB });
  const view = render(<SessionProvider><SessionObserver /></SessionProvider>);

  let staleRefresh!: Promise<void>;
  act(() => { staleRefresh = observedSession!.refresh(); });
  await removalStarted;

  mockAuthState.current = { ...mockAuthState.current, subject: 'account-b' };
  view.rerender(<SessionProvider><SessionObserver /></SessionProvider>);
  await act(async () => { await observedSession!.refresh(); });
  expect(observedSession!.user?.id).toBe(userB.id);

  releaseRemoval();
  await act(async () => { await staleRefresh; });
  expect(observedSession!.user?.id).toBe(userB.id);
});
it('sign-out removes the held notification, last account identity and viewer speed', async () => {
  mockAuthState.current.loaded = true;
  mockSession.mockResolvedValue({ user: userA });
  render(<SessionProvider><SessionObserver /></SessionProvider>);
  await waitFor(() => expect(observedSession?.user?.id).toBe(userA.id));
  await AsyncStorage.setItem('csg.notification.destination.v1', 'held');
  await AsyncStorage.setItem('csg.notification.last-user.v1', String(userA.id));
  await AsyncStorage.setItem(`csg:playback-rate:v1:${userA.id}`, '1.75');
  await AsyncStorage.setItem(`csg:playback-rate:v1:${userB.id}`, '0.9');
  await act(async () => { await observedSession!.signOut(); });
  expect(await AsyncStorage.getItem(`csg:playback-rate:v1:${userA.id}`)).toBeNull();
  expect(await AsyncStorage.getItem(`csg:playback-rate:v1:${userB.id}`)).toBe('0.9');
  expect(await AsyncStorage.getItem('csg.notification.destination.v1')).toBeNull();
  expect(await AsyncStorage.getItem('csg.notification.last-user.v1')).toBeNull();
});

it('dismisses notifications again after device unregister completes', async () => {
  mockAuthState.current.loaded = true;
  mockSession.mockResolvedValue({ user: userA });
  const dismiss = jest.mocked(Notifications.dismissAllNotificationsAsync);
  render(<SessionProvider><SessionObserver /></SessionProvider>);
  await waitFor(() => expect(observedSession?.user?.id).toBe(userA.id));
  await AsyncStorage.setItem('csg.push-token', 'push-token');
  const unregister = deferred<void>();
  mockUnregisterDevice.mockReturnValueOnce(unregister.promise);
  const before = dismiss.mock.calls.length;
  let signingOut!: Promise<void>;
  await act(async () => { signingOut = observedSession!.signOut(); });
  await waitFor(() => expect(mockUnregisterDevice).toHaveBeenCalledWith('push-token'));
  expect(dismiss.mock.calls.length).toBe(before + 1);
  await act(async () => { unregister.resolve(); await signingOut; });
  expect(dismiss.mock.calls.length).toBe(before + 2);
});
it('dismisses delivered notifications when Clerk expires the session', async () => {
  mockAuthState.current.loaded = true;
  mockSession.mockResolvedValue({ user: userA });
  const dismiss = jest.mocked(Notifications.dismissAllNotificationsAsync);
  const view = render(<SessionProvider><SessionObserver /></SessionProvider>);
  await waitFor(() => expect(observedSession?.user?.id).toBe(userA.id));
  dismiss.mockClear();
  mockAuthState.current = { ...mockAuthState.current, signedIn: false, subject: null };
  view.rerender(<SessionProvider><SessionObserver /></SessionProvider>);
  await waitFor(() => expect(dismiss).toHaveBeenCalled());
});

test('503 maintenance response keeps cached session, preserves conversation drafts and caches, and does not log the user out', async () => {
  await AsyncStorage.setItem('csg.session.user.account-a', serializeCachedSession(userA, [], 'account-a'));
  activateUserConversationStorage(userA.id);
  await saveConversationDraft(userA.id, 'channel', 1, 'Unsaved message during maintenance');

  const maintenanceMessage = "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes right now.";
  mockAuthState.current.loaded = true;
  mockSession.mockRejectedValue(new ApiError(maintenanceMessage, 503, 'maintenance', undefined, 300, null));
  mockReadSession.mockRejectedValue(new ApiError(maintenanceMessage, 503, 'maintenance', undefined, 300, null));

  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await waitFor(() => expect(observedSession?.loading).toBe(false));
  expect(observedSession?.user?.id).toBe(userA.id);
  expect(observedSession?.accessDenied).toBe(false);
  expect(observedSession?.error).toBe(maintenanceMessage);
  expect(await AsyncStorage.getItem('csg.session.user.account-a')).not.toBeNull();
  expect(await loadConversationDraft(userA.id, 'channel', 1)).toBe('Unsaved message during maintenance');
});

test('falls back to GET /api/v1/session (readSession) on 503 maintenance and passes selected school slug when switching schools', async () => {
  resetMaintenanceStateForTests();
  const maintenanceMessage = "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes right now.";
  mockAuthState.current.loaded = true;
  mockSession.mockRejectedValueOnce(new ApiError(maintenanceMessage, 503, 'maintenance', undefined, 300, null));
  mockReadSession.mockResolvedValueOnce({
    user: userB,
    school: { id: 1, slug: 'csg', name: 'Code School of Guam' },
    schools: [
      { id: 1, slug: 'csg', name: 'Code School of Guam', role: 'student' },
      { id: 2, slug: 'actualize', name: 'Actualize', role: 'student' },
    ],
    enrollments: [],
  });

  render(<SessionProvider><SessionObserver /></SessionProvider>);

  await waitFor(() => expect(observedSession?.loading).toBe(false));
  expect(mockReadSession).toHaveBeenCalledWith(undefined);
  expect(observedSession?.user?.id).toBe(userB.id);
  expect(observedSession?.accessDenied).toBe(false);
  expect(observedSession?.error).toBeNull();

  // School switch during maintenance passes the selected school slug to readSession.
  mockSession.mockRejectedValueOnce(new ApiError(maintenanceMessage, 503, 'maintenance', undefined, 300, null));
  mockReadSession.mockResolvedValueOnce({
    user: userB,
    school: { id: 2, slug: 'actualize', name: 'Actualize' },
    schools: [
      { id: 1, slug: 'csg', name: 'Code School of Guam', role: 'student' },
      { id: 2, slug: 'actualize', name: 'Actualize', role: 'student' },
    ],
    enrollments: [],
  });

  await act(async () => {
    await observedSession!.selectSchool('actualize', { id: 2, name: 'Actualize' });
  });

  expect(mockSession).toHaveBeenLastCalledWith('actualize');
  expect(mockReadSession).toHaveBeenLastCalledWith('actualize');
  expect(observedSession?.school?.slug).toBe('actualize');
  resetMaintenanceStateForTests();
});

test('skips push registration during maintenance and retries on foreground resume once maintenance ends', async () => {
  resetMaintenanceStateForTests();
  let onAppStateChange: ((state: AppStateStatus) => void) | undefined;
  const appStateSpy = jest.spyOn(AppState, 'addEventListener').mockImplementation((_event, listener) => {
    onAppStateChange = listener;
    return { remove: jest.fn() };
  });

  try {
    setMaintenanceState({ active: true, message: 'Maint', endsAt: null, retryAfter: 300 });
    mockAuthState.current.loaded = true;
    mockSession.mockRejectedValueOnce(new ApiError('Maint', 503, 'maintenance', undefined, 300, null));
    mockReadSession.mockResolvedValueOnce({ user: userA, enrollments: [] });
    mockMaintenanceStatus.mockResolvedValueOnce({ active: false, message: null, ends_at: null, retry_after: null });

    render(<SessionProvider><SessionObserver /></SessionProvider>);

    await waitFor(() => expect(observedSession?.user?.id).toBe(userA.id));
    expect(mockedRegisterPushNotifications).not.toHaveBeenCalled();

    await act(async () => {
      onAppStateChange?.('active');
    });

    await waitFor(() => expect(mockMaintenanceStatus).toHaveBeenCalledTimes(1));
    await waitFor(() => expect(mockedRegisterPushNotifications).toHaveBeenCalledTimes(1));
  } finally {
    appStateSpy.mockRestore();
    resetMaintenanceStateForTests();
  }
});

test.each([[5, 30_000], [45, 45_000], [600, 60_000]])(
  'polls once in the foreground after a Retry-After of %ss and stops after maintenance clears',
  async (retryAfter, delay) => {
    resetMaintenanceStateForTests();
    jest.useFakeTimers();
    const appStateListeners: ((state: AppStateStatus) => void)[] = [];
    const appState = jest.spyOn(AppState, 'addEventListener').mockImplementation((_event, listener) => {
      appStateListeners.push(listener);
      return { remove: jest.fn() };
    });
    mockAuthState.current.loaded = true;
    mockSession.mockResolvedValueOnce({ user: userA, enrollments: [] });
    mockMaintenanceStatus
      .mockResolvedValueOnce({ active: true, message: 'Maint', ends_at: null, retry_after: retryAfter })
      .mockResolvedValueOnce({ active: false, message: null, ends_at: null, retry_after: null });

    const view = render(<SessionProvider><SessionObserver /></SessionProvider>);
    try {
      await act(async () => {
        appStateListeners.forEach((listener) => listener('active'));
        await jest.advanceTimersByTimeAsync(0);
      });
      act(() => setMaintenanceState({ active: true, retryAfter }));
      await act(async () => { await jest.advanceTimersByTimeAsync(delay - 1); });
      expect(mockMaintenanceStatus).not.toHaveBeenCalled();

      await act(async () => { await jest.advanceTimersByTimeAsync(1); });
      expect(mockMaintenanceStatus).toHaveBeenCalledTimes(1);
      expect(getMaintenanceState().active).toBe(true);

      await act(async () => { await jest.advanceTimersByTimeAsync(delay * 2); });
      expect(mockMaintenanceStatus).toHaveBeenCalledTimes(2);
      expect(getMaintenanceState().active).toBe(false);
    } finally {
      view.unmount();
      appState.mockRestore();
      resetMaintenanceStateForTests();
      jest.useRealTimers();
    }
  },
);

test('restores deferred push registration on 503 maintenance error in both initial and retry paths, and retries immediately when maintenance already cleared', async () => {
  resetMaintenanceStateForTests();
  mockAuthState.current.loaded = true;
  mockSession.mockResolvedValueOnce({ user: userA, enrollments: [] });
  mockedRegisterPushNotifications
    // Initial registration hits 503 while maintenance turns active.
    .mockImplementationOnce(async () => {
      setMaintenanceState({ active: true, message: 'Maint 1', endsAt: null, retryAfter: 300 });
      throw new ApiError('Maint 1', 503, 'maintenance', undefined, 300, null);
    })
    // First deferred retry hits another 503 while maintenance is already cleared (race).
    .mockImplementationOnce(async () => {
      throw new ApiError('Maint 2', 503, 'maintenance', undefined, 300, null);
    })
    // Immediate retry succeeds.
    .mockResolvedValueOnce('ExponentPushToken[ok]');

  try {
    render(<SessionProvider><SessionObserver /></SessionProvider>);

    await waitFor(() => expect(observedSession?.user?.id).toBe(userA.id));
    await waitFor(() => expect(mockedRegisterPushNotifications).toHaveBeenCalledTimes(1));
    expect(getMaintenanceState().active).toBe(true);

    // Clearing maintenance triggers retry #1 (which throws 503 while maintenance is inactive),
    // which restores the pending flag and retries immediately once (#2).
    await act(async () => {
      clearMaintenanceState();
    });

    await waitFor(() => expect(mockedRegisterPushNotifications).toHaveBeenCalledTimes(3));
  } finally {
    resetMaintenanceStateForTests();
  }
});

test('does not clear maintenance or retry push registration from a stale inactive status response after a newer active observation', async () => {
  resetMaintenanceStateForTests();
  const appStateListeners: ((state: AppStateStatus) => void)[] = [];
  const appStateSpy = jest.spyOn(AppState, 'addEventListener').mockImplementation((_event, listener) => {
    appStateListeners.push(listener);
    return { remove: jest.fn() };
  });

  let resolveStatus!: (value: { active: boolean; message: string | null; ends_at: string | null; retry_after: number | null }) => void;

  try {
    setMaintenanceState({ active: true, message: 'Maint initial', endsAt: null, retryAfter: 300 });
    mockAuthState.current.loaded = true;
    mockSession.mockRejectedValueOnce(new ApiError('Maint initial', 503, 'maintenance', undefined, 300, null));
    mockReadSession.mockResolvedValueOnce({ user: userA, enrollments: [] });
    mockMaintenanceStatus.mockImplementationOnce(
      () => new Promise((resolve) => { resolveStatus = resolve; }),
    );

    render(<SessionProvider><SessionObserver /></SessionProvider>);
    await waitFor(() => expect(observedSession?.user?.id).toBe(userA.id));
    expect(mockedRegisterPushNotifications).not.toHaveBeenCalled();

    // Foreground triggers maintenanceStatus() poll.
    await act(async () => {
      appStateListeners.forEach((listener) => listener('active'));
    });
    await waitFor(() => expect(mockMaintenanceStatus).toHaveBeenCalledTimes(1));

    // While the poll is in flight, a newer active observation arrives.
    act(() => {
      setMaintenanceState({ active: true, message: 'Maint extended', endsAt: '2026-12-02T23:30:00Z', retryAfter: 600 });
    });

    // Stale poll resolves inactive: must NOT clear maintenance or retry push registration.
    await act(async () => {
      resolveStatus({ active: false, message: null, ends_at: null, retry_after: null });
    });

    expect(getMaintenanceState().active).toBe(true);
    expect(getMaintenanceState().message).toBe('Maint extended');
    expect(mockedRegisterPushNotifications).not.toHaveBeenCalled();
  } finally {
    appStateSpy.mockRestore();
    resetMaintenanceStateForTests();
  }
});
