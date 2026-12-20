import { QueryClient, QueryClientProvider, dehydrate, hydrate } from '@tanstack/react-query';
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react-native';
import { learningKeys } from '@/lib/learning';
import { ScrollView } from 'react-native';
import LessonScreen from '../../app/(app)/lesson/[id]';

let mockConnected = true;
let mockFocused = true;
let mockAlumni = false;
let mockV2 = false;
let mockLessonId = '138';
const mockUpdateProgress = jest.fn();
const mockLesson = jest.fn();
const mockSubmit = jest.fn();
const mockVideoProgress = jest.fn();
const mockReplace = jest.fn();
const mockSaveDraft = jest.fn().mockResolvedValue(undefined);
jest.mock('@react-native-async-storage/async-storage', () => jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'));
jest.mock('expo-network', () => ({ useNetworkState: () => ({ isConnected: mockConnected, isInternetReachable: mockConnected }) }));
jest.mock('expo-router', () => ({
  usePathname: () => '/',
  useLocalSearchParams: () => ({ id: mockLessonId, cohort_id: '2' }),
  useRouter: () => ({ canGoBack: () => false, back: jest.fn(), replace: mockReplace }),
  useFocusEffect: (callback: () => void) => jest.requireActual('react').useEffect(() => {
    if (mockFocused) callback();
  }, [callback, mockFocused]),
}));
jest.mock('react-native-safe-area-context', () => ({ SafeAreaView: jest.requireActual('react-native').View }));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: false }) }));
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ api: { lesson: mockLesson, createSubmission: mockSubmit, updateContentVideoProgress: mockVideoProgress, updateProgress: mockUpdateProgress }, user: { id: 4, is_staff: false } }) }));
jest.mock('@/providers/cohort-provider', () => ({ useCohort: () => ({ cohorts: [{ id: 2, cohort_type: mockAlumni ? 'alumni' : 'bootcamp', features: { student_experience_v2: mockV2 } }], selectedCohortId: 2, loading: false, stale: false, error: null }) }));
jest.mock('@/lib/analytics', () => ({ analyticsAgeBucket: () => 'recent', captureProductEvent: jest.fn() }));
const mockOpenExternalPage = jest.fn();
jest.mock('@/lib/external-links', () => ({ openAuthenticatedWebLesson: jest.fn(), openExternalPage: (...args: unknown[]) => mockOpenExternalPage(...args) }));
jest.mock('@/lib/submission-storage', () => ({ ...jest.requireActual('@/lib/submission-storage'), loadSubmissionDraft: jest.fn().mockResolvedValue(null), clearSubmissionDraft: jest.fn().mockResolvedValue(undefined), saveSubmissionDraft: (...args: unknown[]) => mockSaveDraft(...args) }));
jest.mock('@/components/staff-curriculum-management', () => ({ LessonSettingsModal: () => null }));
jest.mock('@/components/lesson-objectives', () => ({ LessonObjectives: () => null }));
jest.mock('@/components/contextual-help', () => ({ ContextualHelp: () => null }));
jest.mock('@/components/native-video-player', () => ({ NativeVideoPlayer: (props: object) => jest.requireActual('react').createElement(jest.requireActual('react-native').View, { testID: 'video', ...props }) }));
jest.mock('@/components/in-app-media-player', () => ({ InAppMediaPlayer: () => null }));

jest.mock('@/lib/focus-scroll-target', () => ({ focusScrollTarget: jest.fn() }));
jest.setTimeout(30000);
const base = { position: 0, body: '', metadata: {}, submissions: [] };
const savedLesson = { id: 138, cohort_id: 2, module_id: 2, title: 'Connectivity lesson', lesson_type: 'exercise', requires_github: false, capabilities: { can_submit: true, read_only: false }, content_blocks: [
  { ...base, id: 1, block_type: 'checkpoint', title: 'Submit', submission_type: 'text_submission' },
  { ...base, id: 2, block_type: 'checkpoint', title: 'Complete', submission_type: 'manual_complete' },
  { ...base, id: 3, block_type: 'checkpoint', title: 'Recall', knowledge_check: { id: 1, prompt: 'Choose', options: ['One', 'Two'], attempt_count: 0, latest_attempt: null } },
  { ...base, id: 4, block_type: 'video', title: 'Watch', has_s3_video: true },
] };
let client: QueryClient;
beforeEach(() => { mockLessonId = '138'; mockConnected = true; mockFocused = true; mockAlumni = false; mockV2 = false; jest.clearAllMocks(); mockLesson.mockResolvedValue({ lesson: savedLesson }); client = new QueryClient({ defaultOptions: { queries: { retry: false, staleTime: 60_000, gcTime: Infinity }, mutations: { retry: false } } }); });
afterEach(() => { cleanup(); client.clear(); });

function lessonWithDeadline(time: string) {
  return { lesson: { ...savedLesson, submission_window: { submissions_close_at: `2030-01-15T00:${time}:00Z`, submissions_closed: false } } };
}

it('revalidates a fresh cached lesson on open and keeps its deadline visible while loading', async () => {
  client.setQueryData(learningKeys.lesson(4, 138, 2), lessonWithDeadline('30'));
  let resolveRefresh!: (value: ReturnType<typeof lessonWithDeadline>) => void;
  mockLesson.mockImplementationOnce(() => new Promise(resolve => { resolveRefresh = resolve; }));

  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  expect(screen.getByText('Submission deadline: Jan 15, 2030, 10:30 AM ChST')).toBeTruthy();
  expect(mockLesson).toHaveBeenCalledWith(138, expect.anything(), 2);

  await act(async () => { resolveRefresh(lessonWithDeadline('45')); });
  expect(await screen.findByText('Submission deadline: Jan 15, 2030, 10:45 AM ChST')).toBeTruthy();
  expect(mockLesson).toHaveBeenCalledTimes(1);
});

it('revalidates when the same mounted lesson regains focus', async () => {
  mockLesson.mockResolvedValueOnce(lessonWithDeadline('30'));
  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  expect(await screen.findByText(/10:30 AM ChST/)).toBeTruthy();
  expect(mockLesson).toHaveBeenCalledTimes(1);

  mockFocused = false;
  screen.rerender(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  mockLesson.mockResolvedValueOnce(lessonWithDeadline('45'));
  expect(mockLesson).toHaveBeenCalledTimes(1);

  mockFocused = true;
  screen.rerender(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  expect(await screen.findByText(/10:45 AM ChST/)).toBeTruthy();
  expect(mockLesson).toHaveBeenCalledTimes(2);
});

it('shows the last-known deadline when opened offline and refreshes after reconnecting', async () => {
  mockConnected = false;
  client.setQueryData(learningKeys.lesson(4, 138, 2), lessonWithDeadline('30'));
  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  expect(screen.getByText(/10:30 AM ChST/)).toBeTruthy();
  expect(screen.getByRole('button', { name: 'Mark complete' })).toBeDisabled();
  expect(mockLesson).not.toHaveBeenCalled();

  mockConnected = true;
  mockLesson.mockResolvedValueOnce(lessonWithDeadline('45'));
  screen.rerender(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  expect(await screen.findByText(/10:45 AM ChST/)).toBeTruthy();
  expect(mockLesson).toHaveBeenCalledTimes(1);
});

it('pauses every write after online lesson refresh fails and restores the draft after successful reconnect refetch', async () => {
  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await waitFor(() => expect(screen.getByRole('button', { name: 'Mark complete' })).toBeEnabled());
  fireEvent.changeText(screen.getByTestId('submission-code-input'), 'keep my work');
  await waitFor(() => expect(screen.getByRole('button', { name: 'Submit work' })).toBeEnabled());
  fireEvent.press(screen.getAllByRole('radio')[0]);
  mockConnected = false;
  mockLesson.mockRejectedValue(new Error('Network unavailable'));
  screen.rerender(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await act(async () => { await screen.UNSAFE_getByType(ScrollView).props.refreshControl.props.onRefresh(); });
  await waitFor(() => expect(screen.getByText('Showing the saved lesson. Changes need a connection.')).toBeTruthy());
  expect(screen.getAllByText('Offline — reconnect to submit')).toHaveLength(4);
  expect(screen.getByRole('button', { name: 'Submit work' })).toBeDisabled();
  expect(screen.getByRole('button', { name: 'Mark complete' })).toBeDisabled();
  expect(screen.getByRole('button', { name: 'Check answer' })).toBeDisabled();
  expect(screen.getAllByRole('radio').every(node => node.props.accessibilityState.disabled)).toBe(true);
  expect(screen.getByTestId('video').props.trackProgress).toBe(false);
  fireEvent.press(screen.getByRole('button', { name: 'Submit work' }));
  expect(mockSubmit).not.toHaveBeenCalled();
  await waitFor(() => expect(mockSaveDraft).toHaveBeenCalledWith(4, 1, expect.objectContaining({ text: 'keep my work' }), null, null, 2));
  mockConnected = true;
  screen.rerender(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  expect(screen.getByRole('button', { name: 'Submit work' })).toBeDisabled();
  mockLesson.mockResolvedValue({ lesson: savedLesson });
  await act(async () => { await screen.UNSAFE_getByType(ScrollView).props.refreshControl.props.onRefresh(); });
  await waitFor(() => expect(screen.queryByText('Showing the saved lesson. Changes need a connection.')).toBeNull());
  expect(screen.getByTestId('submission-code-input').props.value).toBe('keep my work');
  expect(screen.getByRole('button', { name: 'Submit work' })).toBeEnabled();
  expect(screen.getByRole('button', { name: 'Mark complete' })).toBeEnabled();
  expect(screen.getByRole('button', { name: 'Check answer' })).toBeEnabled();
  expect(screen.getByTestId('video').props.trackProgress).toBe(true);
});

it('keeps writes paused when an earlier heartbeat updates the cache after a failed refresh', async () => {
  let finishHeartbeat!: (value: unknown) => void;
  mockVideoProgress.mockImplementation(() => new Promise(resolve => { finishHeartbeat = resolve; }));
  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await waitFor(() => expect(screen.getByTestId('video').props.trackProgress).toBe(true));
  const previousSave = screen.getByTestId('video').props.saveProgress;
  let heartbeat!: Promise<void>;
  act(() => { heartbeat = previousSave({ last_position_seconds: 12, total_watched_seconds: 12, duration_seconds: 100 }); });
  mockLesson.mockRejectedValue(new Error('Refresh failed'));
  await act(async () => { screen.UNSAFE_getByType(ScrollView).props.refreshControl.props.onRefresh(); });
  await waitFor(() => expect(screen.getByRole('button', { name: 'Mark complete' })).toBeDisabled());
  await act(async () => {
    finishHeartbeat({ video_progress: { status: 'in_progress', completed: false, last_position: 12, total_watched: 12 } });
    await heartbeat;
  });
  await waitFor(() => expect(screen.getByTestId('video').props.initialPosition).toBe(12));
  expect(screen.getByText('Showing the saved lesson. Changes need a connection.')).toBeTruthy();
  expect(screen.getByRole('button', { name: 'Mark complete' })).toBeDisabled();
  expect(screen.getByRole('button', { name: 'Submit work' })).toBeDisabled();
  expect(screen.getByRole('button', { name: 'Check answer' })).toBeDisabled();
  expect(screen.getByTestId('video').props.trackProgress).toBe(false);
  await act(async () => { await previousSave({ last_position_seconds: 13, total_watched_seconds: 13, duration_seconds: 100 }); });
  expect(mockVideoProgress).toHaveBeenCalledTimes(1);
  mockLesson.mockResolvedValue({ lesson: savedLesson });
  await act(async () => { screen.UNSAFE_getByType(ScrollView).props.refreshControl.props.onRefresh(); });
  await waitFor(() => expect(screen.getByRole('button', { name: 'Mark complete' })).toBeEnabled());
  expect(screen.getByTestId('video').props.trackProgress).toBe(true);
});

it.each([true, false])('shows the effective requirement to the learner (%s)', async (required) => {
  mockLesson.mockResolvedValue({ lesson: { ...savedLesson, required } });
  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await waitFor(() => expect(screen.getByText(`EXERCISE · ${required ? 'REQUIRED' : 'OPTIONAL'}`)).toBeTruthy());
});

it("continues on the cohort's copy when an old lesson id opens it", async () => {
  mockLesson.mockResolvedValue({ lesson: { ...savedLesson, id: 238, moved_from: { lesson_id: 138, block_ids: { 1: 201 } } } });
  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await waitFor(() => expect(mockReplace).toHaveBeenCalledWith({ pathname: '/lesson/[id]', params: { id: '238', cohort_id: '2' } }));
  expect(mockLesson).toHaveBeenCalledWith(138, expect.anything(), 2);
  expect(screen.getByText('Connectivity lesson')).toBeTruthy();
});

it('stays on the lesson it asked for when nothing moved', async () => {
  render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await waitFor(() => expect(mockLesson).toHaveBeenCalled());
  expect(mockReplace).not.toHaveBeenCalled();
});


it('shows the Guam official deadline without show_personal_deadline, labels extensions, and hides open windows', async () => {
  mockLesson.mockResolvedValue({ lesson: { ...savedLesson,
    submission_window: { submissions_close_at: '2030-01-15T00:00:00Z', submissions_closed: false } } });
  const official = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await waitFor(() => expect(official.getByText('Submission deadline: Jan 15, 2030, 10:00 AM ChST')).toBeTruthy());
  expect(official.queryByText(/10:00:00/)).toBeNull();
  expect(official.queryByText(/personal extension/)).toBeNull();
  official.unmount();

  client.clear();
  mockLesson.mockResolvedValue({ lesson: { ...savedLesson,
    submission_window: { submissions_close_at: '2030-01-15T00:00:00Z', submissions_closed: false, extended: true } } });
  const extended = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await waitFor(() => expect(extended.getByText('Submission deadline: Jan 15, 2030, 10:00 AM ChST (personal extension)')).toBeTruthy());
  extended.unmount();

  client.clear();
  mockLesson.mockResolvedValue({ lesson: { ...savedLesson,
    submission_window: { submissions_close_at: null, submissions_closed: false } } });
  const open = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await waitFor(() => expect(open.getByText('Connectivity lesson')).toBeTruthy());
  expect(open.queryByText(/Submission deadline:/)).toBeNull();
  open.unmount();

  client.clear();
  mockLesson.mockResolvedValue({ lesson: { ...savedLesson,
    submission_window: { week_number: 1, submissions_close_at: '2026-01-15T00:00:00Z', submissions_closed: true } } });
  const closed = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await waitFor(() => expect(closed.getByText('Week 1 submissions are closed · review remains available')).toBeTruthy());
  expect(closed.queryByText(/Submission deadline:/)).toBeNull();
});

const readingLesson = {
  ...savedLesson,
  lesson_type: 'reading',
  learner_status: 'open',
  content_blocks: [{ ...base, id: 31, block_type: 'text', title: 'Reading', body: 'Read this.' }],
  next_lesson: { id: 139, title: 'Next reading' },
};

it('keeps Next available for offline reading without marking it complete', async () => {
  mockV2 = true;
  mockConnected = false;
  mockLesson.mockResolvedValue({ lesson: readingLesson });
  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  expect(await screen.findByRole('button', { name: 'Mark complete and continue' })).toBeDisabled();
  fireEvent.press(screen.getByRole('button', { name: 'Next lesson: Next reading' }));
  expect(mockReplace).toHaveBeenCalledWith('/lesson/139?cohort_id=2');
  expect(mockUpdateProgress).not.toHaveBeenCalled();
});

it('refreshes dashboard, module and weekly plan after completing a reading', async () => {
  mockV2 = true;
  mockLesson.mockResolvedValue({ lesson: readingLesson });
  mockUpdateProgress.mockResolvedValue({});
  const invalidate = jest.spyOn(client, 'invalidateQueries');
  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  fireEvent.press(await screen.findByRole('button', { name: 'Mark complete and continue' }));
  await waitFor(() => expect(mockReplace).toHaveBeenCalledWith('/lesson/139?cohort_id=2'));
  expect(mockUpdateProgress).toHaveBeenCalledWith(31, 'completed', 2);
  for (const queryKey of [learningKeys.dashboard(4, 2), learningKeys.movedModule(4, 2, 2), learningKeys.weeklyPlan(4, 2)]) {
    expect(invalidate).toHaveBeenCalledWith({ queryKey });
  }
});

it.each(['open', 'done'])('hides the lesson header progress for alumni with status %s', async learner_status => {
  mockAlumni = true;
  mockLesson.mockResolvedValue({ lesson: { ...readingLesson, learner_status } });
  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  expect(await screen.findByText('READING')).toBeTruthy();
  expect(screen.queryByTestId('lesson-header-status')).toBeNull();
});

describe('the Get a hint flag on Hafa Code starter links', () => {
  const STARTER = 'https://code.shimizu-technology.com/?lang=python#project=z.abc';
  const starterLesson = (panel: string) => ({ lesson: { ...savedLesson, content_blocks: [
    { ...base, id: 9, block_type: 'exercise', title: 'Expense summary', body: `[Open starter in Hafa Code](${STARTER})`, study_helper_panel: panel },
  ] } });
  const openedHash = (screen: ReturnType<typeof render>) => {
    mockOpenExternalPage.mockClear();
    fireEvent.press(screen.getByRole('link', { name: 'Open starter in Hafa Code' }));
    const opened = mockOpenExternalPage.mock.calls[0][0] as string;
    expect(opened.startsWith(`${STARTER}&return=`)).toBe(true);
    return new URLSearchParams(opened.split('#')[1]);
  };

  it('ignores a saved copy restored after the screen opened until the server answers', async () => {
    let resolveLesson!: (value: unknown) => void;
    mockLesson.mockImplementationOnce(() => new Promise(resolve => { resolveLesson = resolve; }));
    const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
    expect(mockLesson).toHaveBeenCalledTimes(1);

    // What PersistQueryClientProvider does when the SQLite snapshot loads after LessonScreen mounts.
    const saved = new QueryClient();
    saved.setQueryData(learningKeys.lesson(4, 138, 2), starterLesson('available'), { updatedAt: Date.now() - 60_000 });
    act(() => { hydrate(client, dehydrate(saved)); });
    expect(await screen.findByRole('link', { name: 'Open starter in Hafa Code' })).toBeTruthy();
    expect(openedHash(screen).has('helper')).toBe(false);

    await act(async () => { resolveLesson(starterLesson('available')); });
    await waitFor(() => expect(openedHash(screen).get('helper')).toBe('1'));
    expect(openedHash(screen).get('return')).toBe('https://learn.codeschoolofguam.com/lessons/138?cohort_id=2#block-9');
    saved.clear();
  });

  it('ignores cached data and cache writes made before the server answers', async () => {
    client.setQueryData(learningKeys.lesson(4, 138, 2), starterLesson('available'));
    let resolveLesson!: (value: unknown) => void;
    mockLesson.mockImplementationOnce(() => new Promise(resolve => { resolveLesson = resolve; }));
    const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
    expect(openedHash(screen).has('helper')).toBe(false);

    // A late write, such as a video heartbeat, lands while api.lesson is still pending.
    const written = starterLesson('available');
    written.lesson.content_blocks[0].title = 'Expense summary, watched';
    await act(async () => { client.setQueryData(learningKeys.lesson(4, 138, 2), written); });
    expect(await screen.findByText('Expense summary, watched')).toBeTruthy();
    expect(openedHash(screen).has('helper')).toBe(false);

    await act(async () => { resolveLesson(starterLesson('available')); });
    await waitFor(() => expect(openedHash(screen).get('helper')).toBe('1'));
  });

  it('waits for the focus refetch again when the same screen revisits a lesson', async () => {
    mockLesson.mockImplementation((lessonId: number) => Promise.resolve({ lesson: { ...starterLesson('available').lesson, id: lessonId } }));
    const tree = () => <QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>;
    const screen = render(tree());
    await waitFor(() => expect(openedHash(screen).get('helper')).toBe('1'));

    // Next lesson and back, as router.replace does on this mounted screen.
    mockLessonId = '139';
    screen.rerender(tree());
    await waitFor(() => expect(openedHash(screen).get('return')).toBe('https://learn.codeschoolofguam.com/lessons/139?cohort_id=2#block-9'));
    await waitFor(() => expect(openedHash(screen).get('helper')).toBe('1'));

    let resolveRevisit!: (value: unknown) => void;
    mockLesson.mockImplementationOnce(() => new Promise(resolve => { resolveRevisit = resolve; }));
    mockLessonId = '138';
    screen.rerender(tree());
    await waitFor(() => expect(mockLesson).toHaveBeenCalledTimes(3));
    expect(openedHash(screen).get('return')).toBe('https://learn.codeschoolofguam.com/lessons/138?cohort_id=2#block-9');
    expect(openedHash(screen).has('helper')).toBe(false);

    await act(async () => { resolveRevisit(starterLesson('available')); });
    await waitFor(() => expect(openedHash(screen).get('helper')).toBe('1'));
  });

  it('gives no flag when the server says the helper is unavailable', async () => {
    client.setQueryData(learningKeys.lesson(4, 138, 2), starterLesson('available'));
    mockLesson.mockResolvedValue(starterLesson('unavailable'));
    const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
    await waitFor(() => expect(mockLesson).toHaveBeenCalledTimes(1));
    await act(async () => {});
    expect(openedHash(screen).has('helper')).toBe(false);
  });
});

it.each([null, 'none', 'project'])('shows the same status in the lesson header, progress, rubric and attempt for %s', async review_offer => {
  const first = {
    ...savedLesson.content_blocks[0], title: 'First', learner_state: 'submitted',
    course_review_included: false, rubric: { title: 'Guide', criteria: [] },
    submissions: [{ id: 1, grade: null, text: 'First', created_at: '2030-06-03T00:00:00Z' }],
  };
  const second = { ...first, id: 2, title: 'Second', course_review_included: true, rubric: null };
  mockLesson.mockResolvedValue({ lesson: {
    ...savedLesson, review_offer, learner_status: 'awaiting_review', content_blocks: [first, second],
  } });
  const screen = render(<QueryClientProvider client={client}><LessonScreen /></QueryClientProvider>);
  await screen.findByText('Guide');
  expect(screen.getByText(review_offer ? 'CRITERIA' : 'HOW THIS WORK WILL BE REVIEWED')).toBeTruthy();
  expect(screen.queryAllByText('Submitted.')).toHaveLength(review_offer === 'none' ? 2 : review_offer ? 1 : 0);
  if (review_offer === 'none') {
    expect(screen.getByLabelText('Status: Submitted')).toBeTruthy();
    expect(screen.queryByText(/review/i)).toBeNull();
  } else {
    expect(screen.getByText('Waiting for review')).toBeTruthy();
    if (review_offer) expect(screen.getByText(/Your instructor will review your project/)).toBeTruthy();
    else expect(screen.getAllByText(/Your instructor will reply here/)).toHaveLength(2);
  }
});
