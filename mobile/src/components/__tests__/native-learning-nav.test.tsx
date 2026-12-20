jest.mock('@/components/weekly-plan', () => ({ WeeklyPlanCard: () => null }));
import TodayScreen from '../../app/(app)/(tabs)/index';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { fireEvent, render, waitFor, within } from '@testing-library/react-native';
import { demoDashboard } from '@/lib/demo-learning';
import { demoHelpRequests, demoStudentProgress } from '@/lib/demo-staff';
import { useCsgAuth } from '@/providers/auth-provider';
import { useCohort } from '@/providers/cohort-provider';
import { useSession } from '@/providers/session-provider';
import { openExternalPage, openAuthenticatedWebPage } from '@/lib/external-links';

const mockPush = jest.fn();
const mockSetParams = jest.fn();
let mockParams: Record<string, string> = {};
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? true : () => null }));
jest.mock('expo-router', () => ({ usePathname: () => '/', useRouter: () => ({ canGoBack: () => false, push: mockPush, back: jest.fn(), setParams: mockSetParams }), useLocalSearchParams: () => mockParams }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: jest.fn() }));
jest.mock('@/providers/session-provider', () => ({ useSession: jest.fn() }));
jest.mock('@/providers/cohort-provider', () => ({ useCohort: jest.fn() }));
jest.mock('@/components/native-video-player', () => ({ NativeVideoPlayer: () => null }));
jest.mock('@/components/in-app-media-player', () => ({ InAppMediaPlayer: () => null }));
jest.mock('@/components/contextual-help', () => ({ ContextualHelp: () => null }));
jest.mock('@/components/cohort-switcher', () => ({ CohortSwitcher: () => null }));
jest.mock('@/components/staff-curriculum', () => ({ StaffCurriculumLibrary: () => null }));
jest.mock('@/lib/external-links', () => ({ openAuthenticatedWebPage: jest.fn(), openExternalPage: jest.fn() }));
// eslint-disable-next-line import/first
import ModuleScreen from '../../app/(app)/module/[id]';
// eslint-disable-next-line import/first
import LearnScreen from '../../app/(app)/(tabs)/learn';
// eslint-disable-next-line import/first
import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';
// eslint-disable-next-line import/first
import StaffStudentScreen from '../../app/(app)/staff/student/[id]';
// eslint-disable-next-line import/first
import ActivityScreen from '../../app/(app)/activity';
// eslint-disable-next-line import/first
import RecordingDetailScreen from '../../app/(app)/recording/[id]';

let client: QueryClient;
let selected = 4;
let loading = false;
const dashboard = jest.fn();
const submissions = jest.fn();
const studentProgress = jest.fn();
const activityEvents = jest.fn();
const recordings = jest.fn();
const recordingProgress = jest.fn();
const lessonVideoProgress = jest.fn();
const supportQueue = jest.fn();
const helpRequests = jest.fn();
const moduleFixture = demoDashboard.modules![0];
const openLesson = { ...moduleFixture.lessons[0], id: 77, title: 'Find arrays', available: true, completed: false };
const lockedLesson = { ...openLesson, id: 78, title: 'Find locked arrays', available: false, unlock_date: '2026-12-01' };
const progress = { ...demoStudentProgress, cohort: { ...demoStudentProgress.cohort, id: 4 }, modules: [{ ...demoStudentProgress.modules[0], lessons: [{ ...demoStudentProgress.modules[0].lessons[0], blocks: [{ id: 700 }] }] }] };
function mount(element: React.ReactElement) { return render(<QueryClientProvider client={client}>{element}</QueryClientProvider>); }
function session(staff = false, admin = false) {
  jest.mocked(useSession).mockReturnValue({ user: { id: 1, is_staff: staff, is_admin: admin }, enrollments: [], api: { weeklyPlan: jest.fn().mockResolvedValue({ weekly_plan: null }), createCohortDm: jest.fn().mockResolvedValue({ direct_conversation: { id: 77 } }), helpRequests, dashboard, submissions, studentProgress, activityEvents, recordings, studentRecordingProgress: recordingProgress, studentLessonVideoProgress: lessonVideoProgress, supportQueue } } as unknown as ReturnType<typeof useSession>);
}
beforeEach(() => {
  jest.clearAllMocks();
  client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity } } });
  selected = 4; loading = false;
  mockParams = { id: String(moduleFixture.id) };
  jest.mocked(useCsgAuth).mockReturnValue({ demo: false } as ReturnType<typeof useCsgAuth>);
  jest.mocked(useCohort).mockImplementation(() => ({ cohorts: [4, 9, 12].map(id => ({ id })), selectedCohortId: loading ? null : selected, selectedCohort: { id: selected, name: `Cohort ${selected}`, cohort_type: 'bootcamp' }, loading, error: null, refresh: jest.fn() }) as unknown as ReturnType<typeof useCohort>);
  dashboard.mockImplementation(async (_signal, cohort) => ({ dashboard: { ...demoDashboard, cohort: { ...demoDashboard.cohort, id: cohort, name: `Cohort ${cohort}` }, modules: [{ ...moduleFixture, name: `Module ${cohort}`, lessons: [openLesson, lockedLesson] }] } }));
  studentProgress.mockResolvedValue(progress);
  submissions.mockResolvedValue({ submissions: [] });
  helpRequests.mockResolvedValue({ help_requests: [] });
  recordingProgress.mockResolvedValue({ watch_progresses: [] });
  lessonVideoProgress.mockResolvedValue({ lesson_videos: [] });
  supportQueue.mockResolvedValue({ support_queue: { interventions: [] } });
  activityEvents.mockResolvedValue({ activity_events: [], next_before_id: null });
  session();
});
afterEach(() => client.clear());

test('module waits for initialization, switches same-curriculum cohorts, and preserves lesson context', async () => {
  loading = true;
  const screen = mount(<ModuleScreen />);
  expect(dashboard).not.toHaveBeenCalled();
  loading = false;
  screen.rerender(<QueryClientProvider client={client}><ModuleScreen /></QueryClientProvider>);
  await screen.findAllByText('Module 4');
  expect(dashboard).toHaveBeenCalledWith(expect.anything(), 4);
  selected = 9;
  screen.rerender(<QueryClientProvider client={client}><ModuleScreen /></QueryClientProvider>);
  await screen.findAllByText('Module 9');
  expect(screen.queryByText('Module 4')).toBeNull();
  fireEvent.press(screen.getByRole('button', { name: 'Open Find arrays' }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/lesson/[id]', params: { id: '77', cohort_id: '9' } });
  expect(screen.queryByRole('button', { name: 'Find locked arrays is locked' })).toBeNull();
  expect(dashboard.mock.calls.every(([, cohort]) => cohort === 4 || cohort === 9)).toBe(true);
});
test('module opened from an explicit completed enrollment keeps that cohort', async () => {
  mockParams.cohort_id = '12';
  const screen = mount(<ModuleScreen />);
  await screen.findAllByText('Module 12');
  expect(dashboard).toHaveBeenCalledWith(expect.anything(), 12);
});
test('Learn search stays clear of the keyboard, and results open with one tap while it is up', async () => {
  const screen = mount(<LearnScreen />);
  await screen.findAllByText('Module 4');
  const scroll = expectKeptAboveKeyboard(screen.getByLabelText('Search lessons'));
  expect({ insets: scroll.props.automaticallyAdjustKeyboardInsets, taps: scroll.props.keyboardShouldPersistTaps }).toEqual({ insets: true, taps: 'handled' });
});

test('Learn search shows matching lesson breadcrumbs/status and locked matches, then restores module browsing', async () => {
  loading = true;
  const screen = mount(<LearnScreen />);
  expect(dashboard).not.toHaveBeenCalled();
  loading = false;
  screen.rerender(<QueryClientProvider client={client}><LearnScreen /></QueryClientProvider>);
  await screen.findAllByText('Module 4');
  expect(screen.queryByText('Find arrays')).toBeNull();
  fireEvent.changeText(screen.getByLabelText('Search lessons'), 'arrays');
  expect(screen.getByText('Find arrays')).toBeTruthy();
  expect(screen.getByText('Find locked arrays')).toBeTruthy();
  expect(screen.getAllByText('Module 4')).toHaveLength(2);
  expect(screen.getByText('Available to open')).toBeTruthy();
  expect(screen.queryByRole('button', { name: 'Find locked arrays is locked' })).toBeNull();
  fireEvent.press(screen.getByRole('button', { name: 'Open Find arrays' }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/lesson/[id]', params: { id: '77', cohort_id: '4' } });
  selected = 9;
  screen.rerender(<QueryClientProvider client={client}><LearnScreen /></QueryClientProvider>);
  await screen.findAllByText('Module 9');
  expect(screen.queryByText('Module 4')).toBeNull();
  fireEvent.changeText(screen.getByLabelText('Search lessons'), 'not present');
  expect(screen.getByText('No lessons match that search.')).toBeTruthy();
  fireEvent.changeText(screen.getByLabelText('Search lessons'), '');
  fireEvent.press(screen.getByRole('button', { name: 'Open Module 9' }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/module/[id]', params: { id: String(moduleFixture.id), cohort_id: '9' } });
});
test('Learn shows the effective submission close from the course outline', async () => {
  const current = jest.mocked(useSession).getMockImplementation()!();
  const lesson = {
    id: 77, title: 'Find arrays', number: 1, status: 'open', available: true,
    submission_window: { week_number: 1, submissions_close_at: '2027-03-17T07:00:00Z', submissions_closed: false, status: 'scheduled' },
  };
  const outline = {
    mode: 'program', lesson_count: 1, filters: { todo: 1, redo: 0 },
    next_lesson: { ...lesson, group_key: 'm1-1' }, current_group_key: 'm1-1',
    modules: [{ id: 1, name: 'Arrays', groups: [{ key: 'm1-1', current: true, available: true, lessons: [lesson] }] }],
  };
  Object.assign(current.api, { courseOutline: jest.fn().mockResolvedValue({ outline }) });
  const screen = mount(<LearnScreen />);
  await screen.findByText('Submission deadline: Mar 17, 2027, 5:00 PM ChST');
  fireEvent.press(screen.getByRole('button', { name: 'Open Find arrays' }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/lesson/[id]', params: { id: '77', cohort_id: '4' } });
});
test('Learn only opens modules that the effective release has made available', async () => {
  dashboard.mockResolvedValue({ dashboard: {
    ...demoDashboard,
    modules: [
      { ...moduleFixture, name: 'Holiday-shifted module', available: false, unlocked: false, lessons: [lockedLesson] },
      { ...moduleFixture, id: 91, name: 'Released module', available: true, unlocked: true, lessons: [openLesson] },
    ],
  } });
  const screen = mount(<LearnScreen />);
  await screen.findByText('Holiday-shifted module');
  expect(screen.queryByRole('button', { name: 'Open Holiday-shifted module' })).toBeNull();
  fireEvent.press(screen.getByText('Holiday-shifted module'));
  expect(mockPush).not.toHaveBeenCalled();
  fireEvent.press(screen.getByRole('button', { name: 'Open Released module' }));
  expect(mockPush).toHaveBeenCalledWith({ pathname: '/module/[id]', params: { id: '91', cohort_id: '4' } });
});
test('Student Health scopes submissions by resolved cohort and carries it into review and activity', async () => {
  session(true); mockParams = { id: String(progress.user.id) };
  submissions.mockImplementation(async ({ cohort_id }) => ({ submissions: cohort_id === 4 ? [{ id: 800, user_id: progress.user.id, content_block_id: 700, content_block_title: 'Arrays exercise', lesson_title: 'Arrays', grade: null, num_submissions: 1 }] : [{ id: 999, content_block_id: 700, content_block_title: 'Other enrollment work', grade: null, num_submissions: 1 }] }));
  const screen = mount(<StaffStudentScreen />);
  await screen.findByRole('button', { name: 'Review Arrays exercise' });
  expect(submissions).toHaveBeenCalledWith({ user_id: progress.user.id, cohort_id: 4 }, expect.anything());
  expect(recordingProgress).toHaveBeenCalledWith(progress.user.id, 4, expect.anything());
  expect(screen.queryByText('Other enrollment work')).toBeNull();
  fireEvent.press(screen.getByRole('button', { name: 'Review Arrays exercise' }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/staff/submission/[id]', params: { id: '800', cohort_id: '4', student_id: String(progress.user.id) } });
  fireEvent.press(screen.getByRole('button', { name: `Open activity history for ${progress.user.full_name}` }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/activity', params: { user_id: String(progress.user.id), cohort_id: '4', name: progress.user.full_name } });
});
test('Student Health shows per-section failures instead of false zero counts and retries', async () => {
  session(true); mockParams = { id: String(progress.user.id), cohort_id: '4' };
  submissions.mockRejectedValueOnce(new Error('Submission service offline'));
  recordingProgress.mockRejectedValueOnce(new Error('Player service offline'));
  supportQueue.mockRejectedValueOnce(new Error('Support offline'));
  const screen = mount(<StaffStudentScreen />);
  await screen.findByText('Submissions unavailable');
  expect(screen.getByText('Video activity unavailable')).toBeTruthy();
  expect(screen.getByText('Follow-up plans unavailable')).toBeTruthy();
  expect(screen.queryByText('Unavailable')).toBeNull(); // Shared summary still loaded even if detail history failed.
  fireEvent.press(screen.getAllByRole('button', { name: 'Try again' })[0]);
  await waitFor(() => expect(screen.queryByText('Submissions unavailable')).toBeNull(), { timeout: 5000 });
}, 15000);
const eventBase = { actor: { id: 1, name: 'Learner', role: 'student' }, subject_user_id: 1, cohort_id: 4, cohort_name: 'Cohort 4', record_type: 'ContentBlock', record_id: 700, evidence: 'server_record', created_at: '2026-10-22T00:00:00Z' };
test('Activity scopes categories/pages and opens exact records while retaining its filter', async () => {
  session(true); mockParams = { user_id: '20', cohort_id: '4', name: 'Learner' };
  const events = [
    { ...eventBase, id: 10, event_type: 'submission_created', record_label: 'Exercise', destination: { kind: 'submission', cohort_id: 4, student_id: 20, submission_id: 800 } },
    { ...eventBase, id: 9, event_type: 'video_started', record_label: 'Lesson clip', destination: { kind: 'lesson', destination_path: '/lessons/77?cohort_id=4#block-700', cohort_id: 4, student_id: 20, lesson_id: 77, content_block_id: 700 } },
    { ...eventBase, id: 8, event_type: 'recording_started', record_label: 'Class video', destination: { kind: 'recording', destination_path: '/recordings?cohort_id=4&recording=91', cohort_id: 4, student_id: 20, recording_id: 91 } },
    { ...eventBase, id: 7, event_type: 'account_signed_in', destination: null },
    { ...eventBase, id: 6, event_type: 'video_started', record_label: 'Deleted clip', destination: null },
  ];
  activityEvents.mockImplementation(async ({ before_id }) => ({ activity_events: before_id ? [] : events, next_before_id: before_id ? null : 6 }));
  const screen = mount(<ActivityScreen />);
  await screen.findByRole('button', { name: 'Open Exercise' });
  fireEvent.press(screen.getByRole('button', { name: 'Work' }));
  expect(mockSetParams).toHaveBeenCalledWith({ category: 'work' });
  await waitFor(() => expect(activityEvents).toHaveBeenLastCalledWith({ user_id: 20, cohort_id: 4, category: 'work', before_id: undefined }, expect.anything()));
  await screen.findByRole('button', { name: 'Open Exercise' });
  fireEvent.press(screen.getByRole('button', { name: 'Open Exercise' }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/staff/submission/[id]', params: { id: '800', cohort_id: '4', student_id: '20' } });
  fireEvent.press(screen.getByRole('button', { name: 'Open Lesson clip' }));
  expect(mockPush).toHaveBeenLastCalledWith('/lesson/77?cohort_id=4&block_id=700');
  fireEvent.press(screen.getByRole('button', { name: 'Open Class video' }));
  expect(mockPush).toHaveBeenLastCalledWith('/recording/91?cohort_id=4');
  expect(screen.queryByRole('button', { name: /Signed in|Deleted clip/ })).toBeNull();
  fireEvent.press(screen.getByRole('button', { name: 'Show earlier activity' }));
  await waitFor(() => expect(activityEvents).toHaveBeenLastCalledWith({ user_id: 20, cohort_id: 4, category: 'work', before_id: 6 }, expect.anything()));
  await waitFor(() => expect(screen.queryByRole('button', { name: 'Show earlier activity' })).toBeNull(), { timeout: 5000 });
  expect(screen.getByRole('button', { name: 'Work' }).props.accessibilityState.selected).toBe(true);
}, 15000);

test('recording activity can load an explicitly routed past cohort without an unscoped library request', async () => {
  session(true); mockParams = { id: 'recording-91', cohort_id: '9' };
  recordings.mockResolvedValue({ items: [{ id: 91, item_key: 'recording-91', cohort_id: 9, cohort_name: 'Completed course', title: 'Past recording', source: 'youtube', url: 'https://youtu.be/abc123def45' }] });
  const screen = mount(<RecordingDetailScreen />);
  await screen.findByText('Past recording');
  expect(recordings).toHaveBeenCalledWith(expect.anything(), 9);
  expect(client.getQueryData(['learning', 'csg', 1, 'recordings', 9])).toBeTruthy();
  expect(client.getQueryData(['learning', 'csg', 1, 'recordings'])).toBeUndefined();
});


test('Learn and module show cached lessons with stale cohort context after an offline cold start', async () => {
  const { learningKeys } = jest.requireActual('@/lib/learning');
  client.setQueryData(learningKeys.dashboard(1, 4), { dashboard: { ...demoDashboard, modules: [{ ...moduleFixture, name: 'Saved module', lessons: [openLesson] }] } });
  dashboard.mockRejectedValue(new Error('Offline'));
  jest.mocked(useCohort).mockReturnValue({ cohorts: [{ id: 4 }], selectedCohortId: 4, selectedCohort: { id: 4, name: 'Saved cohort' }, loading: false, stale: true, error: 'Offline', refresh: jest.fn() } as unknown as ReturnType<typeof useCohort>);
  const screen = mount(<LearnScreen />);
  expect(screen.getByRole('button', { name: 'Open Saved module' })).toBeTruthy();
  screen.rerender(<QueryClientProvider client={client}><ModuleScreen /></QueryClientProvider>);
  expect(screen.getByRole('button', { name: 'Open Find arrays' })).toBeTruthy();
  await waitFor(() => expect(dashboard).toHaveBeenCalled());
});


test('module removes cached content after online cohort revalidation revokes access', () => {
  const { learningKeys } = jest.requireActual('@/lib/learning');
  mockParams = { id: String(moduleFixture.id), cohort_id: '4' };
  client.setQueryData(learningKeys.dashboard(1, 4), { dashboard: { ...demoDashboard, modules: [{ ...moduleFixture, name: 'Revoked module', lessons: [openLesson] }] } });
  jest.mocked(useCohort).mockReturnValue({ cohorts: [], selectedCohortId: null, loading: false, stale: false, error: null, refresh: jest.fn() } as unknown as ReturnType<typeof useCohort>);
  const screen = mount(<ModuleScreen />);
  expect(screen.queryByText('Revoked module')).toBeNull();
  expect(screen.queryByText('Find arrays')).toBeNull();
});

test('student health sends restart and advanced controls to enrollment Access', async () => {
  session(true, true);
  mockParams = { id: String(progress.user.id), cohort_id: '4' };
  const screen = mount(<StaffStudentScreen />);
  await screen.findByText('Need advanced controls?');
  jest.mocked(openAuthenticatedWebPage).mockResolvedValue(undefined);
  fireEvent.press(screen.getByRole('button', { name: `Open safe restart controls for ${progress.user.full_name}` }));
  expect(openAuthenticatedWebPage).toHaveBeenLastCalledWith(expect.anything(), `/admin/cohorts/4/students/${progress.user.id}/access`);
  fireEvent.press(screen.getByText('Need advanced controls?'));
  expect(openAuthenticatedWebPage).toHaveBeenLastCalledWith(expect.anything(), `/admin/cohorts/4/students/${progress.user.id}/access`);
});

test('Student Health excludes superseded redo and ungraded attempts from counts and action lists', async () => {
  session(true); mockParams = { id: String(progress.user.id), cohort_id: '4' };
  studentProgress.mockResolvedValue({ ...progress, status: { ...progress.status!, ungraded_count: 0, redo_count: 0, next_review_submission_id: null } });
  submissions.mockResolvedValue({ submissions: [
    { id: 800, latest_submission_id: 802, enrollment_id: 12, user_id: progress.user.id, content_block_id: 700, content_block_title: 'Old redo', grade: 'R' },
    { id: 801, latest_submission_id: 802, enrollment_id: 12, user_id: progress.user.id, content_block_id: 700, content_block_title: 'Old ungraded', grade: null },
    { id: 802, latest_submission_id: 802, enrollment_id: 12, user_id: progress.user.id, content_block_id: 700, content_block_title: 'Current passed', grade: 'A' },
  ] });
  const screen = mount(<StaffStudentScreen />);
  await screen.findByText('STUDENT HEALTH');
  await waitFor(() => expect(screen.queryByText('Loading student health')).toBeNull());
  await waitFor(() => expect(submissions).toHaveBeenCalled());
  expect(screen.queryByRole('button', { name: 'Review Old ungraded' })).toBeNull();
  expect(screen.queryByText('Old redo')).toBeNull();
  expect(within(screen.getByText('redo requested').parent!.parent!).getByText('0')).toBeTruthy();
});

test.each(['module', 'student'])('%s loading and failed states retain Back', async kind => {
  session(true);
  const request = kind === 'module' ? dashboard : studentProgress;
  request.mockImplementation(() => new Promise(() => {}));
  const Component = kind === 'module' ? ModuleScreen : StaffStudentScreen;
  const screen = mount(<Component />);
  expect(screen.getByRole('button', { name: /Back to/ })).toBeTruthy();
  request.mockRejectedValue(new Error('Synthetic network failure'));
  await client.resetQueries();
  await waitFor(() => expect(screen.getByText('Synthetic network failure')).toBeTruthy());
  expect(screen.getByRole('button', { name: /Back to/ })).toBeTruthy();
});

test('Today opens the exact instructor DM when the course has no lessons yet', async () => {
  dashboard.mockResolvedValue({ dashboard: { ...demoDashboard, modules: [], support_instructor_id: 12 } });
  const screen = mount(<TodayScreen />);
  fireEvent.press(await screen.findByRole('button', { name: 'Message your instructor' }));
  await waitFor(() => expect(mockPush).toHaveBeenCalledWith('/conversation/dm/77'));
  expect(useSession().api.createCohortDm).toHaveBeenCalledWith(demoDashboard.cohort!.id, [12]);
});
test('Student Health makes cohort and lesson rows navigable', async () => {
  session(true); mockParams = { id: String(progress.user.id) };
  const screen = mount(<StaffStudentScreen />);
  fireEvent.press(await screen.findByText(progress.cohort.name));
  expect(mockPush).toHaveBeenCalledWith(`/cohort/${progress.cohort.id}`);
  fireEvent.press(screen.getByText(progress.modules[0].lessons[0].title));
  expect(mockPush).toHaveBeenCalledWith(`/lesson/${progress.modules[0].lessons[0].id}?cohort_id=4`);
});

test('Student Health opens redo, help and GitHub records', async () => {
  session(true); mockParams = { id: String(progress.user.id) };
  helpRequests.mockResolvedValue({ help_requests: [{ ...demoHelpRequests[0], id: 90 }] });
  submissions.mockResolvedValue({ submissions: [{ id: 800, user_id: progress.user.id, content_block_id: 700, content_block_title: 'Retry exercise', lesson_title: 'Arrays', grade: 'R', num_submissions: 1 }] });
  jest.mocked(openExternalPage).mockResolvedValue(undefined);
  const screen = mount(<StaffStudentScreen />);
  fireEvent.press(await screen.findByRole('button', { name: 'Open redo: Arrays' }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/staff/submission/[id]', params: { id: '800', cohort_id: '4', student_id: String(progress.user.id) } });
  fireEvent.press(screen.getByRole('button', { name: `Open help: ${demoHelpRequests[0].context_label}` }));
  expect(mockPush).toHaveBeenLastCalledWith('/staff/support/90');
  expect(helpRequests).toHaveBeenCalledWith({ cohort_id: 4, student_id: progress.user.id }, expect.anything());
  fireEvent.press(screen.getByText(progress.user.github_username!));
  expect(openExternalPage).toHaveBeenCalledWith(`https://github.com/${encodeURIComponent(progress.user.github_username!)}`);
});

test('staff profile uses server counts, reasons and review target rather than recounting fetched submissions', async () => {
  session(true); mockParams = { id: String(progress.user.id), cohort_id: '4' };
  studentProgress.mockResolvedValue({ ...progress, modules: [{ ...progress.modules[0], completed_lessons: 99, total_lessons: 100 }], status: { label: 'Needs help', needs_attention: true, reasons: [{ code: 'review', label: 'Server review reason', since: null }], ungraded_count: 7, redo_count: 4, help_request_count: 2, active_intervention_count: 1, next_review_submission_id: 901 }, media_summary: { videos_completed: 8 }, enrollments: [{ id: 11, cohort_id: 4, cohort_name: 'First cohort', status: 'active' }, { id: 12, cohort_id: 9, cohort_name: 'Other cohort', status: 'paused' }] });
  const screen = mount(<StaffStudentScreen />);
  await screen.findByText('Why flagged');
  expect(screen.getByText('Server review reason')).toBeTruthy();
  expect(screen.getByText(/99\/100 lessons/)).toBeTruthy();
  expect(screen.getByText('7')).toBeTruthy();
  expect(screen.getByText('4')).toBeTruthy();
  expect(screen.getByText('8')).toBeTruthy();
  fireEvent.press(screen.getByRole('button', { name: 'Grade next' }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/staff/submission/[id]', params: { id: '901', cohort_id: '4', student_id: String(progress.user.id) } });
  expect(openAuthenticatedWebPage).not.toHaveBeenCalled();
  fireEvent.press(screen.getByRole('button', { name: 'Open Other cohort enrollment' }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/staff/student/[id]', params: { id: String(progress.user.id), cohort_id: '9' } });
  fireEvent.press(screen.getByRole('button', { name: 'Start follow-up plan' }));
  expect(screen.getByRole('button', { name: 'Create plan' })).toBeTruthy();
  expect(openAuthenticatedWebPage).not.toHaveBeenCalled();
});

test('staff keeps retained enrollment work visible when current curriculum block ids differ', async () => {
  session(true); mockParams = { id: String(progress.user.id), cohort_id: '4' };
  submissions.mockResolvedValue({ submissions: [{ id: 902, content_block_id: 9999, content_block_title: 'Retained enrollment work', lesson_title: 'Previous curriculum', grade: null, num_submissions: 1 }] });
  const screen = mount(<StaffStudentScreen />);
  await screen.findByRole('button', { name: 'Review Retained enrollment work' });
  fireEvent.press(screen.getByRole('button', { name: 'Review Retained enrollment work' }));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/staff/submission/[id]', params: { id: '902', cohort_id: '4', student_id: String(progress.user.id) } });
});

test.each([null, 'none', 'project'])('Today, Learn and the module agree on handed-in rows for %s', async review_offer => {
  const lesson = { ...openLesson, completed: true, learner_status: 'awaiting_review', submitted_without_review: review_offer === 'project' };
  const lessons = [lesson, { ...lesson, id: 79, title: 'Second', submitted_without_review: false }];
  dashboard.mockResolvedValue({ dashboard: {
    ...demoDashboard, review_offer, continue_lesson: null, action_items: [],
    recently_graded: [{ submission_id: 5, lesson_id: 78, lesson_title: 'Loops', grade: 'A' }],
    modules: [{ ...moduleFixture, lessons }],
  } });
  const home = mount(<TodayScreen />);
  await home.findByText(review_offer === 'project' ? 'Your instructor will review your project.'
    : review_offer === 'none' ? 'You’re caught up' : 'Your instructor is reviewing 2 pieces of work.');
  expect(home.getByText(review_offer ? /^Graded · / : /^Reviewed · /)).toBeTruthy();
  home.unmount();

  const submitted = review_offer === 'none' ? 2 : review_offer ? 1 : 0;
  const mod = mount(<ModuleScreen />);
  await mod.findByText('Second');
  expect(mod.queryAllByText('Submitted')).toHaveLength(submitted);
  expect(mod.queryAllByText('Waiting for review')).toHaveLength(2 - submitted);
  mod.unmount();

  const current = jest.mocked(useSession).getMockImplementation()!();
  const outline = {
    review_offer, mode: 'program', lesson_count: 2, filters: { todo: 0, redo: 0 }, current_group_key: 'g',
    modules: [{ id: 1, name: 'Practice', groups: [{ key: 'g', current: true, available: true,
      lessons: lessons.map((row, i) => ({ ...row, number: i + 1, status: row.learner_status })) }] }],
  };
  Object.assign(current.api, { courseOutline: jest.fn().mockResolvedValue({ outline }) });
  const learn = mount(<LearnScreen />);
  await learn.findByText('Second');
  expect(learn.queryAllByText('Submitted')).toHaveLength(submitted);
  expect(learn.queryAllByText('Waiting for review')).toHaveLength(2 - submitted);
  if (submitted) expect(learn.getByLabelText('Open Find arrays, Submitted')).toBeTruthy();
  if (review_offer === 'project') expect(learn.getByLabelText('Open Second, Waiting for review')).toBeTruthy();
});
