import { StyleSheet } from 'react-native';
import { configureSchoolTime } from '@/lib/school-time';
import { CohortSwitcher } from '../cohort-switcher';
import { PausedLearningCard } from '../paused-learning-card';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { fireEvent, render, waitFor } from '@testing-library/react-native';
import { GithubReviewCards } from '../github-review-cards';
import { StudentTodayV2 } from '../student-today-v2';
import { SearchHeaderButton } from '../search-header-button';
import type { StudentDashboard, Submission } from '@/lib/types';

const mockPush = jest.fn();
const mockDashboard = jest.fn();
let mockDemo = false;
const mockCohort = { id: 3, name: 'Web Dev', enrollment_status: 'paused' };
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: mockDemo }) }));
jest.mock('@/providers/cohort-provider', () => ({ useCohort: () => ({ selectedCohort: mockCohort, selectedCohortId: 3, cohorts: [mockCohort] }) }));
const mockChoosePace = jest.fn();
const mockGithubBindings = jest.fn();
jest.mock('expo-router', () => ({ useRouter: () => ({ push: mockPush }) }));
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({
  user: { id: 12 }, enrollments: [{ id: 8, cohort: { id: 3 } }],
  api: { dashboard: mockDashboard, choosePace: mockChoosePace, githubBindings: mockGithubBindings },
}) }));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));

const clients: QueryClient[] = [];
afterEach(() => { clients.splice(0).forEach(client => client.clear()); });

function withQuery(component: React.ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { gcTime: Infinity } } });
  clients.push(client);
  return render(<QueryClientProvider client={client}>{component}</QueryClientProvider>);
}

test('Today shows welcome and GitHub setup before pace, and routes the redo and closed work', async () => {
  mockGithubBindings.mockResolvedValue({ bindings: [] });
  mockChoosePace.mockResolvedValue({});
  const refresh = jest.fn();
  const dashboard = {
    cohort: { id: 3 },
    modules: [{ lessons: [{ id: 19, title: 'Closed exercise', required: true, available: true, completed: false, submission_window: { submissions_closed: true, submissions_close_at: '2026-11-22T05:00:00Z' } }] }],
    student_today: {
      first_run: true, next_lesson: { id: 42, title: 'Your exercise', status: 'redo' }, contact: { id: 10, full_name: 'Teacher' },
      personal_pace: { enrollment_id: 8, available: true, status: 'not_chosen', choices: [{ weeks: 4, ends_on: '2026-12-22' }] },
      needs_you: { items: [], count: 0 }, waiting: { items: [], count: 0 },
    },
  } as unknown as StudentDashboard;
  const screen = withQuery(<StudentTodayV2 dashboard={dashboard} githubApp refresh={refresh} />);
  expect(screen.getByText('Welcome to your course')).toBeTruthy();
  expect(await screen.findByText('Connect GitHub')).toBeTruthy();
  fireEvent.press(screen.getByText(/4 weeks/));
  await waitFor(() => expect(mockChoosePace).toHaveBeenCalledWith(8, 4));
  await waitFor(() => expect(refresh).toHaveBeenCalled());
  fireEvent.press(screen.getByText('Fix your redo'));
  expect(mockPush).toHaveBeenLastCalledWith({ pathname: '/lesson/[id]', params: { id: '42', cohort_id: '3' } });
  expect(screen.getByText('Catch up on closed work')).toBeTruthy();
  expect(screen.getByText('Closed exercise · Closed Nov 22, 2026, 3:00 PM ChST')).toBeTruthy();
  expect(screen.getByText('Ask for a catch-up plan')).toBeTruthy();
  expect(screen.queryByText(/caught up/i)).toBeNull();
});

test('grading shows plain status and lets staff retry a failed GitHub delivery', async () => {
  const retry = jest.fn().mockResolvedValue(undefined);
  const submission = { grade_suggestion: { outcome: 'stale_evidence' }, github_issue_delivery: { status: 'failed' } } as Submission;
  const screen = withQuery(<GithubReviewCards submission={submission} retry={retry} />);
  expect(screen.getByText('Out of date')).toBeTruthy();
  expect(screen.getByText('Could not post to GitHub')).toBeTruthy();
  fireEvent.press(screen.getByText('Retry GitHub delivery'));
  await waitFor(() => expect(retry).toHaveBeenCalled());
});

test('the header Search action opens global search', () => {
  const screen = render(<SearchHeaderButton />);
  fireEvent.press(screen.getByLabelText('Search'));
  expect(mockPush).toHaveBeenLastCalledWith('/search');
});

test('Today does not offer GitHub setup before checking the connection', async () => {
  mockGithubBindings.mockRejectedValueOnce(new Error('No connection'));
  const dashboard = {
    cohort: { id: 3 },
    student_today: { first_run: true, needs_you: { count: 0, items: [] }, waiting: { count: 0, items: [] } },
  } as unknown as StudentDashboard;
  const screen = withQuery(<StudentTodayV2 dashboard={dashboard} githubApp refresh={jest.fn()} />);
  expect(screen.getByText('Checking GitHub connection…')).toBeTruthy();
  expect(screen.queryByText('Connect GitHub')).toBeNull();
  expect(await screen.findByText('GitHub connection status unavailable.')).toBeTruthy();
  expect(screen.queryByText('Connect GitHub')).toBeNull();
});

test('demo pause cards never load a live dashboard', async () => {
  mockDemo = true;
  try {
    const screen = withQuery(<PausedLearningCard cohortId={3} />);
    expect(screen.queryByText('Enrollment paused')).toBeNull();
    expect(mockDashboard).not.toHaveBeenCalled();
  } finally {
    mockDemo = false;
  }
});

test('the My cohort button can grow to fit its label', () => {
  const screen = render(<CohortSwitcher />);
  const button = screen.getByRole('button', { name: 'Open Web Dev home' });
  const style = StyleSheet.flatten(button.props.style);
  expect(style).toMatchObject({ minWidth: 48, paddingHorizontal: 10 });
  expect(style.width).toBeUndefined();
});

test.each([
  ['Pacific/Guam', 'ChST', '2027-01-15T13:59:00Z', false, 'Submission deadline: Jan 15, 2027, 11:59 PM ChST'],
  ['America/Chicago', 'CST', '2027-03-14T05:59:00Z', false, 'Due Sun, Mar 14, 3:59 PM your time · Sat, Mar 13, 11:59 PM class time (CT)'],
  ['America/Chicago', 'CST', '2027-03-15T04:59:00Z', false, 'Due Mon, Mar 15, 2:59 PM your time · Sun, Mar 14, 11:59 PM class time (CT)'],
  ['America/Chicago', 'CDT', '2027-11-07T04:59:00Z', false, 'Due Sun, Nov 7, 2:59 PM your time · Sat, Nov 6, 11:59 PM class time (CT)'],
  ['America/Chicago', 'CDT', '2027-11-08T05:59:00Z', true, 'Due Mon, Nov 8, 3:59 PM your time · Sun, Nov 7, 11:59 PM class time (CT) (personal extension)'],
])('Today shows official and extended submission deadlines in %s across DST', (time_zone, time_zone_label, submissions_close_at, extended, expected) => {
  const now = jest.spyOn(Date, 'now').mockReturnValue(Date.parse('2027-01-01T00:00:00Z'))
  configureSchoolTime({ time_zone, time_zone_label });
  try {
    const dashboard = {
      cohort: { id: 3 },
      student_today: {
        mode: 'program',
        next_lesson: {
          id: 42,
          title: 'Variables',
          module_name: 'Foundations',
          week: 1,
          status: 'open',
          submission_window: { week_number: 1, submissions_close_at, submissions_closed: false, status: 'scheduled', ...(extended ? { extended: true } : {}) },
        },
        needs_you: { items: [], count: 0 },
        waiting: { items: [], count: 0 },
      },
    } as unknown as StudentDashboard;
    const screen = withQuery(<StudentTodayV2 dashboard={dashboard} githubApp={false} refresh={jest.fn()} />);
    expect(screen.getByText(expected)).toBeTruthy();
  } finally {
    now.mockRestore(); configureSchoolTime();
  }
});

test('Today hides submission deadline when self-paced lesson has no window or window is closed', () => {
  const selfPaced = {
    cohort: { id: 3 },
    student_today: {
      mode: 'self_paced',
      next_lesson: { id: 42, title: 'Variables', module_name: 'Foundations', week: null, status: 'open' },
      needs_you: { items: [], count: 0 },
      waiting: { items: [], count: 0 },
    },
  } as unknown as StudentDashboard;
  const openScreen = withQuery(<StudentTodayV2 dashboard={selfPaced} githubApp={false} refresh={jest.fn()} />);
  expect(openScreen.queryByText(/Submission deadline:/)).toBeNull();
  openScreen.unmount();

  const closed = {
    cohort: { id: 3 },
    student_today: {
      mode: 'program',
      next_lesson: {
        id: 42,
        title: 'Intro reading',
        module_name: 'Foundations',
        week: 1,
        status: 'open',
        submission_window: { week_number: 1, submissions_close_at: '2026-11-15T13:59:00Z', submissions_closed: true, status: 'closed' },
      },
      needs_you: { items: [], count: 0 },
      waiting: { items: [], count: 0 },
    },
  } as unknown as StudentDashboard;
  const closedScreen = withQuery(<StudentTodayV2 dashboard={closed} githubApp={false} refresh={jest.fn()} />);
  expect(closedScreen.queryByText(/Submission deadline:/)).toBeNull();
});

test('Today shows the behind line for a self-paced learner on a staff-set plan when behind and hides it when on track', () => {
  const plan = {
    title: 'Staff catch-up plan',
    target_date: '2026-12-15',
    agreed_at: '2026-11-18T00:00:00Z',
    agreed_by: { id: 10, full_name: 'Teacher' },
    remaining_count: 1,
    items: [{ lesson_id: 42, title: 'Variables', kind: 'exercise', due_on: '2026-11-24', available: true, status: 'open' }],
  };
  const behindDashboard = {
    cohort: { id: 3 },
    student_today: {
      mode: 'self_paced',
      next_lesson: { id: 42, title: 'Variables', module_name: 'Foundations', week: null, status: 'open' },
      pace: { behind: true, weeks_behind: 1, overdue_count: 1 },
      catch_up_plan: plan,
      needs_you: { items: [], count: 0 },
      waiting: { items: [], count: 0 },
    },
  } as unknown as StudentDashboard;
  const behindScreen = withQuery(<StudentTodayV2 dashboard={behindDashboard} githubApp={false} refresh={jest.fn()} />);
  expect(behindScreen.getAllByText('You’re about 1 week behind.')).toHaveLength(1);
  behindScreen.unmount();

  for (const overrides of [
    { pace: { behind: false, weeks_behind: 0, overdue_count: 0 } },
    { mode: 'program' as const },
  ]) {
    const dashboard = { ...behindDashboard, student_today: { ...behindDashboard.student_today!, ...overrides } };
    const screen = withQuery(<StudentTodayV2 dashboard={dashboard} githubApp={false} refresh={jest.fn()} />);
    expect(screen.getByText('Staff catch-up plan')).toBeTruthy();
    expect(screen.queryByText(/behind/i)).toBeNull();
    screen.unmount();
  }
});

test.each([null, 'none', 'check_card'])('Today separates submitted and waiting work for %s', review_offer => {
  const item = { submission_id: 1, lesson_title: 'First', course_review_included: true, expected_review_on: '2030-06-03' };
  const dashboard = {
    cohort: { id: 3 }, modules: [],
    student_today: {
      review_offer, first_run: true, submitted_count: 2, review_response_time: 'within 9 days',
      course_completion: { all_work_handed_in: true, course_completed: false },
      needs_you: { items: [], count: 0 },
      waiting: { count: 2, items: [item, { ...item, submission_id: 2, lesson_title: 'Second', course_review_included: false }] },
    },
  } as unknown as StudentDashboard;
  const screen = withQuery(<StudentTodayV2 dashboard={dashboard} githubApp={false} refresh={jest.fn()} />);
  if (!review_offer) {
    expect(screen.getByText('2 waiting for review · within 9 days')).toBeTruthy();
    expect(screen.getByText('Your instructor is finishing the last review.')).toBeTruthy();
    expect(screen.getByText(/return here for feedback/)).toBeTruthy();
    return;
  }
  expect(screen.getByLabelText('My work, Submitted (2)')).toBeTruthy();
  expect(screen.queryByText(/9 days|finishing the last review|return here for feedback|Second/)).toBeNull();
  expect(screen.queryAllByText(/Feedback expected by/)).toHaveLength(review_offer === 'none' ? 0 : 1);
  if (review_offer === 'none') expect(screen.queryByText(/Waiting on|will send/)).toBeNull();
  else expect(screen.getAllByText('Your instructor will send one written reply to your check card.').length).toBeGreaterThan(0);
});

test('Today shows no waiting card when none of the listed work gets a review', () => {
  const item = { submission_id: 1, lesson_title: 'First', course_review_included: false };
  const dashboard = {
    cohort: { id: 3 }, modules: [],
    student_today: { review_offer: 'project', needs_you: { items: [], count: 0 }, waiting: { count: 6, items: [item] } },
  } as unknown as StudentDashboard;
  const screen = withQuery(<StudentTodayV2 dashboard={dashboard} githubApp={false} refresh={jest.fn()} />);
  expect(screen.queryByText(/Waiting on/)).toBeNull();
});

test('at large text sizes Today puts the course percentage under the lesson count', () => {
  const { Dimensions } = jest.requireActual('react-native');
  const window = Dimensions.get('window');
  const screenSize = Dimensions.get('screen');
  const dashboard = {
    cohort: { id: 3 }, modules: [],
    student_today: { next_lesson: { id: 42, title: 'Harbor 1.3', status: 'not_started' }, counts: { completed_lessons: 2, total_lessons: 18 }, needs_you: { items: [], count: 0 }, waiting: { items: [], count: 0 } },
  } as unknown as StudentDashboard;
  const header = (fontScale: number) => {
    Dimensions.set({ window: { ...window, fontScale }, screen: { ...screenSize, fontScale } });
    const screen = withQuery(<StudentTodayV2 dashboard={dashboard} githubApp={false} refresh={jest.fn()} />);
    const count = screen.getByText('2 of 18 lessons completed');
    let row = count.parent;
    while (row && (row.type as unknown) !== 'View') row = row.parent;
    const result = { row: StyleSheet.flatten(row?.props.style).flexDirection, text: StyleSheet.flatten(count.props.style).flex };
    screen.unmount();
    return result;
  };
  try {
    expect(header(1)).toEqual({ row: 'row', text: 1 });
    // Beside the percentage, "completed" broke mid-word at the largest size.
    expect(header(3)).toEqual({ row: 'column', text: undefined });
  } finally {
    Dimensions.set({ window, screen: screenSize });
  }
});
