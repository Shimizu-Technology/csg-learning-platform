import { fireEvent, render, waitFor } from '@testing-library/react-native';
import { Platform } from 'react-native';
import LinkUnavailable from '../../app/(app)/link-unavailable';
import cases from '@/lib/fixtures/web-handoff-contract.json';
import { canHandoff } from '@/lib/web-handoff-policy';
let mockPath = '';
let mockRole = 'student';
const mockHandoff = jest.fn().mockResolvedValue(undefined);
const mockReplace = jest.fn();
jest.mock('expo-router', () => ({ useLocalSearchParams: () => ({ path: mockPath }), useRouter: () => ({ back: jest.fn(), canGoBack: () => false, replace: mockReplace }), usePathname: () => '/link-unavailable' }));
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ api: {}, user: { is_staff: mockRole !== 'student', is_admin: mockRole === 'admin' } }) }));
jest.mock('@/lib/external-links', () => ({ openAuthenticatedWebPage: (...args: unknown[]) => mockHandoff(...args) }));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));
const originalOs = Platform.OS;
const setOs = (os: typeof Platform.OS) => Object.defineProperty(Platform, 'OS', { value: os, configurable: true });
afterEach(() => setOs(originalOs));
// The server contract is platform-neutral; Android follows it exactly. iOS also refuses /courses (below).
it.each(cases)('matches server eligibility for $role $path ($status)', ({ path, role, status }) => {
  setOs('android');
  mockPath = path; mockRole = role;
  const user = { is_staff: role !== 'student', is_admin: role === 'admin' };
  expect(canHandoff(path, user)).toBe(status === 200);
  const screen = render(<LinkUnavailable />);
  expect(Boolean(screen.queryByLabelText('Open on the web'))).toBe(status === 200);
});
it('opens the accepted exact destination', async () => {
  mockPath = '/admin/cohorts/4/settings'; mockRole = 'instructor';
  const screen = render(<LinkUnavailable />);
  fireEvent.press(screen.getByLabelText('Open on the web'));
  await waitFor(() => expect(mockHandoff).toHaveBeenCalledWith({}, mockPath));
});
it('shows Page unavailable with Go to Today recovery when a link cannot hand off', () => {
  mockPath = '/staff/student/3?cohort_id=1'; mockRole = 'student';
  const screen = render(<LinkUnavailable />);
  expect(screen.getByRole('header')).toHaveTextContent('Page unavailable');
  fireEvent.press(screen.getByLabelText('Go to Today'));
  expect(mockReplace).toHaveBeenCalledWith('/(tabs)');
});

it.each(['/courses', '/courses/python', '/courses?checkout=return&purchase_id=20&offering_id=13'])('never offers the web catalog or checkout on iOS: %s', (path) => {
  setOs('ios');
  mockPath = path; mockRole = 'student';
  expect(canHandoff(path, { is_staff: false, is_admin: false })).toBe(false);
  const screen = render(<LinkUnavailable />);
  expect(screen.queryByLabelText('Open on the web')).toBeNull();
  expect(screen.getByRole('header')).toHaveTextContent('Page unavailable');
});

it('still hands off non-catalog paths on iOS', () => {
  setOs('ios');
  expect(canHandoff('/admin/cohorts/4/settings', { is_staff: true, is_admin: false })).toBe(true);
});

it.each(['/admin/cohorts/4/settings#handoff=z.CANARY', '/admin/cohorts/4/settings#HANDOFF=z.CANARY', '/hint-handoff?lesson=1&block=2#handoff=z.CANARY', '/admin/cohorts/4/settings?x=handoff=z.CANARY'])('never posts Hafa Code hand-off data to the web hand-off: %s', (path) => {
  mockPath = path; mockRole = 'admin'; mockHandoff.mockClear();
  expect(canHandoff(path, { is_staff: true, is_admin: true })).toBe(false);
  const screen = render(<LinkUnavailable />);
  expect(screen.queryByLabelText('Open on the web')).toBeNull();
  expect(mockHandoff).not.toHaveBeenCalled();
});

it('hands off a worrying-message alert for the platform owner only, and only that exact path', () => {
  const owner = { is_staff: true, is_admin: true, is_platform_owner: true };
  expect(canHandoff('/hint-helper/alerts/12', owner)).toBe(true);
  expect(canHandoff('/hint-helper/alerts/12', { is_staff: true, is_admin: true, is_platform_owner: false })).toBe(false);
  expect(canHandoff('/hint-helper/alerts/12', { is_staff: true, is_admin: true })).toBe(false);
  expect(canHandoff('/hint-helper/alerts/12', { is_staff: false, is_admin: false })).toBe(false);
  for (const path of ['/hint-helper/alerts/12?school_slug=csg', '/hint-helper/alerts/12#top', '/hint-helper/alerts/0', '/hint-helper/conversations/12']) {
    expect(canHandoff(path, owner)).toBe(false);
  }
});
