import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { act, fireEvent, render, waitFor } from '@testing-library/react-native';
import { AppState, Linking, Platform, type AppStateStatus } from 'react-native';
import { learningKeys } from '@/lib/learning';

const mockOpenWeb = jest.fn().mockResolvedValue(undefined);
const mockOpenExternal = jest.fn().mockResolvedValue(undefined);
const mockDashboard = jest.fn();
const mockRouterReplace = jest.fn();
const mockRouterPush = jest.fn();
const mockRouterNavigate = jest.fn();
const mockCohortRefresh = jest.fn().mockResolvedValue(undefined);
const mockSignOut = jest.fn().mockResolvedValue(undefined);
const mockAuthState = { demo: false, loaded: true, signedIn: true };
const mockSessionState = {
  loading: false,
  accessDenied: true,
  accessRefreshError: false,
  error: 'This account does not have access to CSG Learn yet. Ask a Code School of Guam administrator to invite this email address.',
};
let mockPathname = '/access-denied';

jest.mock('@react-native-async-storage/async-storage', () => ({
  getItem: jest.fn().mockResolvedValue(null),
  setItem: jest.fn().mockResolvedValue(undefined),
  removeItem: jest.fn().mockResolvedValue(undefined),
}));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => (name === '__esModule' ? false : () => null) }));
jest.mock('@clerk/expo', () => ({ useUser: () => ({ user: { primaryEmailAddress: { emailAddress: 'locked@example.com' } } }) }));
jest.mock('expo-router', () => ({
  useRouter: () => ({ push: mockRouterPush, navigate: mockRouterNavigate, replace: mockRouterReplace }),
  usePathname: () => mockPathname,
  Redirect: ({ href }: { href: string }) => {
    const { Text: RNText } = jest.requireActual('react-native');
    return <RNText testID="redirect">{String(href)}</RNText>;
  },
  Stack: () => {
    const { Text: RNText } = jest.requireActual('react-native');
    return <RNText testID="auth-stack">stack</RNText>;
  },
}));
jest.mock('react-native-safe-area-context', () => ({ SafeAreaView: jest.requireActual('react-native').View }));
jest.mock('@/components/cohort-switcher', () => ({ CohortSwitcher: () => null }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => mockAuthState }));
jest.mock('@/providers/cohort-provider', () => ({
  useCohort: () => ({
    selectedCohortId: null,
    selectedCohort: null,
    loading: false,
    error: null,
    stale: false,
    refresh: mockCohortRefresh,
  }),
}));
jest.mock('@/providers/session-provider', () => ({
  useSession: () => ({
    api: { dashboard: mockDashboard, weeklyPlan: jest.fn().mockResolvedValue({ weekly_plan: null }) },
    user: { id: 7, full_name: 'Maria', email: 'maria@example.com', role: 'student', is_staff: false, is_admin: false },
    enrollments: [],
    error: mockSessionState.error,
    loading: mockSessionState.loading,
    accessDenied: mockSessionState.accessDenied,
    accessRefreshError: mockSessionState.accessRefreshError,
    refresh: jest.fn(),
    signOut: mockSignOut,
  }),
}));
jest.mock('@/lib/external-links', () => ({
  openAuthenticatedWebPage: (...args: unknown[]) => mockOpenWeb(...args),
  openExternalPage: (...args: unknown[]) => mockOpenExternal(...args),
}));

// Native dependencies must be mocked before loading the screens.
// eslint-disable-next-line import/first
import AccessDeniedScreen from '../../app/(auth)/access-denied';
// eslint-disable-next-line import/first
import AuthLayout from '../../app/(auth)/_layout';
// eslint-disable-next-line import/first
import TodayScreen from '../../app/(app)/(tabs)/index';
// eslint-disable-next-line import/first
import LearnScreen from '../../app/(app)/(tabs)/learn';

describe('AccessDeniedScreen', () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockAuthState.loaded = true;
    mockAuthState.signedIn = true;
    mockSessionState.loading = false;
    mockSessionState.accessDenied = true;
    mockSessionState.accessRefreshError = false;
    mockPathname = '/access-denied';
  });

  it('shows the support email contact and handles fallback when no mail app opens', async () => {
    jest.spyOn(Linking, 'openURL').mockRejectedValueOnce(new Error('No mail app'));
    const screen = render(<AccessDeniedScreen />);

    expect(screen.getByText('locked@example.com')).toBeTruthy();
    expect(screen.getByText(/doesn’t have access to Hafa Class/)).toBeTruthy();
    expect(screen.queryByText(/CSG Learn|Code School of Guam/)).toBeNull();
    expect(screen.toJSON()).toMatchSnapshot('school-neutral access denial');
    const supportBtn = screen.getByText(/Contact support \(support@shimizu-technology\.com\)/);
    fireEvent.press(supportBtn);
    expect(Linking.openURL).toHaveBeenCalledWith('mailto:support@shimizu-technology.com?subject=Hafa%20Class%20account%20access%20help');

    await waitFor(() => expect(screen.getByText(/No email app opened\. Email support@shimizu-technology\.com/)).toBeTruthy());
  });

  it('shows a neutral message when a retry fails before an access decision', () => {
    mockSessionState.accessRefreshError = true;
    const screen = render(<AccessDeniedScreen />);

    expect(screen.getByText('We couldn’t check your access. Check your connection and try again.')).toBeTruthy();
    expect(screen.queryByText(/doesn’t have access to Hafa Class|CSG Learn|Code School of Guam/)).toBeNull();
  });

  it('routes directly back to sign-in after signing out to switch accounts', async () => {
    const screen = render(<AccessDeniedScreen />);
    fireEvent.press(screen.getByText('Use a different account'));

    await waitFor(() => expect(mockSignOut).toHaveBeenCalledTimes(1));
    expect(mockRouterReplace).toHaveBeenCalledWith('/(auth)/sign-in');
  });

  it('redirects away from /access-denied to sign-in when signed out', () => {
    mockAuthState.signedIn = false;
    mockSessionState.accessDenied = false;

    const screen = render(<AccessDeniedScreen />);
    expect(screen.getByTestId('redirect').props.children).toBe('/(auth)/sign-in');

    const layout = render(<AuthLayout />);
    expect(layout.getByTestId('redirect').props.children).toBe('/(auth)/sign-in');
  });
});

describe('TodayScreen and LearnScreen unenrolled and pending purchases', () => {
  let queryClient: QueryClient;
  let appState: jest.SpiedFunction<typeof AppState.addEventListener>;

  beforeEach(() => {
    jest.clearAllMocks();
    mockAuthState.loaded = true;
    mockAuthState.signedIn = true;
    queryClient = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: 0, staleTime: 60_000 } } });
    appState = jest.spyOn(AppState, 'addEventListener').mockReturnValue({ remove: jest.fn() });
  });

  afterEach(() => {
    queryClient.clear();
    appState.mockRestore();
  });

  function renderToday() {
    return render(
      <QueryClientProvider client={queryClient}>
        <TodayScreen />
      </QueryClientProvider>,
    );
  }

  function renderLearn() {
    return render(
      <QueryClientProvider client={queryClient}>
        <LearnScreen />
      </QueryClientProvider>,
    );
  }

  const originalOs = Platform.OS;
  const setOs = (os: typeof Platform.OS) => Object.defineProperty(Platform, 'OS', { value: os, configurable: true });
  afterEach(() => setOs(originalOs));

  const unenrolledDashboard = {
    enrolled: false,
    user: { id: 7, full_name: 'Maria', role: 'student' },
    catalog_enabled: true,
  };
  const cachedPendingDashboard = {
    ...unenrolledDashboard,
    pending_purchases: [{ id: 20, cohort_id: 13, course_name: 'Python Fundamentals' }],
  };

  it('rechecks a fresh restored purchase on launch and clears the iOS confirmation card', async () => {
    setOs('ios');
    queryClient.setQueryData(learningKeys.dashboard(7, null), { dashboard: cachedPendingDashboard });
    mockDashboard.mockResolvedValue({ dashboard: { ...unenrolledDashboard, pending_purchases: [] } });

    const screen = renderToday();
    expect(screen.getByTestId('pending-purchase-20')).toBeTruthy();
    expect(screen.queryByText('Check enrollment on the web')).toBeNull();
    expect(await screen.findByText('No course yet')).toBeTruthy();
    expect(screen.queryByTestId('pending-purchase-20')).toBeNull();
    expect(mockDashboard).toHaveBeenCalledTimes(1);
  });

  it('rechecks a pending Android purchase when Today returns to the foreground', async () => {
    setOs('android');
    let onAppStateChange: ((state: AppStateStatus) => void) | undefined;
    const remove = jest.fn();
    appState.mockImplementation((_event, listener) => {
      onAppStateChange = listener;
      return { remove };
    });
    mockDashboard.mockResolvedValue({ dashboard: cachedPendingDashboard });
    const screen = renderToday();
    expect(await screen.findByTestId('pending-purchase-20')).toBeTruthy();
    expect(screen.getByText('Check enrollment on the web')).toBeTruthy();

    mockDashboard.mockResolvedValue({ dashboard: { ...unenrolledDashboard, pending_purchases: [] } });
    act(() => onAppStateChange?.('background'));
    expect(mockDashboard).toHaveBeenCalledTimes(1);
    act(() => onAppStateChange?.('active'));

    expect(await screen.findByText('No course yet')).toBeTruthy();
    expect(screen.queryByTestId('pending-purchase-20')).toBeNull();
    expect(mockDashboard).toHaveBeenCalledTimes(2);
    expect(remove).toHaveBeenCalled();
  });

  it('shows pending-purchase confirmation state with authenticated web handoff and refreshes cohorts on Refresh status', async () => {
    setOs('android');
    mockDashboard.mockResolvedValue({
      dashboard: {
        enrolled: false,
        user: { id: 7, full_name: 'Maria', role: 'student' },
        catalog_enabled: true,
        pending_purchases: [{ id: 20, cohort_id: 13, course_name: 'Python Fundamentals' }],
      },
    });
    const screen = renderToday();

    await waitFor(() => expect(screen.getByText('Confirming your enrollment in Python Fundamentals')).toBeTruthy());
    fireEvent.press(screen.getByText('Check enrollment on the web'));
    await waitFor(() => expect(mockOpenWeb).toHaveBeenCalledWith(expect.anything(), '/courses?checkout=return&purchase_id=20&offering_id=13'));

    fireEvent.press(screen.getByText('Refresh status'));
    await waitFor(() => expect(mockCohortRefresh).toHaveBeenCalledTimes(1));
  });

  it('shows clear unenrolled guidance with browse and support actions instead of cohort-picker jargon', async () => {
    setOs('android');
    mockDashboard.mockResolvedValue({
      dashboard: {
        enrolled: false,
        user: { id: 7, full_name: 'Maria', role: 'student' },
        catalog_enabled: true,
        pending_purchases: [],
      },
    });
    const screen = renderToday();

    await waitFor(() => expect(screen.getByText('No course yet')).toBeTruthy());
    expect(screen.queryByText('No active learning path')).toBeNull();
    fireEvent.press(screen.getByText('Browse courses on the web'));
    await waitFor(() => expect(mockOpenWeb).toHaveBeenCalledWith(expect.anything(), '/courses'));
    expect(screen.getByText('Email support')).toBeTruthy();
    expect(screen.getByText('codeschoolofguam@gmail.com')).toHaveProp('selectable', true);
  });

  it('shows no web purchase prompts or catalog links on iOS (App Store Guideline 3.1.1)', async () => {
    setOs('ios');
    mockDashboard.mockResolvedValue({
      dashboard: {
        enrolled: false,
        user: { id: 7, full_name: 'Maria', role: 'student' },
        catalog_enabled: true,
        pending_purchases: [{ id: 20, cohort_id: 13, course_name: 'Python Fundamentals' }],
      },
    });
    const pending = renderToday();
    await waitFor(() => expect(pending.getByText('Confirming your enrollment in Python Fundamentals')).toBeTruthy());
    expect(pending.queryByText('Check enrollment on the web')).toBeNull();
    expect(pending.queryByText(/on the web|payment/)).toBeNull();
    expect(pending.getByText('Refresh status')).toBeTruthy();
    pending.unmount();

    mockDashboard.mockResolvedValue({
      dashboard: {
        enrolled: false,
        user: { id: 7, full_name: 'Maria', role: 'student' },
        catalog_enabled: true,
        pending_purchases: [],
      },
    });
    const empty = renderToday();
    await waitFor(() => expect(empty.getByText('No course yet')).toBeTruthy());
    expect(empty.queryByText('Browse courses on the web')).toBeNull();
    expect(empty.queryByText(/on the web/)).toBeNull();
    expect(empty.getByText('Email support')).toBeTruthy();
    const openUrl = jest.spyOn(Linking, 'openURL').mockResolvedValueOnce(true);
    fireEvent.press(empty.getByRole('link', { name: 'Email support' }));
    expect(openUrl).toHaveBeenCalledWith('mailto:codeschoolofguam@gmail.com?subject=CSG%20Learn%20enrollment%20help');
    expect(mockOpenWeb).not.toHaveBeenCalled();
  });

  it('refreshes accessible cohorts when tapping Refresh status on unenrolled Learn', async () => {
    const screen = renderLearn();
    expect(screen.getByText('No course yet')).toBeTruthy();
    expect(screen.getByText('Email support')).toBeTruthy();
    expect(screen.getByText('codeschoolofguam@gmail.com')).toHaveProp('selectable', true);
    const openUrl = jest.spyOn(Linking, 'openURL').mockResolvedValue(true);
    fireEvent.press(screen.getByRole('link', { name: 'Email support' }));
    expect(openUrl).toHaveBeenCalledWith('mailto:codeschoolofguam@gmail.com?subject=CSG%20Learn%20enrollment%20help');
    openUrl.mockRestore();
    fireEvent.press(screen.getByText('Refresh status'));
    await waitFor(() => expect(mockCohortRefresh).toHaveBeenCalledTimes(1));
  });
});
