import { Linking, RefreshControl } from 'react-native';
import { SUPPORT_EMAIL } from '@/lib/config';
import { fireEvent, render, waitFor } from '@testing-library/react-native';
import type { StudentDashboard, WeeklyPlan } from '@/lib/types';
import { demoDashboard } from '@/lib/demo-learning';
import { booking, cohort as meetingCohort } from '@/lib/meeting-test-fixtures';
import type { PrivateMeetingsResponse } from '@/lib/private-meetings';
import { configureSchoolTime } from '@/lib/school-time';

jest.mock('@react-native-async-storage/async-storage', () => jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'));

const mockPush = jest.fn();
const mockCreateDm = jest.fn();
const mockRefreshAttendance = jest.fn(async () => undefined);
const mockAlert = jest.fn();
jest.mock('@/lib/alerts', () => ({ themedAlert: { alert: (...args: unknown[]) => mockAlert(...args) } }));
let mockWeeklyPlan: WeeklyPlan | null = null;
let mockMeetings: PrivateMeetingsResponse | undefined;
const mockDashboard: StudentDashboard = {
  ...demoDashboard,
  overall_progress: { completed: 0, total: 1, percentage: 0 },
  modules: [{
    ...demoDashboard.modules![0], id: 901, name: 'Individual assignments',
    assigned: false, unlocked: false, available: true,
    total_blocks: 1, completed_blocks: 0, progress_percentage: 0,
    lessons: [{ ...demoDashboard.modules![0].lessons[0], id: 902, title: 'Individually assigned lesson', available: true, total_blocks: 1, completed_blocks: 0, completed: false }],
  }],
  continue_lesson: { id: 902, title: 'Individually assigned lesson' },
  action_items: [], recently_graded: [],
};
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => (name === '__esModule' ? false : () => null) }));
jest.mock('expo-router', () => ({ useRouter: () => ({ push: mockPush }) }));
jest.mock('@tanstack/react-query', () => ({ useMutation: () => ({ mutate: jest.fn(), isPending: false }), useIsFetching: () => 0, useQueryClient: () => ({ refetchQueries: mockRefreshAttendance }), useQuery: ({ queryKey, enabled }: { queryKey: unknown[]; enabled: boolean }) => ({ data: queryKey[3] === 'dashboard' ? { dashboard: mockDashboard } : queryKey[3] === 'private-meetings' ? (enabled ? mockMeetings : undefined) : mockWeeklyPlan ? { weekly_plan: mockWeeklyPlan } : undefined, refetch: jest.fn(), isPending: false, isRefetching: false }) }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: false }) }));
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ api: { createCohortDm: mockCreateDm }, user: { id: 1, is_staff: false }, schoolScope: 'school-1', enrollments: [] }) }));
jest.mock('@/providers/cohort-provider', () => ({ useCohort: () => ({ selectedCohortId: 1, refresh: async () => undefined }) }));
jest.mock('@/components/cohort-switcher', () => ({ CohortSwitcher: () => null }));
jest.mock('@/components/staff-curriculum', () => ({ StaffCurriculumLibrary: () => null }));
jest.mock('@/lib/external-links', () => ({ openAuthenticatedWebPage: jest.fn(), openExternalPage: jest.fn() }));
jest.mock('@/lib/analytics', () => ({ captureProductEvent: jest.fn() }));

// eslint-disable-next-line import/first
import LearnScreen from '../../app/(app)/(tabs)/learn';
// eslint-disable-next-line import/first
import TodayScreen from '../../app/(app)/(tabs)/index';

const initialCohort = mockDashboard.cohort;
const initialModules = mockDashboard.modules;
beforeEach(() => { mockPush.mockClear(); mockCreateDm.mockReset(); mockAlert.mockClear(); mockWeeklyPlan = null; mockMeetings = undefined; mockDashboard.action_items = []; mockDashboard.modules = initialModules; mockDashboard.enrollment_status = 'active'; mockDashboard.personal_plan = null; mockDashboard.cohort = initialCohort; mockDashboard.private_meetings_enabled = false; mockDashboard.has_upcoming_private_meeting = false; });
it('native Learn renders and opens a lesson-only parent module using projected counts', () => {
  const screen = render(<LearnScreen />);
  expect(screen.getByText('0 of 1 lessons')).toBeTruthy();
  fireEvent.press(screen.getByLabelText('Open Individual assignments'));
  expect(mockPush).toHaveBeenCalledWith({ pathname: '/module/[id]', params: { id: '901', cohort_id: '1' } });
});

it('native Learn pulls the current learner and cohort attendance query on refresh', () => {
  mockRefreshAttendance.mockClear();
  const screen = render(<LearnScreen />);
  fireEvent(screen.UNSAFE_getByType(RefreshControl), 'refresh');
  expect(mockRefreshAttendance).toHaveBeenCalledWith({ queryKey: ['learner-attendance', 1, 'school-1', 1], exact: true, type: 'active' });
});
it('native Learn names each module type for learners, never the stored value', () => {
  mockDashboard.modules = [{ ...initialModules![0], id: 903, name: 'Python Fundamentals', module_type: 'workshop' }, { ...initialModules![0], id: 904, name: 'Week one', module_type: 'live_class' }];
  const screen = render(<LearnScreen />);
  expect(screen.getByText('Focused course')).toBeTruthy();
  expect(screen.getByText('Live class')).toBeTruthy();
  expect(screen.queryByText('workshop')).toBeNull();
  expect(screen.queryByText('live_class')).toBeNull();
});
it('native Today offers the individually assigned next lesson instead of an empty-course state', () => {
  const screen = render(<TodayScreen />);
  expect(screen.queryByText('Your course is getting ready')).toBeNull();
  fireEvent.press(screen.getByLabelText('Continue Individually assigned lesson'));
  expect(mockPush).toHaveBeenCalledWith('/lesson/902');
});

it('keeps dashboard redos visible when a self-paced overview has no redo projection', () => {
  mockWeeklyPlan = { enrolled: true, mode: 'library', plan_kind: 'self_paced', course_overview: { course_name: 'Python Course', next_lesson: null }, cohort: { id: 1, name: 'Python' }, timezone: 'Pacific/Guam', redos: [] };
  mockDashboard.action_items = [{ type: 'redo', submission_id: 7, content_block_id: 5, cohort_id: 1, lesson_id: 902, lesson_title: 'Revisit decisions', content_block_title: 'Fix the zero case', feedback: 'Include zero.' }];
  const screen = render(<TodayScreen />);
  expect(screen.getByText('Python Course')).toBeTruthy();
  expect(screen.getByText('Feedback to act on')).toBeTruthy();
  fireEvent.press(screen.getByLabelText('Open redo for Revisit decisions'));
  expect(mockPush).toHaveBeenCalledWith('/lesson/902?cohort_id=1&block_id=5');
});

it('keeps the self-paced course overview available before lessons are assigned', () => {
  const previousModules = mockDashboard.modules;
  mockDashboard.modules = [];
  mockWeeklyPlan = { enrolled: true, mode: 'library', plan_kind: 'self_paced', course_overview: { course_name: 'Python Course', next_lesson: null }, cohort: { id: 1, name: 'Python' }, timezone: 'Pacific/Guam', redos: [] };
  const screen = render(<TodayScreen />);
  expect(screen.getByText('Python Course')).toBeTruthy();
  expect(screen.queryByText('Message your instructor')).toBeNull();
  expect(screen.queryByText('Alumni learning library')).toBeNull();
  mockDashboard.modules = previousModules;
});

it('shows paused enrollment and saved work instead of an active next task', () => {
  mockDashboard.enrollment_status = 'paused';
  mockDashboard.paused_since = '2026-11-14';
  const screen = render(<TodayScreen />);
  expect(screen.getByText(/Your enrollment is paused/)).toBeTruthy();
  expect(screen.getByText('Ask about resuming')).toBeTruthy();
  expect(screen.queryByText('Course progress')).toBeNull();
  mockDashboard.enrollment_status = 'active';
});

it('gives a paused learner the server next step to read, without promising they can hand in work', () => {
  mockDashboard.enrollment_status = 'paused';
  const screen = render(<TodayScreen />);
  expect(screen.getByText(/can’t hand in work while paused/)).toBeTruthy();
  fireEvent.press(screen.getByLabelText('Read Individually assigned lesson'));
  expect(mockPush).toHaveBeenCalledWith('/lesson/902');
  expect(screen.queryByText(/resubmit|submit your/i)).toBeNull();
});

it('starts an alumni library without a course progress percentage', () => {
  mockDashboard.cohort = { ...mockDashboard.cohort!, cohort_type: 'alumni' };
  const screen = render(<TodayScreen />);
  expect(screen.getByText('Continue Individually assigned lesson')).toBeTruthy();
  expect(screen.queryByText('Course progress')).toBeNull();
});

it('reports staff DM failure and offers configured email support', async () => {
  mockDashboard.enrollment_status = 'paused';
  mockDashboard.support_instructor_id = 7;
  mockCreateDm.mockRejectedValueOnce(new Error('offline'));
  const screen = render(<TodayScreen />);
  fireEvent.press(screen.getByText('Ask about resuming'));
  await waitFor(() => expect(mockAlert).toHaveBeenCalledWith('Could not message staff', expect.stringContaining('email'), expect.arrayContaining([expect.objectContaining({ text: 'Email support' })])));
  expect(mockCreateDm).toHaveBeenCalledWith(initialCohort!.id, [7]);
  expect(mockPush).not.toHaveBeenCalled();
});

it('keeps alumni with a personal plan in the learning flow', () => {
  mockDashboard.cohort = { ...initialCohort!, cohort_type: 'alumni' };
  mockDashboard.personal_plan = { title: 'Personal plan', description: null, target_date: null, next_check_in_on: null, updated_at: '2026-11-14', required_count: 1, completed_count: 0, awaiting_review_count: 0, milestones: [], next_lesson: null, requirement_changes: [] };
  const screen = render(<TodayScreen />);
  expect(screen.queryByText('Recently added')).toBeNull();
  expect(screen.getByLabelText('Continue Individually assigned lesson')).toBeTruthy();
});

it('launches configured staff email with the native mail handler', async () => {
  const openEmail = jest.spyOn(Linking, 'openURL').mockResolvedValue(true);
  mockDashboard.enrollment_status = 'paused';
  mockDashboard.support_instructor_id = null;
  try {
    const screen = render(<TodayScreen />);
    fireEvent.press(screen.getByText('Ask about resuming'));
    await waitFor(() => expect(openEmail).toHaveBeenCalledWith(`mailto:${SUPPORT_EMAIL}`));
    expect(mockAlert).not.toHaveBeenCalled();
  } finally { openEmail.mockRestore(); }
});

it('shows an empty learning path when every assigned module has no lessons', () => {
  mockDashboard.modules = [{ ...initialModules![0], lessons: [] }];
  const screen = render(<LearnScreen />);
  expect(screen.getByText('0 modules')).toBeTruthy();
  expect(screen.getByText('No modules are assigned yet.')).toBeTruthy();
});

it('reports a rejected native email launch when no support instructor is available', async () => {
  const openEmail = jest.spyOn(Linking, 'openURL').mockRejectedValueOnce(new Error('No mail app'));
  mockDashboard.enrollment_status = 'paused';
  mockDashboard.support_instructor_id = null;
  try {
    const screen = render(<TodayScreen />);
    fireEvent.press(screen.getByText('Ask about resuming'));
    await waitFor(() => expect(mockAlert).toHaveBeenCalledWith('Could not message staff', expect.stringContaining(SUPPORT_EMAIL), expect.any(Array)));
    expect(openEmail).toHaveBeenCalledWith(`mailto:${SUPPORT_EMAIL}`);
    expect(mockCreateDm).not.toHaveBeenCalled();
    expect(mockPush).not.toHaveBeenCalled();
  } finally { openEmail.mockRestore(); }
});

it('explains the pause cutoff when all remaining module lessons are hidden', () => {
  mockDashboard.enrollment_status = 'paused';
  mockDashboard.modules = [{ ...initialModules![0], lessons: [] }];
  const screen = render(<LearnScreen />);
  expect(screen.getByText('0 modules')).toBeTruthy();
  expect(screen.queryByLabelText('Open Individual assignments')).toBeNull();
  expect(screen.getByText('Only content from before your pause is shown here. Newer content opens when your enrollment resumes.')).toBeTruthy();
  expect(screen.queryByText('No modules are assigned yet.')).toBeNull();
});

it('opens the registered conversation route after creating the paused staff DM', async () => {
  mockDashboard.enrollment_status = 'paused';
  mockDashboard.support_instructor_id = 7;
  mockCreateDm.mockResolvedValueOnce({ direct_conversation: { id: 42 } });
  const screen = render(<TodayScreen />);
  fireEvent.press(screen.getByText('Ask about resuming'));
  await waitFor(() => expect(mockPush).toHaveBeenCalledWith('/conversation/dm/42'));
  expect(mockCreateDm).toHaveBeenCalledWith(initialCohort!.id, [7]);
  expect(mockAlert).not.toHaveBeenCalled();
});

it('omits the pause date for a historical pause with no known timestamp', () => {
  mockDashboard.enrollment_status = 'paused';
  mockDashboard.paused_since = null;
  const screen = render(<TodayScreen />);
  expect(screen.getByText('Your enrollment is paused. Your work is saved.')).toBeTruthy();
});
it('native Today uses the redesigned student_today when the server supplies it', () => {
  const tree = () => { const screen = render(<TodayScreen />); const json = JSON.stringify(screen.toJSON(), (key, value) => (key === 'refreshControl' || typeof value === 'function' ? undefined : value)); screen.unmount(); return json; };
  const before = tree();
  mockDashboard.cohort = { ...initialCohort!, features: { ...(initialCohort?.features || {}), student_experience_v2: true } };
  Object.assign(mockDashboard, { student_today: { mode: 'program', needs_you: { count: 1, items: [] }, waiting: { count: 0, items: [] } } });
  const withToday = tree();
  delete (mockDashboard as { student_today?: unknown }).student_today;
  expect(withToday).toContain('Needs you');
  expect(withToday).toContain('My work');
  expect(before).toContain('Individually assigned lesson');
});

it('shows a browsing library with lesson links and hides progress for alumni', () => {
  mockDashboard.cohort = { ...initialCohort!, cohort_type: 'alumni' };
  const screen = render(<LearnScreen />);
  expect(screen.getByText('Alumni library')).toBeTruthy();
  expect(screen.queryByRole('progressbar')).toBeNull();
  expect(screen.queryByText('0 of 1 lessons')).toBeNull();
  expect(screen.getByLabelText('Open Individual assignments')).toBeTruthy();
});

it('preserves the learning path for alumni with an active personal plan', () => {
  mockDashboard.cohort = { ...initialCohort!, cohort_type: 'alumni' };
  mockDashboard.personal_plan = { title: 'Catch-up plan', description: null, target_date: null, next_check_in_on: null, updated_at: '2026-11-14', required_count: 1, completed_count: 0, awaiting_review_count: 0, milestones: [], next_lesson: null, requirement_changes: [] };
  const screen = render(<LearnScreen />);
  expect(screen.getByText('Learning path')).toBeTruthy();
  expect(screen.getByText('0 of 1 lessons')).toBeTruthy();
  expect(screen.queryByText('Alumni library')).toBeNull();
});

it('shows duration-neutral meetings entry on Today with cohort scope and hides it when paused or disabled', () => {
  mockDashboard.private_meetings_enabled = true;
  const screen = render(<TodayScreen />);
  expect(screen.queryByText(/60-minute|Zoom hour/i)).toBeNull();
  fireEvent.press(screen.getByTestId('book-private-hour'));
  expect(mockPush).toHaveBeenCalledWith(`/meetings?cohort_id=${initialCohort!.id}`);
  screen.unmount();

  mockDashboard.enrollment_status = 'paused';
  const pausedScreen = render(<TodayScreen />);
  expect(pausedScreen.queryByTestId('book-private-hour')).toBeNull();
  pausedScreen.unmount();

  mockDashboard.enrollment_status = 'active';
  mockDashboard.private_meetings_enabled = false;
  mockDashboard.has_upcoming_private_meeting = false;
  const disabledScreen = render(<TodayScreen />);
  expect(disabledScreen.queryByTestId('book-private-hour')).toBeNull();
  disabledScreen.unmount();

  mockPush.mockClear();
  mockDashboard.has_upcoming_private_meeting = true;
  const upcomingScreen = render(<TodayScreen />);
  expect(upcomingScreen.getByText('Your scheduled meeting')).toBeTruthy();
  fireEvent.press(upcomingScreen.getByTestId('book-private-hour'));
  expect(mockPush).toHaveBeenCalledWith(`/meetings?cohort_id=${initialCohort!.id}`);
  upcomingScreen.unmount();
  mockDashboard.has_upcoming_private_meeting = false;
});

it.each([
  [true, 'Pacific/Guam', 'Wed, Dec 2, 6:00 AM ChST'],
  [false, undefined, 'Wed 6:00 AM your time · Tue 2:00 PM class time (CT)'],
])('shows the booked time with booking enabled=%s and meeting time zone=%s', (enabled, timezone, expectedTime) => {
  const clock = jest.spyOn(Date, 'now').mockReturnValue(Date.parse('2026-11-30T12:00:00Z'));
  configureSchoolTime({ time_zone: 'America/Chicago', time_zone_label: 'CT' });
  mockDashboard.private_meetings_enabled = enabled;
  mockDashboard.has_upcoming_private_meeting = true;
  const cohortId = initialCohort!.id;
  const confirmed = { ...booking, cohort_id: cohortId, starts_at: '2026-12-01T20:00:00Z', ends_at: '2026-12-01T20:30:00Z' };
  mockMeetings = { cohorts: [
    { ...meetingCohort, id: 999, bookings: [{ ...confirmed, id: 99, cohort_id: 999 }] },
    { ...meetingCohort, id: cohortId, timezone, bookings: [
      { ...confirmed, id: 5, status: 'canceled', starts_at: '2026-12-01T19:00:00Z' },
      { ...confirmed, id: 6, starts_at: '2026-12-02T20:00:00Z', ends_at: '2026-12-02T20:30:00Z' },
      confirmed,
    ] },
  ] };
  try {
    const screen = render(<TodayScreen />);
    expect(screen.getByText('Your scheduled meeting')).toBeTruthy();
    expect(screen.getByText(expectedTime)).toBeTruthy();
    expect(screen.queryByText('Book your weekly meeting')).toBeNull();
    fireEvent.press(screen.getByTestId('book-private-hour'));
    expect(mockPush).toHaveBeenCalledWith(`/meetings?cohort_id=${cohortId}`);
  } finally {
    configureSchoolTime();
    clock.mockRestore();
  }
});
