import { StyleSheet, type ViewProps } from 'react-native';
import { act, render } from '@testing-library/react-native';
import { SafeAreaProvider } from 'react-native-safe-area-context';
import TabsLayout from '../../app/(app)/(tabs)/_layout';
import { setMaintenanceState } from '@/lib/maintenance-mode';
import { OtaUpdateProvider } from '../ota-update-notice';
let mockRole = 'student';
let mockFocused = true;
let mockCohortClearance = 0;
type ScreenOptions = { href?: string | null; tabBarIcon?: (props: { color: string; focused: boolean }) => React.ReactElement<{ children: React.ReactElement<ViewProps>[] }> };
const mockScreens: Record<string, ScreenOptions> = {};
const mockQueryClient = { refetchQueries: jest.fn() };
jest.mock('expo-router', () => {
  // Renders the custom tab bar the way React Navigation does: a sibling after the screens, which end above it.
  const Tabs = ({ children, tabBar }: { children: React.ReactNode; tabBar?: (props: object) => React.ReactNode }) => <>{children}{tabBar?.({})}</>;
  const Screen = ({ name, options }: { name: string; options: ScreenOptions }) => { mockScreens[name] = options; return null; };
  Screen.displayName = 'MockTabsScreen';
  Tabs.Screen = Screen;
  return { Tabs, useIsFocused: () => mockFocused };
});
jest.mock('expo-router/js-tabs', () => {
  const { View } = jest.requireActual('react-native');
  return { BottomTabBar: () => <View testID="bottom-tab-bar" /> };
});
jest.mock('@tanstack/react-query', () => ({ useQueryClient: () => mockQueryClient }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: false }) }));
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ user: { role: mockRole, is_staff: mockRole !== 'student' } }) }));
jest.mock('@/providers/cohort-provider', () => ({ useCohort: () => ({ selectedCohort: { features: { announcements: false } } }) }));
jest.mock('@/hooks/use-cohort-notice-clearance', () => ({ useCohortNoticeClearance: () => mockCohortClearance }));
jest.mock('@/hooks/use-inbox', () => ({ useInboxQuery: () => ({}), inboxUnreadCount: () => 0, tabBadgeLabel: () => undefined }));
jest.mock('@/hooks/use-notifications', () => ({ useNotificationsQuery: () => ({}), notificationsUnreadCount: () => 0 }));
jest.mock('@/hooks/use-ota-updates', () => ({ useOtaUpdates: () => true }));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));
it.each(['student', 'instructor', 'admin'])('shows the correct work tabs for %s', (role) => {
  mockRole = role;
  render(<TabsLayout />);
  expect(mockScreens.updates.href).toBe(role === 'student' ? null : undefined);
  expect(mockScreens.learn.href).toBe(role === 'student' ? undefined : null);
  expect(mockScreens.grading.href).toBe(role === 'student' ? null : undefined);
  expect(mockScreens.support.href).toBe(role === 'student' ? null : undefined);
});

it.each(['grading', 'support'])('shows the same focus indicator on the %s tab as on Today', (tab) => {
  mockRole = 'instructor';
  render(<TabsLayout />);
  const indicator = (name: string, focused: boolean) => {
    const icon = mockScreens[name].tabBarIcon!({ color: '#fff', focused });
    const [bar] = icon.props.children;
    return StyleSheet.flatten(bar.props.style);
  };
  expect(indicator(tab, true)).toEqual(indicator('index', true));
  expect(indicator(tab, true).backgroundColor).not.toBe('transparent');
  expect(indicator(tab, false).backgroundColor).toBe('transparent');
});

const metrics = { frame: { x: 0, y: 0, width: 390, height: 844 }, insets: { top: 47, right: 0, bottom: 34, left: 0 } };
const tabs = () => <SafeAreaProvider initialMetrics={metrics}><OtaUpdateProvider><TabsLayout /></OtaUpdateProvider></SafeAreaProvider>;

beforeEach(() => {
  mockFocused = true;
  mockCohortClearance = 0;
});
afterEach(() => act(() => setMaintenanceState({ active: false })));

it('shows the update notice only while a tab root is in front', () => {
  // A pushed screen (such as a 1:1 message thread) keeps the tabs mounted but unfocused.
  mockFocused = false;
  const screen = render(tabs());
  expect(screen.queryByTestId('ota-update-notice')).toBeNull();
  mockFocused = true;
  screen.rerender(tabs());
  expect(screen.getByTestId('ota-update-notice')).toBeTruthy();
});

it('docks the update notice inside the tab bar, so a tab root\'s last row scrolls clear of it', () => {
  const screen = render(tabs());
  const notice = screen.getByTestId('ota-update-notice');
  const bar = screen.getByTestId('bottom-tab-bar');
  // Notice and bar share the tab bar's container, which React Navigation measures and ends every tab root above.
  let container = bar.parent;
  while (container && typeof container.type !== 'string') container = container.parent;
  const order = container!.findAll((node) => node === notice || node === bar).map((node) => node.props.testID);
  expect(order).toEqual(['ota-update-notice', 'bottom-tab-bar']);
  const style = StyleSheet.flatten(notice.props.style);
  expect(style.position).toBeUndefined();
  // 8pt above the 88pt bar (54 + the 34pt home indicator).
  expect(style.marginBottom).toBe(8);
});

it('shows one notice at a time: the update card yields to the cohort notice and the maintenance banner', () => {
  // The cohort notice floats at 90–160pt, just above the bar; the card would stack on it and crowd a small screen.
  mockCohortClearance = 160;
  const screen = render(tabs());
  expect(screen.queryByTestId('ota-update-notice')).toBeNull();
  expect(screen.getByTestId('bottom-tab-bar')).toBeTruthy();
  mockCohortClearance = 0;
  act(() => setMaintenanceState({ active: true }));
  screen.rerender(tabs());
  expect(screen.queryByTestId('ota-update-notice')).toBeNull();
  act(() => setMaintenanceState({ active: false }));
  expect(StyleSheet.flatten(screen.getByTestId('ota-update-notice').props.style).marginBottom).toBe(8);
});
