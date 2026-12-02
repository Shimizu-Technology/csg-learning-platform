import AsyncStorage from '@react-native-async-storage/async-storage';
import { useQuery } from '@tanstack/react-query';
import { act, fireEvent, render, waitFor } from '@testing-library/react-native';
import { useEffect } from 'react';
import { Alert, Text, View } from 'react-native';

const mockAuthState = {
  current: {
    loaded: true,
    signedIn: true,
    subject: 'account-multi' as string | null,
    demo: false,
    getToken: async () => 'jwt-token',
    signOut: jest.fn().mockResolvedValue(undefined),
  },
};

let mockCurrentSchoolSlug: string | null = null;
const mockSetSchoolSlug = jest.fn((slug: string | null) => { mockCurrentSchoolSlug = slug; });
const mockSession = jest.fn();
const mockAcceptObserverAcknowledgement = jest.fn();
const mockStack = jest.fn();
let mockPathname = '/';
const mockMySchools = jest.fn();
const mockSchools = jest.fn();
const mockDashboard = jest.fn();
const mockAccessibleCohorts = jest.fn().mockResolvedValue({ cohorts: [] });
const mockWorkspaces = jest.fn().mockResolvedValue({ workspaces: [] });
const mockUnregisterDevice = jest.fn().mockResolvedValue(undefined);
const mockClearZips = jest.fn().mockResolvedValue(undefined);

jest.mock('expo-notifications', () => ({
  dismissAllNotificationsAsync: jest.fn().mockResolvedValue(undefined),
  clearLastNotificationResponseAsync: jest.fn().mockResolvedValue(undefined),
}));
jest.mock('expo-router', () => ({
  Redirect: () => null,
  Stack: Object.assign(() => { mockStack(); return null; }, { Screen: () => null }),
  useRouter: () => ({}),
  usePathname: () => mockPathname,
  useGlobalSearchParams: () => ({}),
}));
jest.mock('expo-system-ui', () => ({ setBackgroundColorAsync: jest.fn().mockResolvedValue(undefined) }));
jest.mock('react-native-safe-area-context', () => {
  const { View } = jest.requireActual('react-native');
  return {
    SafeAreaView: View,
    SafeAreaProvider: View,
    useSafeAreaInsets: () => ({ top: 0, right: 0, bottom: 0, left: 0 }),
  };
});
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => (name === '__esModule' ? false : () => null) }));
jest.mock('../auth-provider', () => ({ useCsgAuth: () => mockAuthState.current }));
jest.mock('@/lib/push-notifications', () => ({
  PUSH_TOKEN_KEY: 'csg.push-token',
  registerPushNotifications: jest.fn().mockResolvedValue(null),
}));
jest.mock('@react-native-async-storage/async-storage', () => jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'));

const mockSqliteRows = new Map<string, string>();
jest.mock('expo-sqlite', () => ({
  openDatabaseAsync: jest.fn(async () => ({
    execAsync: jest.fn().mockResolvedValue(undefined),
    getFirstAsync: jest.fn(async (_sql: string, key: string) => {
      const payload = mockSqliteRows.get(key);
      return payload !== undefined ? { payload } : null;
    }),
    runAsync: jest.fn(async (sql: string, ...args: unknown[]) => {
      if (sql.startsWith('INSERT OR REPLACE')) {
        mockSqliteRows.set(String(args[0]), String(args[1]));
      } else if (sql.includes('LIKE ?')) {
        const legacyKey = String(args[0]);
        const [prefix, suffix] = String(args[1]).split('%');
        mockSqliteRows.delete(legacyKey);
        for (const key of Array.from(mockSqliteRows.keys())) {
          if (key.startsWith(prefix) && key.endsWith(suffix)) mockSqliteRows.delete(key);
        }
      } else if (sql.startsWith('DELETE')) {
        mockSqliteRows.delete(String(args[0]));
      }
    }),
  })),
}));

jest.mock('@/lib/api', () => ({
  ...jest.requireActual('@/lib/api'),
  CsgApi: jest.fn().mockImplementation(() => ({
    session: (...args: unknown[]) => mockSession(...args),
    acceptObserverAcknowledgement: (...args: unknown[]) => mockAcceptObserverAcknowledgement(...args),
    mySchools: (...args: unknown[]) => mockMySchools(...args),
    schools: (...args: unknown[]) => mockSchools(...args),
    dashboard: (...args: unknown[]) => mockDashboard(...args),
    accessibleCohorts: () => mockAccessibleCohorts(),
    workspaces: () => mockWorkspaces(),
    setCohortContextReadOnly: jest.fn(),
    unregisterDevice: (...args: unknown[]) => mockUnregisterDevice(...args),
    clearCohortFilesZips: (...args: unknown[]) => mockClearZips(...args),
    setSchoolSlug: (slug: string | null) => mockSetSchoolSlug(slug),
    getSchoolSlug: () => mockCurrentSchoolSlug,
  })),
}));

// eslint-disable-next-line import/first
import AppLayout from '@/app/(app)/_layout';
// eslint-disable-next-line import/first
import { SchoolPicker } from '@/components/school-picker';
// eslint-disable-next-line import/first
import { ApiError } from '@/lib/api';
// eslint-disable-next-line import/first
import { clearSchoolInvitation, holdSchoolInvitation, loadSchoolInvitation } from '@/lib/school-invitation';
// eslint-disable-next-line import/first
import { brand } from '@/lib/brand';
// eslint-disable-next-line import/first
import {
  clearConversationDraftAfterSend,
  legacyConversationDraftKey,
  loadConversationDraft,
  loadConversationDrafts,
} from '@/lib/conversation-storage';
// eslint-disable-next-line import/first
import { contentVideoCleanupKey, queueContentVideoCleanup } from '@/lib/content-video-cleanup';
// eslint-disable-next-line import/first
import { learningCacheKey } from '@/lib/learning-cache';
// eslint-disable-next-line import/first
import { learningKeys } from '@/lib/learning';
// eslint-disable-next-line import/first
import { resetSchoolBrand } from '@/lib/school-brand';
// eslint-disable-next-line import/first
import {
  activeSchoolStorageKey,
  COMMUNITY_POLICY_NOT_CONFIGURED_CODE,
  getActiveSchoolScope,
  legacyFallbackSettledStorageKey,
  resetActiveSchoolScope,
  SCHOOL_ACCESS_REJECTED_MESSAGE,
  SCHOOL_ACCESS_REQUIRED_CODE,
  SCHOOL_ACTION_UNAVAILABLE_CODE,
  SCHOOL_ACTION_UNAVAILABLE_MESSAGE,
  SCHOOL_SELECTION_REQUIRED_CODE,
} from '@/lib/school-context';
// eslint-disable-next-line import/first
import {
  clearRecentSearches,
  legacyRecentSearchesKey,
  loadRecentSearches,
  recentSearchesKey,
  resetRecentSearchesMemoryCache,
  saveRecentSearches,
} from '@/lib/search-history';
// eslint-disable-next-line import/first
import { saveGradingDraft, loadGradingDraft, saveSubmissionDraft, loadSubmissionDraft } from '@/lib/submission-storage';
// eslint-disable-next-line import/first
import { ServerStateProvider } from '../server-state-provider';
// eslint-disable-next-line import/first
import { SessionProvider, useSession } from '../session-provider';
// eslint-disable-next-line import/first
import { ThemeProvider, useTheme } from '../theme-provider';
// eslint-disable-next-line import/first
import { CohortProvider } from '../cohort-provider';
// eslint-disable-next-line import/first
import { WorkspaceProvider } from '../workspace-provider';

const user = {
  id: 7,
  full_name: 'Leon Student',
  email: 'leon@example.com',
  role: 'student',
  avatar_url: null,
  is_admin: false,
  is_staff: false,
  clerk_id: 'account-multi',
  first_name: 'Leon',
  last_name: 'Student',
  github_username: null,
};

const csgBrandPayload = {
  source: 'deployment' as const,
  school_id: 1,
  slug: 'csg',
  name: 'Code School of Guam',
  product_name: 'CSG Learn',
  abbreviation: 'CSG',
  short_name: 'Code School',
  support_email: 'codeschoolofguam@gmail.com',
  logo_url: null,
  accent_color: null,
  action_color: null,
  time_zone: 'Pacific/Guam',
  time_zone_label: 'ChST',
  platform_name: 'Hafa Class',
  platform_byline: 'Hafa Class by Shimizu Technology',
};

const actualizeBrandPayload = {
  source: 'school' as const,
  school_id: 2,
  slug: 'actualize',
  name: 'Actualize',
  product_name: 'Actualize',
  abbreviation: 'Actualize',
  short_name: 'Actualize',
  support_email: 'support@actualize.edu',
  logo_url: 'https://cdn.actualize.edu/logo.png',
  accent_color: '#0f766e',
  action_color: '#0c5c56',
  time_zone: 'America/Chicago',
  time_zone_label: 'CST',
  platform_name: 'Hafa Class',
  platform_byline: 'Hafa Class by Shimizu Technology',
};

const csgSessionResponse = {
  user,
  enrollments: [],
  school: {
    id: 1,
    slug: 'csg',
    name: 'Code School of Guam',
    product_name: 'CSG Learn',
    support_email: 'codeschoolofguam@gmail.com',
    site_url: 'https://codeschoolofguam.com/',
    time_zone: 'Pacific/Guam',
    time_zone_label: 'ChST',
    features: {},
    public_catalog_mode: 'automatic',
    brand: csgBrandPayload,
  },
};

const actualizeSessionResponse = {
  user,
  enrollments: [],
  school: {
    id: 2,
    slug: 'actualize',
    name: 'Actualize',
    product_name: 'Actualize',
    support_email: 'support@actualize.edu',
    site_url: 'https://actualize.edu/',
    time_zone: 'America/Chicago',
    time_zone_label: 'CST',
    features: {},
    public_catalog_mode: 'hidden',
    brand: actualizeBrandPayload,
  },
};

let observedSession: ReturnType<typeof useSession> | null = null;

function SessionInviteProbe() {
  const session = useSession();
  useEffect(() => { observedSession = session; }, [session]);
  return <Text>{session.error ?? session.school?.slug}</Text>;
}

function DashboardProbe() {
  const session = useSession();
  const theme = useTheme();
  useEffect(() => { observedSession = session; }, [session]);

  const dashboard = useQuery({
    queryKey: learningKeys.dashboard(session.user?.id || 0, 1, session.schoolScope),
    queryFn: () => session.api.dashboard(undefined, 1),
    enabled: Boolean(session.user),
  });

  if (session.schoolSelectionRequired) {
    return (
      <SchoolPicker
        schools={session.availableSchools}
        error={session.error}
        onSelect={(choice) => void session.selectSchool(choice.slug, { id: choice.id, name: choice.name, shortName: choice.shortName })}
        onSignOut={() => void session.signOut()}
      />
    );
  }

  if (session.schoolActionUnavailable) {
    return <Text testID="school-unavailable">{session.error}</Text>;
  }

  const courseName = (dashboard.data as { dashboard?: { course?: string } } | undefined)?.dashboard?.course ?? 'loading-course';
  return (
    <View>
      <Text testID="school-scope">{session.schoolScope}</Text>
      <Text testID="brand-name">{brand.schoolName}</Text>
      <Text testID="accent">{theme.colors.action.primary}</Text>
      <Text testID="course-name">{courseName}</Text>
    </View>
  );
}

beforeEach(async () => {
  await clearSchoolInvitation();
  mockCurrentSchoolSlug = null;
  mockPathname = '/';
  observedSession = null;
  mockSqliteRows.clear();
  resetActiveSchoolScope();
  resetSchoolBrand();
  resetRecentSearchesMemoryCache();
  await AsyncStorage.clear();
  mockAuthState.current = {
    loaded: true,
    signedIn: true,
    subject: 'account-multi',
    demo: false,
    getToken: async () => 'jwt-token',
    signOut: jest.fn().mockResolvedValue(undefined),
  };
  mockSetSchoolSlug.mockClear();
  mockSession.mockReset();
  mockAcceptObserverAcknowledgement.mockReset();
  mockStack.mockClear();
  mockMySchools.mockReset();
  mockSchools.mockReset();
  mockDashboard.mockReset();
  mockAccessibleCohorts.mockClear();
  mockWorkspaces.mockClear();
  mockUnregisterDevice.mockClear();
  mockClearZips.mockClear();
});

describe('multi-school session lifecycle, picker retry, and cache isolation', () => {
  it('keeps a native observer deep link gated and refreshes a changed version before accepting', async () => {
    mockPathname = '/observer/lessons/71';
    let acknowledgement = { version: 'fixture-1', statements: ['Fixture acknowledgement.'], accepted: false, accepted_at: null as string | null };
    mockSession.mockImplementation(async () => ({
      ...actualizeSessionResponse,
      user: { ...user, role: 'observer', community_policy: null, observer_acknowledgement: acknowledgement },
    }));
    mockAcceptObserverAcknowledgement
      .mockImplementationOnce(async () => {
        acknowledgement = { ...acknowledgement, version: 'fixture-2', statements: ['Updated fixture acknowledgement.'] };
        throw new ApiError('Accept the current version', 422, 'observer_acknowledgement_version_mismatch');
      })
      .mockImplementationOnce(async () => {
        acknowledgement = { ...acknowledgement, accepted: true, accepted_at: '2026-12-03T01:00:00Z' };
        return { observer_acknowledgement: acknowledgement };
      });
    const screen = render(
      <ThemeProvider><SessionProvider><CohortProvider><WorkspaceProvider><AppLayout /></WorkspaceProvider></CohortProvider></SessionProvider></ThemeProvider>,
    );
    expect(await screen.findByRole('header', { name: 'Student records access' })).toBeTruthy();
    expect(screen.getByText('Fixture acknowledgement.')).toBeTruthy();
    expect(mockStack).not.toHaveBeenCalled();
    fireEvent.press(screen.getByRole('button', { name: 'Agree and continue' }));
    expect(await screen.findByText('Updated fixture acknowledgement.')).toBeTruthy();
    expect(mockAcceptObserverAcknowledgement).toHaveBeenNthCalledWith(1, 'fixture-1');
    expect(mockStack).not.toHaveBeenCalled();

    fireEvent.press(screen.getByRole('button', { name: 'Agree and continue' }));
    await waitFor(() => expect(mockStack).toHaveBeenCalled());
    expect(mockAcceptObserverAcknowledgement).toHaveBeenNthCalledWith(2, 'fixture-2');
    expect(screen.queryByRole('header', { name: 'Student records access' })).toBeNull();
    expect(mockAccessibleCohorts).not.toHaveBeenCalled();
    expect(mockWorkspaces).not.toHaveBeenCalled();
  });

  it('redeems the held link through sign-in and replaces the remembered school', async () => {
    mockAuthState.current = { ...mockAuthState.current, signedIn: false, subject: null };
    await AsyncStorage.setItem(activeSchoolStorageKey('account-multi'), JSON.stringify({ id: 1, slug: 'csg', explicit: true }));
    mockSession.mockResolvedValue(actualizeSessionResponse);
    const tree = () => <SessionProvider><SessionInviteProbe /></SessionProvider>;
    const screen = render(tree());
    act(() => { holdSchoolInvitation('csglearn://school-invitation?school=actualize&invite=synthetic'); });
    expect(mockSession).not.toHaveBeenCalled();

    mockAuthState.current = { ...mockAuthState.current, signedIn: true, subject: 'account-multi' };
    screen.rerender(tree());
    await waitFor(() => expect(screen.getByText('actualize')).toBeTruthy());
    expect(mockSession).toHaveBeenCalledWith('actualize', 'synthetic');
    expect(await loadSchoolInvitation()).toBeNull();
    expect(mockCurrentSchoolSlug).toBe('actualize');
  });

  it('uses one redemption when a warm link and a session refresh overlap', async () => {
    let completeRedemption!: (value: typeof actualizeSessionResponse) => void;
    const redemption = new Promise<typeof actualizeSessionResponse>((resolve) => { completeRedemption = resolve; });
    mockSession.mockResolvedValueOnce(csgSessionResponse).mockReturnValueOnce(redemption);
    const screen = render(<SessionProvider><SessionInviteProbe /></SessionProvider>);
    await waitFor(() => expect(screen.getByText('csg')).toBeTruthy());

    let refresh!: Promise<void>;
    act(() => {
      holdSchoolInvitation('/school-invitation?school=actualize&invite=warm');
      refresh = observedSession!.refresh();
    });
    expect(mockSession).toHaveBeenCalledTimes(2);
    expect(mockSession).toHaveBeenLastCalledWith('actualize', 'warm');
    await act(async () => {
      completeRedemption(actualizeSessionResponse);
      await refresh;
    });
    expect(screen.getByText('actualize')).toBeTruthy();
    expect(await loadSchoolInvitation()).toBeNull();
  });

  it('warns about a stale link, continues to the existing account, and preserves drafts', async () => {
    const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => undefined);
    mockSession.mockResolvedValueOnce(csgSessionResponse)
      .mockRejectedValueOnce(new ApiError('This invitation has expired.', 403, 'school_invite_invalid'))
      .mockResolvedValueOnce(csgSessionResponse);
    const screen = render(<SessionProvider><SessionInviteProbe /></SessionProvider>);
    await waitFor(() => expect(observedSession?.user?.id).toBe(7));
    await saveSubmissionDraft(7, 55, 'Keep my submission draft', null, null, 4, 'csg');

    await act(async () => { holdSchoolInvitation('/school-invitation?school=actualize&invite=expired'); });
    await waitFor(() => expect(mockSession).toHaveBeenCalledTimes(3));
    expect(alert).toHaveBeenCalledWith('This invite link has expired or was already used');
    expect(observedSession?.accessDenied).toBe(false);
    expect(await loadSchoolInvitation()).toBeNull();
    expect(mockSession).toHaveBeenLastCalledWith();
    expect(screen.getByText('csg')).toBeTruthy();
    expect((await loadSubmissionDraft(7, 55, 4, 'csg'))?.text).toBe('Keep my submission draft');
    expect(mockClearZips).not.toHaveBeenCalled();
    alert.mockRestore();
  });

  it('clears a pending grant before explicit native sign-out', async () => {
    mockSession.mockResolvedValueOnce(csgSessionResponse);
    let rejectRedemption!: (error: Error) => void;
    mockSession.mockImplementationOnce(() => new Promise((_resolve, reject) => { rejectRedemption = reject; }));
    mockAuthState.current.signOut.mockImplementation(async () => {
      expect(await loadSchoolInvitation()).toBeNull();
    });
    render(<SessionProvider><SessionInviteProbe /></SessionProvider>);
    await waitFor(() => expect(observedSession?.user?.id).toBe(7));
    act(() => { holdSchoolInvitation('/sign-in?school=actualize&invite=pending'); });
    await act(async () => {
      await observedSession!.signOut();
      rejectRedemption(new ApiError('Connection interrupted'));
    });
    expect(mockAuthState.current.signOut).toHaveBeenCalledTimes(1);
  });

  it('handles school_selection_required by showing the school picker, setting X-School-Slug, and retrying', async () => {
    mockSession
      .mockRejectedValueOnce(new ApiError('Select a school to continue', 403, SCHOOL_SELECTION_REQUIRED_CODE, [
        { id: 1, slug: 'csg', name: 'Code School of Guam' },
        { id: 2, slug: 'actualize', name: 'Actualize', accent_color: '#0f766e' },
      ]))
      .mockImplementationOnce(async () => {
        expect(mockCurrentSchoolSlug).toBe('actualize');
        return actualizeSessionResponse;
      });
    mockDashboard.mockResolvedValue({ dashboard: { course: 'Actualize Web Dev' } });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(screen.getByTestId('school-picker')).toBeTruthy());
    expect(screen.getByText('Select a school to continue')).toBeTruthy();
    expect(brand.source).toBe('deployment');
    expect(brand.schoolName).toBe('Code School of Guam');

    fireEvent.press(screen.getByTestId('school-option-actualize'));

    await waitFor(() => expect(screen.getByTestId('school-scope').props.children).toBe('actualize'));
    await waitFor(() => expect(screen.getByTestId('course-name').props.children).toBe('Actualize Web Dev'));
    expect(screen.getByTestId('brand-name').props.children).toBe('Actualize');
    expect(screen.getByTestId('accent').props.children).not.toBe('#9c292b');
    expect(mockCurrentSchoolSlug).toBe('actualize');
    await waitFor(async () => {
      const stored = JSON.parse((await AsyncStorage.getItem(activeSchoolStorageKey('account-multi')))!);
      expect(stored).toMatchObject({ id: 2, slug: 'actualize', explicit: true });
    });
  });

  it('refreshes each activity badge when the initial picker opens', async () => {
    const schools = [
      { id: 1, slug: 'csg', name: 'Code School of Guam' },
      { id: 2, slug: 'actualize', name: 'Actualize' },
    ];
    mockSession.mockRejectedValue(new ApiError('Select a school to continue', 403, SCHOOL_SELECTION_REQUIRED_CODE, schools));
    mockMySchools.mockResolvedValue({ schools: [
      { ...schools[0], unread_notification_count: 1, unread_dm_count: 1 },
      { ...schools[1], unread_notification_count: 3, unread_dm_count: 4 },
    ] });
    const screen = render(<ThemeProvider><SessionProvider><AppLayout /></SessionProvider></ThemeProvider>);

    expect(await screen.findByLabelText('Continue to Code School of Guam, 2 unread')).toBeTruthy();
    expect(screen.getByLabelText('Continue to Actualize, 7 unread')).toBeTruthy();
    expect(mockMySchools).toHaveBeenCalled();
  });

  it('keeps failed switches transactional when a new Clerk subject resolves to the same user ID', async () => {
    mockSession.mockResolvedValue(csgSessionResponse);
    mockDashboard.mockResolvedValue({ dashboard: { course: 'CSG Foundations' } });
    const app = () => (
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>
    );
    const screen = render(app());
    await waitFor(() => expect(observedSession?.user?.id).toBe(csgSessionResponse.user.id));

    mockAuthState.current = { ...mockAuthState.current, subject: 'new-clerk-identity' };
    screen.rerender(app());
    await waitFor(() => expect(mockSession).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(observedSession?.user?.id).toBe(csgSessionResponse.user.id));

    const denied = new ApiError('School access required', 403, 'school_access_required');
    mockSession.mockRejectedValueOnce(denied);
    await act(async () => {
      await expect(observedSession!.selectSchool('actualize')).rejects.toBe(denied);
    });
    expect(mockSession).toHaveBeenLastCalledWith('actualize');
    expect(observedSession?.user?.id).toBe(csgSessionResponse.user.id);
    expect(mockCurrentSchoolSlug).toBeNull();
  });

  it('never renders school A data during or after a switch to school B', async () => {
    let resolveActualizeDashboard!: (value: { dashboard: { course: string } }) => void;
    const pendingActualizeDashboard = new Promise<{ dashboard: { course: string } }>((resolve) => {
      resolveActualizeDashboard = resolve;
    });

    mockSession
      .mockResolvedValueOnce(csgSessionResponse)
      .mockResolvedValue(actualizeSessionResponse);
    mockDashboard
      .mockResolvedValueOnce({ dashboard: { course: 'CSG Foundations' } })
      .mockReturnValueOnce(pendingActualizeDashboard);

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(screen.getByTestId('course-name').props.children).toBe('CSG Foundations'));
    // CSG-only session sends no X-School-Slug header.
    expect(mockCurrentSchoolSlug).toBeNull();
    expect(brand.source).toBe('deployment');

    const denied = new ApiError('School access required', 403, 'school_access_required');
    mockSession.mockRejectedValueOnce(denied);
    await act(async () => {
      await expect(observedSession!.selectSchool('actualize')).rejects.toBe(denied);
    });
    expect(mockSession).toHaveBeenLastCalledWith('actualize');
    expect(mockCurrentSchoolSlug).toBeNull();
    expect(screen.getByTestId('course-name').props.children).toBe('CSG Foundations');

    // Switch to Actualize; while Actualize's dashboard is still loading, CSG data must NEVER appear.
    await act(async () => {
      await observedSession!.selectSchool('actualize', { id: 2, name: 'Actualize' });
    });

    expect(screen.getByTestId('school-scope').props.children).toBe('actualize');
    expect(screen.getByTestId('course-name').props.children).toBe('loading-course');
    expect(screen.queryByText('CSG Foundations')).toBeNull();
    expect(mockCurrentSchoolSlug).toBe('actualize');

    await act(async () => {
      resolveActualizeDashboard({ dashboard: { course: 'Actualize Bootcamp' } });
    });
    await waitFor(() => expect(screen.getByTestId('course-name').props.children).toBe('Actualize Bootcamp'));
    expect(screen.queryByText('CSG Foundations')).toBeNull();
  });

  it('surfaces school_action_unavailable clearly without wiping local drafts or triggering accessDenied', async () => {
    mockSession
      .mockResolvedValueOnce(csgSessionResponse)
      .mockRejectedValueOnce(new ApiError(SCHOOL_ACTION_UNAVAILABLE_MESSAGE, 403, SCHOOL_ACTION_UNAVAILABLE_CODE));
    mockDashboard.mockResolvedValue({ dashboard: { course: 'CSG Foundations' } });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(observedSession?.user?.id).toBe(7));
    await saveGradingDraft(7, 55, { grade: 'A', feedback: 'Keep my draft', criterion_results: {}, base_submission_updated_at: null }, 'csg');

    await act(async () => { await observedSession!.refresh(); });

    await waitFor(() => expect(screen.getByTestId('school-unavailable').props.children).toBe(SCHOOL_ACTION_UNAVAILABLE_MESSAGE));
    expect(observedSession?.accessDenied).toBe(false);
    expect((await loadGradingDraft(7, 55, 'csg'))?.feedback).toBe('Keep my draft');
  });

  it.each([
    [COMMUNITY_POLICY_NOT_CONFIGURED_CODE, 'Community policy is not configured for this school'],
    [SCHOOL_ACTION_UNAVAILABLE_CODE, SCHOOL_ACTION_UNAVAILABLE_MESSAGE],
  ])('offers retry and school switching for %s', async (code, message) => {
    await AsyncStorage.setItem(activeSchoolStorageKey('account-multi'), JSON.stringify({ id: 2, slug: 'actualize', explicit: true }));
    const blockedSession = async () => {
      expect(mockCurrentSchoolSlug).toBe('actualize');
      throw new ApiError(message, 403, code);
    };
    mockSession
      .mockImplementationOnce(blockedSession)
      .mockImplementationOnce(blockedSession)
      .mockImplementationOnce(async () => {
        expect(mockCurrentSchoolSlug).toBe('csg');
        return csgSessionResponse;
      });
    mockMySchools.mockResolvedValue({ schools: [{ id: 1, slug: 'csg', name: 'Code School of Guam' }] });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <AppLayout />
        </SessionProvider>
      </ThemeProvider>,
    );

    expect(await screen.findByText(message)).toBeTruthy();
    fireEvent.press(screen.getByText('Try again'));
    await waitFor(() => expect(mockSession).toHaveBeenCalledTimes(2));
    expect(await screen.findByText(message)).toBeTruthy();

    fireEvent.press(screen.getByText('Switch school'));
    expect(await screen.findByTestId('school-picker')).toBeTruthy();
    expect(mockSession).toHaveBeenCalledTimes(2);

    fireEvent.press(screen.getByTestId('school-option-csg'));
    await waitFor(() => expect(screen.queryByTestId('school-picker')).toBeNull());
    await waitFor(() => expect(mockSession).toHaveBeenCalledTimes(3));
    expect(mockCurrentSchoolSlug).toBe('csg');
  });

  it('recovers automatically when a stored school selector is revoked (403 school_access_required)', async () => {
    await AsyncStorage.setItem(activeSchoolStorageKey('account-multi'), JSON.stringify({ id: 2, slug: 'actualize', explicit: true }));
    mockSession
      .mockRejectedValueOnce(new ApiError('School access required', 403, SCHOOL_ACCESS_REQUIRED_CODE))
      .mockImplementationOnce(async () => {
        expect(mockCurrentSchoolSlug).toBeNull();
        return csgSessionResponse;
      });
    mockDashboard.mockResolvedValue({ dashboard: { course: 'CSG Only Now' } });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(screen.getByTestId('course-name').props.children).toBe('CSG Only Now'));
    expect(screen.getByTestId('school-scope').props.children).toBe('csg');
    expect(mockCurrentSchoolSlug).toBeNull();
  });

  it('clears school context, brand, header, and persisted school state on sign-out and account switch', async () => {
    mockSession.mockResolvedValueOnce(actualizeSessionResponse);
    mockDashboard.mockResolvedValue({ dashboard: { course: 'Actualize Course' } });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(screen.getByTestId('brand-name').props.children).toBe('Actualize'));
    expect(mockCurrentSchoolSlug).toBe('actualize');
    expect(getActiveSchoolScope()).toBe('actualize');
    await saveGradingDraft(7, 91, { grade: 'A', feedback: 'Actualize draft', criterion_results: {}, base_submission_updated_at: null }, 'actualize');

    // Account switch immediately clears school context, header, and brand before the next account loads.
    mockAuthState.current = { ...mockAuthState.current, subject: 'account-other' };
    mockSession.mockImplementation(async () => {
      if (mockAuthState.current.subject === 'account-other') {
        return new Promise(() => undefined);
      }
      return actualizeSessionResponse;
    });
    screen.rerender(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    expect(mockCurrentSchoolSlug).toBeNull();
    expect(getActiveSchoolScope()).toBe('csg');
    expect(brand.source).toBe('deployment');
    expect(brand.schoolName).toBe('Code School of Guam');

    // Switch back to account-multi, reload Actualize, and sign out.
    mockAuthState.current = { ...mockAuthState.current, subject: 'account-multi' };
    screen.rerender(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );
    await waitFor(() => expect(observedSession?.schoolScope).toBe('actualize'));

    await act(async () => { await observedSession!.signOut(); });
    expect(mockCurrentSchoolSlug).toBeNull();
    expect(getActiveSchoolScope()).toBe('csg');
    expect(brand.source).toBe('deployment');
    expect(await AsyncStorage.getItem(activeSchoolStorageKey('account-multi'))).toBeNull();
    expect(await loadGradingDraft(7, 91, 'actualize')).toBeNull();
    screen.unmount();
  });

  it('keeps the persisted offline SQLite cache intact when UserServerState unmounts (user -> null)', async () => {
    mockSession.mockResolvedValue(csgSessionResponse);
    mockDashboard.mockResolvedValue({ dashboard: { course: 'Offline Persist Probe' } });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    const cacheKey = learningCacheKey(7, 'csg');
    expect(cacheKey).toBe('learning-v1:user:7');

    await waitFor(() => expect(screen.getByTestId('course-name').props.children).toBe('Offline Persist Probe'));
    await waitFor(() => {
      const raw = mockSqliteRows.get(cacheKey);
      expect(raw).toBeDefined();
      const parsed = JSON.parse(raw!) as { clientState: { queries: unknown[] } };
      expect(parsed.clientState.queries).toHaveLength(1);
    });

    // Unmount UserServerState by transitioning auth to signed-out (user -> null),
    // mimicking account switch / background unmount without calling clearLearningCache.
    mockAuthState.current = { ...mockAuthState.current, signedIn: false };
    screen.rerender(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
    });

    // The persisted SQLite row must still retain the 1 offline query (never overwritten with []).
    const afterRaw = mockSqliteRows.get(cacheKey);
    expect(afterRaw).toBeDefined();
    const afterParsed = JSON.parse(afterRaw!) as { clientState: { queries: { state: { data: unknown } }[] } };
    expect(afterParsed.clientState.queries).toHaveLength(1);
    expect(afterParsed.clientState.queries[0].state.data).toEqual({ dashboard: { course: 'Offline Persist Probe' } });
    screen.unmount();
  });

  it('matches today’s CSG sign-out behavior by preserving recent searches and queued lesson-video cleanup records', async () => {
    mockSession.mockResolvedValueOnce(csgSessionResponse);
    mockDashboard.mockResolvedValue({ dashboard: { course: 'CSG Foundations' } });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(observedSession?.user?.id).toBe(7));
    await saveGradingDraft(7, 91, { grade: 'A', feedback: 'CSG draft', criterion_results: {}, base_submission_updated_at: null }, 'csg');
    await saveGradingDraft(7, 91, { grade: 'B', feedback: 'Actualize draft', criterion_results: {}, base_submission_updated_at: null }, 'actualize');
    await saveRecentSearches(7, ['ruby loops'], 'csg');
    await queueContentVideoCleanup(7, 'content_videos/orphaned-upload.mp4', 'csg');

    await act(async () => { await observedSession!.signOut(); });

    // Grading drafts across both CSG and non-CSG are cleared.
    expect(await loadGradingDraft(7, 91, 'csg')).toBeNull();
    expect(await loadGradingDraft(7, 91, 'actualize')).toBeNull();
    // Recent searches and orphaned lesson-video cleanup queue stay intact as before.
    expect(await AsyncStorage.getItem(recentSearchesKey(7, 'csg'))).toBe(JSON.stringify(['ruby loops']));
    expect(await AsyncStorage.getItem(contentVideoCleanupKey(7, 'csg'))).toBe(JSON.stringify(['content_videos/orphaned-upload.mp4']));
    screen.unmount();
  });

  it('shows a clear picker hint when a chosen school slug returns 403 school_access_required', async () => {
    mockSession
      .mockRejectedValueOnce(new ApiError('Select a school to continue', 403, SCHOOL_SELECTION_REQUIRED_CODE))
      .mockRejectedValueOnce(new ApiError('School access required', 403, SCHOOL_ACCESS_REQUIRED_CODE))
      .mockRejectedValueOnce(new ApiError('Select a school to continue', 403, SCHOOL_SELECTION_REQUIRED_CODE));

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(screen.getByTestId('school-slug-input')).toBeTruthy());
    expect(screen.queryByText('Select a school to continue')).toBeNull();
    fireEvent.changeText(screen.getByTestId('school-slug-input'), 'wrong-school');
    fireEvent.press(screen.getByTestId('school-slug-submit'));

    await waitFor(() => expect(screen.getByText(SCHOOL_ACCESS_REJECTED_MESSAGE)).toBeTruthy());
    screen.unmount();
  });

  it('lists returned schools with manual code fallback, falls back to my_schools, and partitions SQLite cache across switches', async () => {
    const csgOption = { id: 1, slug: 'csg', name: 'Code School of Guam', short_name: 'Code School', logo_url: null, accent_color: null, role: 'admin', brand: csgBrandPayload };
    const actualizeOption = {
      id: 2,
      slug: 'actualize',
      name: 'Actualize',
      short_name: 'AC',
      logo_url: 'https://cdn.actualize.edu/logo.png',
      accent_color: '#0f766e',
      role: 'student',
      brand: actualizeBrandPayload,
    };

    // First 403 has no inline schools -> falls back to GET /api/v1/my_schools (never needs platform-owner /api/v1/schools).
    mockSession
      .mockRejectedValueOnce(new ApiError('Select a school to continue', 403, SCHOOL_SELECTION_REQUIRED_CODE))
      .mockResolvedValueOnce({ ...csgSessionResponse, schools: [csgOption, actualizeOption] })
      .mockResolvedValueOnce({ ...actualizeSessionResponse, schools: [csgOption, actualizeOption] })
      .mockResolvedValueOnce({ ...csgSessionResponse, schools: [csgOption] });
    mockMySchools.mockResolvedValueOnce({ schools: [csgOption, actualizeOption] });
    mockDashboard
      .mockResolvedValueOnce({ dashboard: { course: 'CSG Bootcamp' } })
      .mockResolvedValueOnce({ dashboard: { course: 'Actualize Fullstack' } })
      .mockResolvedValueOnce({ dashboard: { course: 'CSG Bootcamp' } });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(screen.getByTestId('school-option-csg')).toBeTruthy());
    expect(mockMySchools).toHaveBeenCalledTimes(1);
    expect(mockSchools).not.toHaveBeenCalled();
    expect(screen.getByTestId('school-option-actualize')).toBeTruthy();

    // Manual school code entry remains reachable as a fallback when schools are listed.
    fireEvent.press(screen.getByTestId('school-picker-manual-toggle'));
    expect(screen.getByTestId('school-slug-input')).toBeTruthy();
    fireEvent.changeText(screen.getByTestId('school-slug-input'), 'csg');
    fireEvent.press(screen.getByTestId('school-slug-submit'));

    await waitFor(() => expect(screen.getByTestId('course-name').props.children).toBe('CSG Bootcamp'));
    expect(observedSession?.availableSchools.map((s) => s.slug)).toEqual(['csg', 'actualize']);
    await waitFor(() => expect(mockSqliteRows.has(learningCacheKey(7, 'csg'))).toBe(true));

    // Switch to Actualize: clears in-memory QueryClient and writes to partitioned Actualize SQLite key.
    await act(async () => {
      await observedSession!.selectSchool('actualize', { id: 2, name: 'Actualize', shortName: 'AC' });
    });
    await waitFor(() => expect(screen.getByTestId('course-name').props.children).toBe('Actualize Fullstack'));
    await waitFor(() => expect(mockSqliteRows.has(learningCacheKey(7, 'actualize', 'student'))).toBe(true));
    expect(mockSqliteRows.get(learningCacheKey(7, 'csg'))).toContain('CSG Bootcamp');
    expect(mockSqliteRows.get(learningCacheKey(7, 'actualize', 'student'))).toContain('Actualize Fullstack');
    expect(mockSqliteRows.get(learningCacheKey(7, 'actualize', 'student'))).not.toContain('CSG Bootcamp');

    // If the second membership is later revoked, session refresh updates availableSchools authoritatively.
    await act(async () => {
      await observedSession!.selectSchool('csg', { id: 1, name: 'Code School of Guam', shortName: 'Code School' });
    });
    await waitFor(() => expect(observedSession?.availableSchools.map((s) => s.slug)).toEqual(['csg']));
    screen.unmount();
  });

  it('does not resurrect cleared non-CSG recent searches after the same user signs out and signs back in', async () => {
    await AsyncStorage.setItem(legacyRecentSearchesKey(7), JSON.stringify(['ruby loops']));
    mockSession.mockResolvedValue(actualizeSessionResponse);
    mockDashboard.mockResolvedValue({ dashboard: { course: 'Actualize Web Dev' } });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(observedSession?.schoolScope).toBe('actualize'));
    expect(await loadRecentSearches(7, 'actualize')).toEqual(['ruby loops']);
    expect(await AsyncStorage.getItem(legacyRecentSearchesKey(7))).toBe(JSON.stringify(['ruby loops']));

    await clearRecentSearches(7, 'actualize');
    expect(await AsyncStorage.getItem(recentSearchesKey(7, 'actualize'))).toBeNull();
    expect(await AsyncStorage.getItem(legacyRecentSearchesKey(7))).toBe(JSON.stringify(['ruby loops']));

    await act(async () => { await observedSession!.signOut(); });
    expect(await AsyncStorage.getItem(legacyRecentSearchesKey(7))).toBe(JSON.stringify(['ruby loops']));
    expect(await AsyncStorage.getItem(legacyFallbackSettledStorageKey('actualize', 7))).toContain(recentSearchesKey(7, 'actualize'));
    screen.unmount();

    // Simulate a fresh app launch and sign-in as the same user in the same non-CSG school.
    resetRecentSearchesMemoryCache();
    resetActiveSchoolScope();
    const restartedScreen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(observedSession?.schoolScope).toBe('actualize'));
    expect(await loadRecentSearches(7, 'actualize')).toEqual([]);
    expect(await AsyncStorage.getItem(legacyRecentSearchesKey(7))).toBe(JSON.stringify(['ruby loops']));
    restartedScreen.unmount();
  });

  it('does not resurrect a second user’s cleared or sent non-CSG message draft when another user signs out', async () => {
    const secondUser = {
      ...user,
      id: 42,
      full_name: 'Second Student',
      email: 'second@example.com',
      clerk_id: 'account-second',
    };
    const actualizeSecondUserSession = {
      ...actualizeSessionResponse,
      user: secondUser,
    };

    await AsyncStorage.setItem(legacyConversationDraftKey(42, 'channel', 3), 'User 42 legacy draft');

    mockAuthState.current = { ...mockAuthState.current, subject: 'account-second' };
    mockSession.mockImplementation(async () => (
      mockAuthState.current.subject === 'account-second' ? actualizeSecondUserSession : actualizeSessionResponse
    ));
    mockDashboard.mockResolvedValue({ dashboard: { course: 'Actualize Web Dev' } });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(observedSession?.user?.id).toBe(42));
    expect(observedSession?.schoolScope).toBe('actualize');

    // User 42 reads the legacy draft once in Actualize, then clears it after sending.
    expect(await loadConversationDraft(42, 'channel', 3, 'actualize')).toBe('User 42 legacy draft');
    await clearConversationDraftAfterSend(42, 'channel', 3);
    expect(await loadConversationDraft(42, 'channel', 3, 'actualize')).toBe('');
    expect(await loadConversationDrafts(42, [{ kind: 'channel', id: 3 }], 'actualize')).toEqual(new Map());

    // User 7 signs in on the same device and signs out.
    mockAuthState.current = { ...mockAuthState.current, subject: 'account-multi' };
    screen.rerender(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );
    await waitFor(() => expect(observedSession?.user?.id).toBe(7));
    await act(async () => { await observedSession!.signOut(); });

    // User 42's settled marker and legacy draft stay intact; signing back in does not resurrect the sent draft.
    expect(await AsyncStorage.getItem(legacyFallbackSettledStorageKey('actualize', 42))).not.toBeNull();
    expect(await AsyncStorage.getItem(legacyConversationDraftKey(42, 'channel', 3))).toBe('User 42 legacy draft');

    mockAuthState.current = { ...mockAuthState.current, subject: 'account-second' };
    screen.rerender(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );
    await waitFor(() => expect(observedSession?.user?.id).toBe(42));
    expect(observedSession?.schoolScope).toBe('actualize');

    expect(await loadConversationDraft(42, 'channel', 3, 'actualize')).toBe('');
    expect(await loadConversationDrafts(42, [{ kind: 'channel', id: 3 }], 'actualize')).toEqual(new Map());
    screen.unmount();
  });

  it('clears availableSchools and active school state when a refresh rolls back to a legacy flag-off CSG session', async () => {
    const csgOption = { id: 1, slug: 'csg', name: 'Code School of Guam', short_name: 'Code School', logo_url: null, accent_color: null, role: 'admin', brand: csgBrandPayload };
    const actualizeOption = {
      id: 2,
      slug: 'actualize',
      name: 'Actualize',
      short_name: 'AC',
      logo_url: 'https://cdn.actualize.edu/logo.png',
      accent_color: '#0f766e',
      role: 'student',
      brand: actualizeBrandPayload,
    };
    const legacyFlagOffCsgSession = {
      user,
      enrollments: [],
      school: {
        name: 'Code School of Guam',
        product_name: 'CSG Learn',
        support_email: 'codeschoolofguam@gmail.com',
        site_url: 'https://codeschoolofguam.com/',
        time_zone: 'Pacific/Guam',
        time_zone_label: 'ChST',
        features: {},
        public_catalog_mode: 'automatic',
        brand: { ...csgBrandPayload, school_id: null, slug: null },
      },
    };

    mockSession
      .mockResolvedValueOnce({ ...actualizeSessionResponse, schools: [csgOption, actualizeOption] })
      .mockResolvedValueOnce(legacyFlagOffCsgSession);
    mockDashboard.mockResolvedValue({ dashboard: { course: 'CSG Foundations' } });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(observedSession?.availableSchools.map((s) => s.slug)).toEqual(['csg', 'actualize']));
    expect(observedSession?.schoolScope).toBe('actualize');

    await act(async () => { await observedSession!.refresh(); });

    await waitFor(() => expect(observedSession?.availableSchools).toEqual([]));
    expect(observedSession?.school).toBeNull();
    expect(observedSession?.schoolScope).toBe('csg');
    expect(mockCurrentSchoolSlug).toBeNull();
    expect(brand.source).toBe('deployment');
    screen.unmount();
  });

  it('honors an empty my_schools list with manual code entry and never falls through to the platform /schools directory', async () => {
    mockSession.mockRejectedValueOnce(new ApiError('Select a school to continue', 403, SCHOOL_SELECTION_REQUIRED_CODE));
    mockMySchools.mockResolvedValueOnce({ schools: [] });
    mockSchools.mockResolvedValueOnce({
      schools: [
        { id: 1, slug: 'csg', name: 'Code School of Guam' },
        { id: 99, slug: 'foreign-school', name: 'Foreign School' },
      ],
    });

    const screen = render(
      <ThemeProvider>
        <SessionProvider>
          <ServerStateProvider>
            <DashboardProbe />
          </ServerStateProvider>
        </SessionProvider>
      </ThemeProvider>,
    );

    await waitFor(() => expect(screen.getByTestId('school-slug-input')).toBeTruthy());
    expect(mockMySchools).toHaveBeenCalledTimes(1);
    expect(mockSchools).not.toHaveBeenCalled();
    expect(screen.queryByTestId('school-option-foreign-school')).toBeNull();
    expect(screen.queryByTestId('school-option-csg')).toBeNull();
    screen.unmount();
  });
});
