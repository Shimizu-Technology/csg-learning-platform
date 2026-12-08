import { StyleSheet, type ViewProps } from 'react-native';
import { render } from '@testing-library/react-native';
import { SafeAreaProvider } from 'react-native-safe-area-context';
import TabsLayout from '../../app/(app)/(tabs)/_layout';
import { OtaUpdateProvider } from '../ota-update-notice';
let mockRole = 'student';
let mockFocused = true;
type ScreenOptions = { href?: string | null; tabBarIcon?: (props: { color: string; focused: boolean }) => React.ReactElement<{ children: React.ReactElement<ViewProps>[] }> };
const mockScreens: Record<string, ScreenOptions> = {};
const mockQueryClient = { refetchQueries: jest.fn() };
jest.mock('expo-router', () => {
  const Tabs = ({ children }: { children: React.ReactNode }) => children;
  const Screen = ({ name, options }: { name: string; options: ScreenOptions }) => { mockScreens[name] = options; return null; };
  Screen.displayName = 'MockTabsScreen';
  Tabs.Screen = Screen;
  return { Tabs, useIsFocused: () => mockFocused };
});
jest.mock('@tanstack/react-query', () => ({ useQueryClient: () => mockQueryClient }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: false }) }));
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ user: { role: mockRole, is_staff: mockRole !== 'student' } }) }));
jest.mock('@/providers/cohort-provider', () => ({ useCohort: () => ({ selectedCohort: { features: { announcements: false } } }), useCohortNoticeClearance: () => 0 }));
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

it('shows the update notice only while a tab root is in front', () => {
  const metrics = { frame: { x: 0, y: 0, width: 390, height: 844 }, insets: { top: 47, right: 0, bottom: 34, left: 0 } };
  const tabs = () => <SafeAreaProvider initialMetrics={metrics}><OtaUpdateProvider><TabsLayout /></OtaUpdateProvider></SafeAreaProvider>;
  // A pushed screen (such as a 1:1 message thread) keeps the tabs mounted but unfocused.
  mockFocused = false;
  const screen = render(tabs());
  expect(screen.queryByTestId('ota-update-overlay')).toBeNull();
  mockFocused = true;
  screen.rerender(tabs());
  expect(screen.getByTestId('ota-update-overlay')).toBeTruthy();
});
