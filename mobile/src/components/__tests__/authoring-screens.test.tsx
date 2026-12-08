import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react-native';
import { Dimensions } from 'react-native';
import { fontScaleLimits, typography } from '@/constants/csg-theme';
import { useQuery } from '@tanstack/react-query';
import { demoStaffCurriculum } from '@/lib/demo-staff';
import { demoLesson } from '@/lib/demo-learning';
import { demoUser, demoWorkspaces } from '@/lib/demo-data';
import type { WorkspaceDetail } from '@/lib/types';
import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';
import { useSession } from '@/providers/session-provider';
import { useWorkspace } from '@/providers/workspace-provider';
import { useCohort } from '@/providers/cohort-provider';

jest.mock('expo-network', () => ({ useNetworkState: () => ({ isConnected: true, isInternetReachable: true }) }));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));
jest.mock('expo-router', () => ({ useFocusEffect: () => undefined, usePathname: () => '/', useRouter: () => ({ canGoBack: () => false, back: jest.fn(), replace: jest.fn() }), useLocalSearchParams: () => ({ id: '101' }) }));
jest.mock('@tanstack/react-query', () => ({ useIsRestoring: () => false, useQuery: jest.fn(), useQueryClient: () => ({ setQueryData: jest.fn(), invalidateQueries: jest.fn() }) }));
jest.mock('@/providers/session-provider', () => ({ useSession: jest.fn() }));
jest.mock('@/providers/workspace-provider', () => ({ useWorkspace: jest.fn() }));
jest.mock('@/providers/cohort-provider', () => ({ useCohort: jest.fn() }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: false }) }));
jest.mock('@/lib/content-video-cleanup', () => ({ queueContentVideoCleanup: jest.fn(), retryContentVideoCleanups: jest.fn().mockResolvedValue(undefined) }));
jest.mock('@/lib/video-upload', () => ({ uploadVideoToStorage: jest.fn() }));
jest.mock('react-native-webview', () => ({ WebView: () => null }));
jest.mock('../lesson-content-block', () => ({ LessonContentBlockCard: () => null }));
jest.mock('../contextual-help', () => ({ ContextualHelp: () => null }));
jest.mock('@/lib/analytics', () => ({ captureProductEvent: jest.fn() }));
jest.mock('../staff-lesson-editor', () => {
  const React = jest.requireActual('react');
  const { Text } = jest.requireActual('react-native');
  return {
    StaffLessonEditor: () => React.createElement(Text, null, 'Writable editor'),
    StaffLessonReadOnlyPreview: ({ lesson }: { lesson: typeof demoLesson }) => React.createElement(Text, null, `Only admins can change the shared course library. ${lesson.title} ${lesson.content_blocks.map((block) => block.solution || '').join(' ')}`),
  };
});

// eslint-disable-next-line import/first
import StaffLessonEditorScreen from '../../app/(app)/staff/lesson/[id]/edit';
// eslint-disable-next-line import/first
import ManageCommunicationsScreen from '../../app/(app)/manage-communications';
// eslint-disable-next-line import/first
import LessonScreen from '../../app/(app)/lesson/[id]';

const community: WorkspaceDetail = { ...demoWorkspaces[0], id: 9, workspace_type: 'community', can_manage: true, members: [{ ...demoUser, id: 99, membership_role: 'member' }] };
const channel = { id: 12, workspace_id: 9, name: 'teaching', visibility: 'cohort' };
let workspace = community;
const api = {
  workspace: jest.fn(async () => ({ workspace })),
  channels: jest.fn(async () => ({ channels: [channel] })),
  users: jest.fn(async () => ({ users: [] as typeof demoUser[] })),
  archiveChannel: jest.fn(),
};

beforeEach(() => {
  jest.clearAllMocks();
  workspace = community;
  jest.mocked(useSession).mockReturnValue({ user: { ...demoUser, is_staff: true, is_admin: false, role: 'instructor' }, api } as unknown as ReturnType<typeof useSession>);
  jest.mocked(useWorkspace).mockReturnValue({ activeWorkspaceId: 9, activeWorkspace: community, workspaces: [community], selectWorkspace: jest.fn(), refresh: jest.fn() } as unknown as ReturnType<typeof useWorkspace>);
  jest.mocked(useCohort).mockReturnValue({ cohorts: [{ id: 4 }] } as ReturnType<typeof useCohort>);
  jest.mocked(useQuery).mockReturnValue({ data: { lesson: demoLesson }, isPending: false } as unknown as ReturnType<typeof useQuery>);
});

it('opens a direct instructor editor link as a preview with solutions and no authoring catalog requests', () => {
  const screen = render(<StaffLessonEditorScreen />);
  expect(screen.getByText(/Only admins can change the shared course library/)).toBeTruthy();
  expect(screen.getByText(/auto-fit/)).toBeTruthy();
  expect(screen.queryByText('Writable editor')).toBeNull();
  expect(jest.mocked(useQuery).mock.calls.slice(1).every(([options]) => !options.enabled)).toBe(true);
});

it('opens the writable editor for an admin direct link', () => {
  jest.mocked(useSession).mockReturnValue({ user: { ...demoUser, is_staff: true, is_admin: true, role: 'admin' }, api } as unknown as ReturnType<typeof useSession>);
  expect(render(<StaffLessonEditorScreen />).getByText('Writable editor')).toBeTruthy();
});

it('ignores stale community can_manage for instructors and preserves reading', async () => {
  const screen = render(<ManageCommunicationsScreen />);
  await waitFor(() => expect(screen.getByText('teaching')).toBeTruthy());
  expect(screen.getByText(demoUser.email)).toBeTruthy();
  for (const label of ['New community', 'New group chat', 'Add', 'Edit this community']) expect(screen.queryByText(label)).toBeNull();
  expect(screen.queryByLabelText(`Remove ${demoUser.full_name} (${demoUser.email})`)).toBeNull();
  fireEvent(screen.getByLabelText('Group chat teaching'), 'longPress');
  expect(api.archiveChannel).not.toHaveBeenCalled();
});

it('preserves assigned instructor cohort channels with workspace can_manage false', async () => {
  workspace = { ...community, workspace_type: 'cohort', cohort_id: 4, can_manage: false };
  const screen = render(<ManageCommunicationsScreen />);
  await waitFor(() => expect(screen.getByText('New group chat')).toBeTruthy());
  fireEvent.press(screen.getByLabelText('Edit teaching'));
  expect(screen.getByText('Save group chat')).toBeTruthy();
  expect(screen.getByText('Archive group chat')).toBeTruthy();
  expect(screen.queryByText('New community')).toBeNull();
  expect(screen.queryByText('Add')).toBeNull();
});

it('keeps the group chat editor fields clear of the keyboard', async () => {
  workspace = { ...community, workspace_type: 'cohort', cohort_id: 4, can_manage: false };
  const screen = render(<ManageCommunicationsScreen />);
  await waitFor(() => expect(screen.getByText('New group chat')).toBeTruthy());
  fireEvent.press(screen.getByLabelText('Edit teaching'));
  // The editors own their inputs, so their focus bubbles up to the sheet's scroll view.
  for (const placeholder of ['help-desk', 'What belongs in this group chat?']) expectKeptAboveKeyboard(screen.getByPlaceholderText(placeholder));
});

it('hides cohort writes for an unassigned instructor', async () => {
  workspace = { ...community, workspace_type: 'cohort', cohort_id: 44 };
  const screen = render(<ManageCommunicationsScreen />);
  await waitFor(() => expect(screen.getByText('teaching')).toBeTruthy());
  expect(screen.queryByText('New group chat')).toBeNull();
  expect(screen.queryByLabelText('Edit teaching')).toBeNull();
});

it('preserves admin community management controls', async () => {
  jest.mocked(useSession).mockReturnValue({ user: { ...demoUser, is_staff: true, is_admin: true, role: 'admin' }, api } as unknown as ReturnType<typeof useSession>);
  const screen = render(<ManageCommunicationsScreen />);
  await waitFor(() => expect(screen.getByText('teaching')).toBeTruthy());
  for (const label of ['New community', 'New group chat', 'Add', 'Edit this community']) expect(screen.getByText(label)).toBeTruthy();
  expect(screen.getByLabelText(`Remove ${demoUser.full_name} (${demoUser.email})`)).toBeTruthy();
});

function withFontScale(fontScale: number, run: () => Promise<void>) {
  const window = Dimensions.get('window');
  Dimensions.set({ window: { ...window, fontScale }, screen: { ...Dimensions.get('screen'), fontScale } });
  return run().finally(() => Dimensions.set({ window, screen: Dimensions.get('screen') }));
}

it.each([
  { fontScale: 1, flexDirection: 'row' },
  { fontScale: 3.57, flexDirection: 'column' },
] as const)('scrolls the capped communication settings header with its lists and lays out its actions as a $flexDirection at font scale $fontScale', ({ fontScale, flexDirection }) => withFontScale(fontScale, async () => {
  jest.mocked(useSession).mockReturnValue({ user: { ...demoUser, is_staff: true, is_admin: true, role: 'admin' }, api } as unknown as ReturnType<typeof useSession>);
  const screen = render(<ManageCommunicationsScreen />);
  // The header is inside the scroll view from the first frame, so even the loading state can scroll past it.
  const scroll = screen.getByTestId('manage-communications-scroll');
  const heading = within(scroll).getByRole('header', { name: 'Communication settings' });
  expect(heading.props.maxFontSizeMultiplier).toBe(fontScaleLimits.display);
  // At large text the hero drops to the title size so "Communication" fits a small phone without breaking mid-word.
  expect(heading).toHaveStyle({ fontSize: fontScale >= 1.5 ? typography.title.fontSize : 28 });
  expect(within(scroll).getByText('STAFF CONTROLS').props.maxFontSizeMultiplier).toBe(fontScaleLimits.utility);
  expect(within(scroll).getByLabelText('Switch cohort or community')).toBeTruthy();
  await waitFor(() => expect(within(scroll).getByText('teaching')).toBeTruthy());
  expect(screen.getByTestId('manage-communications-actions')).toHaveStyle({ flexDirection });
  for (const label of ['New community', 'New group chat']) expect(screen.getByText(label).props.maxFontSizeMultiplier).toBe(fontScaleLimits.utility);
}));

it.each([
  { fontScale: 1, flexDirection: 'row' },
  { fontScale: 3.57, flexDirection: 'column' },
] as const)('puts the staff-only switch under its label as a $flexDirection at font scale $fontScale', ({ fontScale, flexDirection }) => withFontScale(fontScale, async () => {
  workspace = { ...community, workspace_type: 'cohort', cohort_id: 4, can_manage: false };
  const screen = render(<ManageCommunicationsScreen />);
  await waitFor(() => expect(screen.getByText('New group chat')).toBeTruthy());
  fireEvent.press(screen.getByLabelText('Edit teaching'));
  expect(screen.getByTestId('staff-only-toggle-row')).toHaveStyle({ flexDirection });
  expect(screen.getByText('Staff-only group chat').props.maxFontSizeMultiplier).toBe(fontScaleLimits.content);
  expect(screen.getByRole('switch', { name: 'Staff-only group chat' })).toBeTruthy();
  expect(screen.getByText('Archive group chat').props.maxFontSizeMultiplier).toBe(fontScaleLimits.utility);
}));

it.each([false, true])('gates reader edit and schedule controls by admin session (%s)', (admin) => {
  jest.mocked(useSession).mockReturnValue({ user: { ...demoUser, is_staff: true, is_admin: admin, role: admin ? 'admin' : 'instructor' }, api } as unknown as ReturnType<typeof useSession>);
  jest.mocked(useQuery).mockReturnValue({ data: { lesson: { ...demoLesson, cohort_id: undefined, module_id: demoStaffCurriculum.modules[0].id }, curriculum: demoStaffCurriculum }, isPending: false } as unknown as ReturnType<typeof useQuery>);
  const screen = render(<LessonScreen />);
  expect(Boolean(screen.queryByLabelText('Edit lesson'))).toBe(admin);
  expect(Boolean(screen.queryByLabelText('Open lesson schedule and status'))).toBe(admin);
  expect(screen.getByText('CURRICULUM PREVIEW')).toBeTruthy();
});

beforeEach(() => jest.useFakeTimers({ doNotFake: ['performance'] }));
afterEach(() => {
  cleanup();
  jest.clearAllTimers();
  jest.useRealTimers();
});

it('distinguishes same-name management rows and removal controls by email', async () => {
  jest.mocked(useSession).mockReturnValue({ user: { ...demoUser, is_staff: true, is_admin: true, role: 'admin' }, api } as unknown as ReturnType<typeof useSession>);
  workspace = { ...community, members: [community.members[0], { ...community.members[0], id: 100, email: 'other@example.com' }] };
  const screen = render(<ManageCommunicationsScreen />);
  await screen.findByText('other@example.com');
  expect(screen.getByLabelText(`Remove ${demoUser.full_name} (${demoUser.email})`)).toBeTruthy();
  expect(screen.getByLabelText(`Remove ${demoUser.full_name} (other@example.com)`)).toBeTruthy();
});

it('shows emails for duplicate names in the add-member picker', async () => {
  jest.mocked(useSession).mockReturnValue({ user: { ...demoUser, is_staff: true, is_admin: true, role: 'admin' }, api } as unknown as ReturnType<typeof useSession>);
  api.users.mockResolvedValueOnce({ users: [{ ...demoUser, id: 101, email: 'first@example.com' }, { ...demoUser, id: 102, email: 'second@example.com' }] });
  const screen = render(<ManageCommunicationsScreen />);
  await screen.findByText('teaching');
  fireEvent.press(screen.getByText('Add'));
  expect(screen.getByLabelText(`Select ${demoUser.full_name}, first@example.com`)).toBeTruthy();
  expect(screen.getByLabelText(`Select ${demoUser.full_name}, second@example.com`)).toBeTruthy();
});
