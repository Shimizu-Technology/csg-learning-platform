import { act, fireEvent, render } from '@testing-library/react-native';
import { Text, useColorScheme } from 'react-native';
import { resolveClassTimeZone } from '@/lib/school-time';

const mockCapturedNavigationTheme: { current: unknown } = { current: null };
const mockRouterPush = jest.fn();
const mockRouterReplace = jest.fn();

jest.mock('expo-application', () => ({ nativeApplicationVersion: '1.0.0' }));
jest.mock('expo-system-ui', () => ({ setBackgroundColorAsync: jest.fn().mockResolvedValue(undefined) }));
jest.mock('expo-router', () => ({
  useRouter: () => ({ push: mockRouterPush, replace: mockRouterReplace }),
  useFocusEffect: () => undefined,
  DefaultTheme: {
    dark: false,
    colors: {
      primary: 'rgb(0, 122, 255)',
      background: 'rgb(242, 242, 242)',
      card: 'rgb(255, 255, 255)',
      text: 'rgb(28, 28, 30)',
      border: 'rgb(216, 216, 216)',
      notification: 'rgb(255, 59, 48)',
    },
  },
  DarkTheme: {
    dark: true,
    colors: {
      primary: 'rgb(10, 132, 255)',
      background: 'rgb(1, 1, 1)',
      card: 'rgb(18, 18, 18)',
      text: 'rgb(229, 229, 231)',
      border: 'rgb(39, 39, 41)',
      notification: 'rgb(255, 69, 58)',
    },
  },
  ThemeProvider: ({ value, children }: { value: unknown; children: unknown }) => {
    mockCapturedNavigationTheme.current = value;
    return children;
  },
}));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => (name === '__esModule' ? false : () => null) }));
jest.mock('react-native-safe-area-context', () => ({
  SafeAreaView: jest.requireActual('react-native').View,
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
}));
jest.mock('react-native-svg', () => ({
  SvgXml: (props: Record<string, unknown>) => {
    const React = jest.requireActual('react');
    const { View } = jest.requireActual('react-native');
    return React.createElement(View, { testID: 'svg-xml', ...props });
  },
}));
jest.mock('@clerk/expo', () => ({
  useSignIn: () => ({ signIn: {}, errors: { fields: {}, global: null }, fetchStatus: 'idle' }),
  useSSO: () => ({ startSSOFlow: jest.fn() }),
}));
jest.mock('expo-auth-session', () => ({ makeRedirectUri: () => 'csgconnect://oauth-callback' }));
jest.mock('expo-web-browser', () => ({ maybeCompleteAuthSession: jest.fn() }));
jest.mock('@react-native-async-storage/async-storage', () => jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'));
jest.mock('@tanstack/react-query', () => ({
  useQuery: () => ({ data: undefined, isError: false, isSuccess: false, isFetching: false }),
  useQueryClient: () => ({ invalidateQueries: jest.fn(), setQueryData: jest.fn() }),
  useMutation: () => ({ isPending: false, mutate: jest.fn() }),
}));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: false }) }));
jest.mock('@/providers/cohort-provider', () => ({ useCohort: () => ({ selectedCohortId: 1, selectedCohort: { id: 1, features: {} } }) }));
jest.mock('@/lib/push-notifications', () => ({
  attemptPushRegistration: jest.fn().mockResolvedValue({ ok: true }),
  getPushPermissionStatus: jest.fn().mockResolvedValue('granted'),
  pushPermissionAllowsDelivery: () => true,
  requestPushPermission: jest.fn().mockResolvedValue('granted'),
}));

let mockSessionValue: Record<string, unknown> = {};
jest.mock('@/providers/session-provider', () => ({ useSession: () => mockSessionValue }));

// eslint-disable-next-line import/first
import ProfileScreen from '@/app/(app)/(tabs)/profile';
// eslint-disable-next-line import/first
import SignIn from '@/app/(auth)/sign-in';
// eslint-disable-next-line import/first
import { CsgMark } from '@/components/csg-mark';
// eslint-disable-next-line import/first
import { darkColors, lightColors, themes } from '@/constants/csg-theme';
// eslint-disable-next-line import/first
import { defaultLogoSvg } from '@/lib/brand-mark';
// eslint-disable-next-line import/first
import { applySchoolBrand, resetSchoolBrand } from '@/lib/school-brand';
// eslint-disable-next-line import/first
import { contrast, DARK_BUTTON_SURFACE, DARK_SURFACES, LIGHT_SURFACES, schoolPalette } from '@/lib/school-palette';
// eslint-disable-next-line import/first
import { NavigationAppearance } from '@/providers/navigation-appearance';
// eslint-disable-next-line import/first
import { ThemeProvider, useTheme } from '@/providers/theme-provider';

const actualizeBrand = {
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

const baseUser = {
  id: 7,
  full_name: 'Maya Santos',
  email: 'maya@example.com',
  role: 'student',
  is_staff: false,
  github_username: null,
  community_policy: null,
};

beforeEach(() => {
  resetSchoolBrand();
  mockRouterPush.mockClear();
  mockRouterReplace.mockClear();
  mockSessionValue = {
    api: {
      mobilePushConfig: jest.fn().mockResolvedValue({ notifications_enabled: false, active_device_count: 0 }),
      pushConfig: jest.fn().mockResolvedValue({ notifications_enabled: true }),
    },
    user: baseUser,
    enrollments: [],
    school: null,
    schoolScope: 'csg',
    availableSchools: [],
    refresh: jest.fn().mockResolvedValue(undefined),
    selectSchool: jest.fn().mockResolvedValue(undefined),
    signOut: jest.fn().mockResolvedValue(undefined),
  };
});

afterEach(() => {
  resetSchoolBrand();
});

describe('CSG byte-for-byte UI parity and school branding', () => {
  it('keeps the exact CSG theme singletons for CSG and derives contrast-safe shades for confirmed non-CSG schools', () => {
    let observedTheme: ReturnType<typeof useTheme> | null = null;
    function ThemeProbe() {
      observedTheme = useTheme();
      return <Text>{observedTheme.colors.action.primary}</Text>;
    }

    const schemeSpy = jest.spyOn(jest.requireActual('react-native'), 'useColorScheme').mockReturnValue('light');
    try {
      const lightTree = render(
        <ThemeProvider>
          <NavigationAppearance>
            <ThemeProbe />
          </NavigationAppearance>
        </ThemeProvider>,
      );
      expect(observedTheme).toBe(themes.light);
      expect(observedTheme!.colors).toBe(lightColors);
      expect(observedTheme!.colors.action.primary).toBe('#9c292b');
      expect(mockCapturedNavigationTheme.current).toEqual({
        dark: false,
        colors: {
          primary: '#9c292b',
          background: '#f8f7f4',
          card: '#ffffff',
          text: '#0f172a',
          border: '#e2e8f0',
          notification: '#075985',
        },
      });
      const csgLightNavTheme = mockCapturedNavigationTheme.current;
      expect({ light: lightColors, dark: darkColors }).toMatchSnapshot('csg-theme-colors');

      act(() => { applySchoolBrand(actualizeBrand); });
      expect(observedTheme).not.toBe(themes.light);
      expect(observedTheme!.colors.action.primary).toBe(schoolPalette('#0f766e').light.action);
      expect(observedTheme!.colors.selection.indicator).toBe(schoolPalette('#0f766e').light.indicator);
      expect(mockCapturedNavigationTheme.current).not.toBe(csgLightNavTheme);

      act(() => { resetSchoolBrand(); });
      expect(observedTheme).toBe(themes.light);
      expect(mockCapturedNavigationTheme.current).toBe(csgLightNavTheme);
      lightTree.unmount();

      // Verify dark CSG singleton identity and dark navigation theme object against fixed expected values.
      schemeSpy.mockReturnValue('dark');
      expect(useColorScheme()).toBe('dark');
      const darkTree = render(
        <ThemeProvider>
          <NavigationAppearance>
            <ThemeProbe />
          </NavigationAppearance>
        </ThemeProvider>,
      );
      expect(observedTheme).toBe(themes.dark);
      expect(observedTheme!.colors).toBe(darkColors);
      expect(observedTheme!.colors.action.primary).toBe('#b8393b');
      expect(mockCapturedNavigationTheme.current).toEqual({
        dark: true,
        colors: {
          primary: '#b8393b',
          background: '#0d0f14',
          card: '#161922',
          text: '#f8fafc',
          border: '#262b38',
          notification: '#7dd3fc',
        },
      });
      darkTree.unmount();
    } finally {
      schemeSpy.mockRestore();
    }
  });

  it.each(['#0f766e', '#7c3aed', '#2563eb', '#d97706', '#e11d48'])('meets WCAG contrast rules for derived school palette %s', (accent) => {
    const palette = schoolPalette(accent);
    expect(contrast(palette.light.action, '#ffffff')).toBeGreaterThanOrEqual(4.5);
    for (const surface of LIGHT_SURFACES) {
      expect(contrast(palette.light.indicator, surface)).toBeGreaterThanOrEqual(3);
    }
    expect(contrast(palette.dark.action, '#ffffff')).toBeGreaterThanOrEqual(4.5);
    expect(contrast(palette.dark.action, DARK_BUTTON_SURFACE)).toBeGreaterThanOrEqual(3);
    for (const surface of DARK_SURFACES) {
      expect(contrast(palette.dark.indicator, surface)).toBeGreaterThanOrEqual(3);
    }
  });

  it('renders CsgMark byte-for-byte unchanged for CSG and renders a logo or initial tile for a confirmed school', () => {
    const csgTree = render(<ThemeProvider><CsgMark width={25} height={36} /></ThemeProvider>);
    const mark = csgTree.getByTestId('svg-xml');
    expect(mark.props).toMatchObject({
      xml: defaultLogoSvg,
      width: 25,
      height: 36,
      accessibilityLabel: 'Code School of Guam',
      accessibilityRole: 'image',
    });
    expect(csgTree.toJSON()).toMatchSnapshot('csg-mark');

    act(() => { applySchoolBrand(actualizeBrand); });
    expect(csgTree.getByLabelText('Actualize').type).toBe('Image');

    act(() => { applySchoolBrand({ ...actualizeBrand, logo_url: null }); });
    expect(csgTree.getByText('A')).toBeTruthy();

    act(() => { resetSchoolBrand(); });
    expect(csgTree.getByTestId('svg-xml').props).toMatchObject({
      xml: defaultLogoSvg,
      width: 25,
      height: 36,
      accessibilityLabel: 'Code School of Guam',
      accessibilityRole: 'image',
    });
    expect(csgTree.toJSON()).toMatchSnapshot('csg-mark');
  });

  // Retain the snapshot keys for the signed-in CSG profile baselines.
  it('keeps the CSG sign-in screen and profile screen byte-for-byte identical to today', () => {
    const signInTree = render(<ThemeProvider><SignIn /></ThemeProvider>);
    expect(signInTree.getByText('Hafa Class')).toBeTruthy();
    expect(signInTree.queryByText(/code school of guam/i)).toBeNull();
    expect(signInTree.toJSON()).toMatchSnapshot('csg-sign-in-screen');

    mockSessionValue = {
      ...mockSessionValue,
      user: { ...baseUser, time_zone: resolveClassTimeZone(), time_zone_source: 'auto' },
      deviceZone: resolveClassTimeZone(),
      updateTimeZone: jest.fn(),
    };
    const profileTree = render(<ThemeProvider><ProfileScreen /></ThemeProvider>);
    expect(profileTree.queryByTestId('profile-school-brand')).toBeNull();
    expect(profileTree.queryByTestId('profile-school-switcher')).toBeNull();
    expect(profileTree.queryByText('Hafa Class by Shimizu Technology')).toBeNull();
    expect(profileTree.toJSON()).toMatchSnapshot('csg-profile-screen');

    // Once a non-CSG school is confirmed by the session, its name, support email, and byline appear.
    act(() => { applySchoolBrand(actualizeBrand); });
    expect(profileTree.getByTestId('profile-school-brand')).toBeTruthy();
    expect(profileTree.getByText('Email support@actualize.edu')).toBeTruthy();
    expect(profileTree.getByText('Hafa Class by Shimizu Technology')).toBeTruthy();

    // Resetting back to CSG restores the exact CSG profile tree.
    act(() => { resetSchoolBrand(); });
    expect(profileTree.toJSON()).toMatchSnapshot('csg-profile-screen');
  });

  it.each([
    ['a Chicago device with activation off', false, 'America/Chicago'],
    ['school activation with the matching clock', true, resolveClassTimeZone()],
  ])('shows the time zone setting for %s', (_case, schoolActivationOn, deviceZone) => {
    mockSessionValue = {
      ...mockSessionValue,
      user: { ...baseUser, time_zone: resolveClassTimeZone(), time_zone_source: 'auto' },
      schoolActivationOn,
      deviceZone,
      updateTimeZone: jest.fn(),
    };
    const tree = render(<ThemeProvider><ProfileScreen /></ThemeProvider>);
    expect(tree.getByText('Time zone')).toBeTruthy();
  });

  it('shows the Profile school switcher only for multiple schools and waits for a successful switch', async () => {
    const selectSchool = jest.fn().mockResolvedValue(undefined);
    const csgOption = { id: 1, slug: 'csg', name: 'Code School of Guam', short_name: 'Code School', logo_url: null, accent_color: null, role: 'student' };
    const actualizeOption = {
      id: 2,
      slug: 'actualize',
      name: 'Actualize',
      short_name: 'AC',
      logo_url: 'https://cdn.actualize.edu/logo.png',
      accent_color: '#0f766e',
      role: 'student',
    };

    // Baseline CSG profile tree (no school / flag off).
    const baselineTree = render(<ThemeProvider><ProfileScreen /></ThemeProvider>);
    const baselineJson = baselineTree.toJSON();
    baselineTree.unmount();

    // Single CSG membership: exact CSG Profile with no switcher.
    mockSessionValue = {
      ...mockSessionValue,
      school: { id: 1, slug: 'csg', name: 'Code School of Guam', shortName: 'Code School', explicit: false },
      schoolScope: 'csg',
      availableSchools: [csgOption],
      selectSchool,
    };
    const singleCsgTree = render(<ThemeProvider><ProfileScreen /></ThemeProvider>);
    expect(singleCsgTree.queryByTestId('profile-school-switcher')).toBeNull();
    expect(singleCsgTree.queryByTestId('profile-school-brand')).toBeNull();
    expect(JSON.stringify(singleCsgTree.toJSON())).toBe(JSON.stringify(baselineJson));
    singleCsgTree.unmount();

    // Multi-school membership: shows "School: <name>" with "Switch school" action.
    mockSessionValue = {
      ...mockSessionValue,
      school: { id: 1, slug: 'csg', name: 'Code School of Guam', shortName: 'Code School', explicit: true },
      schoolScope: 'csg',
      availableSchools: [csgOption, actualizeOption],
      selectSchool,
    };
    const multiTree = render(<ThemeProvider><ProfileScreen /></ThemeProvider>);
    expect(multiTree.getByTestId('profile-school-switcher')).toBeTruthy();
    expect(multiTree.getByText('School: Code School of Guam')).toBeTruthy();
    expect(multiTree.getByText('Switch school')).toBeTruthy();

    fireEvent.press(multiTree.getByTestId('profile-school-switcher'));
    expect(multiTree.getByTestId('school-option-csg')).toBeTruthy();
    expect(multiTree.getByTestId('school-option-actualize')).toBeTruthy();
    expect(multiTree.getByTestId('school-option-logo-actualize').props.source).toEqual({ uri: 'https://cdn.actualize.edu/logo.png' });

    // Selecting the active school closes the picker without navigating or switching.
    fireEvent.press(multiTree.getByTestId('school-option-csg'));
    expect(selectSchool).not.toHaveBeenCalled();
    expect(mockRouterReplace).not.toHaveBeenCalled();

    // A failed selection leaves the same school and lets the learner retry.
    selectSchool.mockRejectedValueOnce(new Error('School access changed.'));
    fireEvent.press(multiTree.getByTestId('profile-school-switcher'));
    await act(async () => { fireEvent.press(multiTree.getByTestId('school-option-actualize')); });
    expect(multiTree.getByText('School access changed.')).toBeTruthy();
    expect(multiTree.getByText('School: Code School of Guam')).toBeTruthy();
    expect(mockRouterReplace).not.toHaveBeenCalled();
    selectSchool.mockClear();

    let finishSwitch!: () => void;
    selectSchool.mockReturnValueOnce(new Promise<void>((resolve) => { finishSwitch = resolve; }));
    const option = multiTree.getByTestId('school-option-actualize');
    act(() => {
      fireEvent.press(option);
      fireEvent.press(option);
    });
    expect(selectSchool).toHaveBeenCalledTimes(1);
    expect(multiTree.getByTestId('school-picker')).toBeTruthy();
    expect(mockRouterReplace).not.toHaveBeenCalled();
    expect(multiTree.getByTestId('school-option-loading-actualize')).toBeTruthy();
    expect(multiTree.queryByTestId('school-option-loading-csg')).toBeNull();
    expect(multiTree.getByTestId('school-option-csg').props.accessibilityState.selected).toBe(true);
    await act(async () => { finishSwitch(); });
    expect(multiTree.queryByTestId('school-picker')).toBeNull();
    expect(mockRouterReplace).toHaveBeenCalledWith('/');
    expect(selectSchool).toHaveBeenCalledWith('actualize', { id: 2, name: 'Actualize', shortName: 'AC' });
    multiTree.unmount();
  });
});
