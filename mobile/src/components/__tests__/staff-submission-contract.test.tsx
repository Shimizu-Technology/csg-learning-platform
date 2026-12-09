jest.mock('expo-router/react-navigation', () => ({ usePreventRemove: jest.fn() }));
import { notifyManager, QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { act, cleanup, fireEvent, render } from '@testing-library/react-native';
import { themedAlert } from '@/lib/alerts';
import { demoStaffSubmissions, demoStudentProgress } from '@/lib/demo-staff';
import { fontScaleLimits } from '@/constants/csg-theme';
import { learningKeys } from '@/lib/learning';
import StaffSubmissionScreen from '../../app/(app)/staff/submission/[id]';
// eslint-disable-next-line import/first
import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';
// eslint-disable-next-line import/first
import { Dimensions, StyleSheet } from 'react-native';

const mockPush = jest.fn();
const mockReplace = jest.fn();
let mockQueue: string | undefined;
let mockCohortId: string | undefined;
const mockApi = { submission: jest.fn(), studentProgress: jest.fn(), feedbackSnippets: jest.fn(), gradeSubmission: jest.fn() };
let mockRole = 'instructor';
const mockMarkSent = jest.fn();
jest.mock('@/components/ui/pressable-scale', () => ({ PressableScale: jest.requireActual('react-native').Pressable }));
jest.mock('expo-router', () => ({ useNavigation: () => ({ dispatch: jest.fn() }), usePathname: () => '/', useLocalSearchParams: () => ({ id: '41', queue: mockQueue, cohort_id: mockCohortId }), useRouter: () => ({ canGoBack: () => false, push: mockPush, replace: mockReplace, back: jest.fn() }) }));
jest.mock('react-native-safe-area-context', () => ({ SafeAreaView: jest.requireActual('react-native').View }));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: false }) }));
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ api: mockApi, user: { id: 7, is_staff: true, role: mockRole, is_admin: mockRole === 'admin' } }) }));
jest.mock('@/lib/haptics', () => ({ haptic: jest.fn() }));
jest.mock('@/lib/analytics', () => ({ captureProductEvent: jest.fn() }));
jest.mock('@/lib/external-links', () => ({ ...jest.requireActual('@/lib/external-links'), openAuthenticatedWebPage: jest.fn(), openExternalPage: jest.fn() }));
jest.mock('@/lib/alerts', () => ({ themedAlert: { alert: jest.fn() } }));
jest.mock('@/lib/submission-storage', () => ({ loadGradingDraft: jest.fn().mockResolvedValue(null), saveGradingDraft: jest.fn().mockResolvedValue(undefined), clearGradingDraft: jest.fn().mockResolvedValue(undefined), gradingDraftMatches: jest.fn() }));
jest.mock('@/hooks/use-voice-draft', () => ({ useVoiceDraft: () => ({ state: 'idle', markSent: mockMarkSent }) }));
jest.mock('@/components/voice-draft-controls', () => ({ VoiceDraftButton: () => null, VoiceDraftPanel: () => null }));
jest.mock('@/components/message-code-block', () => ({ MessageCodeBlock: () => null }));
jest.mock('@/components/authored-content', () => ({ AuthoredContent: () => null }));
const clients: QueryClient[] = [];
beforeEach(() => { mockQueue = undefined; mockCohortId = undefined; jest.clearAllMocks(); notifyManager.setScheduler((callback) => callback()); });
afterEach(() => { cleanup(); clients.forEach((client) => client.clear()); clients.length = 0; notifyManager.setScheduler((callback) => setTimeout(callback, 0)); });

it('keeps each criterion feedback box above the keyboard below a header that stops growing', async () => {
  const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, updated_at: '2026-10-22T00:00:00.123456Z', rubric: { id: 1, title: 'Quality', description: null, criteria: [
    { id: 12, title: 'Correctness', description: 'Cases pass', position: 0, rating: null, feedback: null },
    { id: 13, title: 'Clarity', description: 'Names explain intent', position: 1, rating: null, feedback: null },
  ] } };
  mockApi.submission.mockResolvedValue({ submission });
  mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { retry: false, gcTime: Infinity } } });
  clients.push(client);
  const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
  await act(async () => {});
  const scroll = expectKeptAboveKeyboard(screen.getByLabelText('Feedback for Correctness'));
  expect(expectKeptAboveKeyboard(screen.getByLabelText('Feedback for Clarity'))).toBe(scroll);
  expect(scroll.props.keyboardShouldPersistTaps).toBe('handled');
  expect(screen.getByText('QUICK REVIEW').props.maxFontSizeMultiplier).toBeDefined();
});

it('puts the review status under the student name at large text, so the title keeps its width', async () => {
  const window = Dimensions.get('window');
  Dimensions.set({ window: { ...window, fontScale: 3 }, screen: { ...Dimensions.get('screen'), fontScale: 3 } });
  try {
    const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, rubric: null, updated_at: '2026-10-22T00:00:00.123456Z' };
    mockApi.submission.mockResolvedValue({ submission });
    mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
    const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { retry: false, gcTime: Infinity } } });
    clients.push(client);
    const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
    await act(async () => {});
    // The badge's wrapper: stacked under the name, not beside it.
    let wrapper = screen.getByLabelText('Status: Submitted · waiting for review').parent;
    while (wrapper && StyleSheet.flatten(wrapper.props.style)?.marginRight === undefined) wrapper = wrapper.parent;
    const status = StyleSheet.flatten(wrapper?.props.style);
    expect({ marginRight: status.marginRight, marginTop: status.marginTop }).toEqual({ marginRight: 0, marginTop: 6 });
    // Stacked, the header grows past its minimum height: padding keeps it off the top edge and the hairline.
    let header = wrapper?.parent;
    while (header && StyleSheet.flatten(header.props.style)?.borderBottomWidth === undefined) header = header.parent;
    expect(StyleSheet.flatten(header?.props.style).paddingVertical).toBe(8);
    expect(screen.getByRole('header', { name: submission.content_block_title }).props.maxFontSizeMultiplier).toBeDefined();
  } finally {
    Dimensions.set({ window, screen: Dimensions.get('screen') });
  }
});

it('requires rubric ratings and sends the complete server contract from the native staff screen', async () => {
  const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, updated_at: '2026-10-22T00:00:00.123456Z', rubric: { id: 1, title: 'Quality', description: null, criteria: [{ id: 12, title: 'Correctness', description: 'Cases pass', position: 0, rating: null, feedback: null }] } };
  mockApi.submission.mockResolvedValue({ submission });
  mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
  mockApi.gradeSubmission.mockResolvedValue({ submission: { ...submission, grade: 'A', feedback: 'Reviewed voice draft' } });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { retry: false, gcTime: Infinity } } });
  clients.push(client);
  const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
  await act(async () => {});
  await act(async () => { fireEvent.press(screen.getByLabelText('Select grade A')); });
  await act(async () => { fireEvent.press(screen.getByLabelText('Save grade A')); });
  expect(themedAlert.alert).toHaveBeenCalledWith('Complete the rubric', 'Rate every criterion before saving an A, B, or C. A redo only needs written feedback.');
  expect(mockApi.gradeSubmission).not.toHaveBeenCalled();
  await act(async () => { fireEvent.press(screen.getByRole('button', { name: 'Meets' })); });
  fireEvent.changeText(screen.getByLabelText('Feedback for Correctness'), 'Cases pass');
  fireEvent.changeText(screen.getByLabelText('Feedback for student'), 'Reviewed voice draft');
  await act(async () => { fireEvent.press(screen.getByLabelText('Save grade A')); });
  expect(mockApi.gradeSubmission).toHaveBeenCalledWith(41, 'A', 'Reviewed voice draft', submission.updated_at, [{ rubric_criterion_id: 12, rating: 'meets', feedback: 'Cases pass' }]);
  expect(mockMarkSent).toHaveBeenCalledWith('Reviewed voice draft');
});

it.each(['admin', 'instructor'])('refuses a redo with no written feedback for %s', async (role) => {
  mockRole = role;
  const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, rubric: null, updated_at: '2026-10-22T00:00:00.123456Z' };
  mockApi.submission.mockResolvedValue({ submission });
  mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
  mockApi.gradeSubmission.mockResolvedValue({ submission: { ...submission, grade: 'R' } });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { retry: false, gcTime: Infinity } } }); clients.push(client);
  const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
  await act(async () => {});
  expect(screen.getByText('A redo needs written feedback so the student knows what to change. Passing grades may include concise feedback.')).toBeTruthy();
  fireEvent.press(screen.getByLabelText('Request redo'));
  await act(async () => { fireEvent.press(screen.getByLabelText('Save redo request')); });
  // A redo needs written feedback (U-0.4): no way to send one without it.
  expect(mockApi.gradeSubmission).not.toHaveBeenCalled();
  expect(themedAlert.alert).toHaveBeenCalledWith('Add feedback first', 'Write feedback before choosing Redo, so the student knows what to change.');
});

it('treats feedback of only Unicode spaces or zero-width characters as blank for a redo (fix round 2)', async () => {
  const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, rubric: null, updated_at: '2026-10-22T00:00:00.123456Z' };
  mockApi.submission.mockResolvedValue({ submission });
  mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { retry: false, gcTime: Infinity } } }); clients.push(client);
  const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
  await act(async () => {});
  fireEvent.press(screen.getByLabelText('Request redo'));
  fireEvent.changeText(screen.getByLabelText('Feedback for student'), '\u200B\u00A0\u2003\uFEFF');
  await act(async () => { fireEvent.press(screen.getByLabelText('Save redo request')); });
  expect(mockApi.gradeSubmission).not.toHaveBeenCalled();
  expect(themedAlert.alert).toHaveBeenCalledWith('Add feedback first', 'Write feedback before choosing Redo, so the student knows what to change.');
});

// The server refuses a Redo without written feedback (422, W7 PR 7.3 fix round 1). If one gets
// through (an older build, or feedback the server reads as blank), the review shows the
// server's message and keeps the grade, the feedback and the draft.
it('shows the server refusal of a blank redo and keeps the review', async () => {
  const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, rubric: null, updated_at: '2026-10-22T00:00:00.123456Z' };
  mockApi.submission.mockResolvedValue({ submission });
  mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
  const { ApiError } = jest.requireActual('@/lib/api');
  const message = 'Write feedback before choosing Redo, so the student knows what to change.';
  mockApi.gradeSubmission.mockRejectedValue(new ApiError(message, 422));
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { retry: false, gcTime: Infinity } } }); clients.push(client);
  const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
  await act(async () => {});
  fireEvent.press(screen.getByLabelText('Request redo'));
  fireEvent.changeText(screen.getByLabelText('Feedback for student'), 'Look again');
  const storage = jest.requireMock('@/lib/submission-storage');
  storage.clearGradingDraft.mockClear();
  await act(async () => { fireEvent.press(screen.getByLabelText('Save redo request')); });
  expect(mockApi.gradeSubmission).toHaveBeenCalledTimes(1);
  expect(themedAlert.alert).toHaveBeenCalledWith('Could not save grade', message);
  expect(screen.getByLabelText('Save redo request')).toBeTruthy();
  expect(screen.getByLabelText('Feedback for student').props.value).toBe('Look again');
  expect(storage.clearGradingDraft).not.toHaveBeenCalled();
  expect(mockMarkSent).not.toHaveBeenCalled();
});

it('lets a redo with written feedback skip the rubric, and keeps unrated comments from being dropped', async () => {
  const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, updated_at: '2026-10-22T00:00:00.123456Z', rubric: { id: 1, title: 'Quality', description: null, criteria: [{ id: 12, title: 'Correctness', description: 'Cases pass', position: 0, rating: null, feedback: null }] } };
  mockApi.submission.mockResolvedValue({ submission });
  mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
  mockApi.gradeSubmission.mockResolvedValue({ submission: { ...submission, grade: 'R', feedback: 'Trace the loop first' } });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { retry: false, gcTime: Infinity } } }); clients.push(client);
  const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
  await act(async () => {});
  fireEvent.press(screen.getByLabelText('Request redo'));
  fireEvent.changeText(screen.getByLabelText('Feedback for student'), 'Trace the loop first');
  fireEvent.changeText(screen.getByLabelText('Feedback for Correctness'), 'Unrated note');
  await act(async () => { fireEvent.press(screen.getByLabelText('Save redo request')); });
  expect(themedAlert.alert).toHaveBeenCalledWith('Rate the commented criteria', expect.stringContaining('or clear those comments'));
  expect(mockApi.gradeSubmission).not.toHaveBeenCalled();
  fireEvent.changeText(screen.getByLabelText('Feedback for Correctness'), '');
  await act(async () => { fireEvent.press(screen.getByLabelText('Save redo request')); });
  expect(themedAlert.alert).not.toHaveBeenCalledWith('Complete the rubric', expect.anything());
  expect(mockApi.gradeSubmission).toHaveBeenCalledWith(41, 'R', 'Trace the loop first', submission.updated_at, []);
});

it('retains Back while a submission loads and after failure', async () => {
  mockApi.submission.mockImplementation(() => new Promise(() => {}));
  mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity } } });
  clients.push(client);
  const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
  expect(screen.getByRole('button', { name: /Back to/ })).toBeTruthy();
  mockApi.submission.mockRejectedValue(new Error('Synthetic submission failure'));
  await act(async () => { await client.resetQueries(); });
  expect(screen.getByText('Synthetic submission failure')).toBeTruthy();
  expect(screen.getByRole('button', { name: /Back to/ })).toBeTruthy();
});

it('links the submission lesson title to its native lesson', async () => {
  const submission = { ...demoStaffSubmissions[0], id: 41, lesson_id: 42 };
  mockApi.submission.mockResolvedValue({ submission });
  mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity } } }); clients.push(client);
  const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
  fireEvent.press(await screen.findByRole('link', { name: `Open lesson: ${submission.lesson_title}` }));
  expect(mockPush).toHaveBeenCalledWith('/lesson/42');
});

it.each([
  { fontScale: 1, flexDirection: 'row' },
  { fontScale: 3.57, flexDirection: 'column' },
] as const)('lays out Previous, the queue position and Next as a $flexDirection at font scale $fontScale', async ({ fontScale, flexDirection }) => {
  const window = Dimensions.get('window');
  Dimensions.set({ window: { ...window, fontScale }, screen: { ...Dimensions.get('screen'), fontScale } });
  try {
    mockQueue = 'test-queue';
    const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, rubric: null };
    mockApi.submission.mockResolvedValue({ submission });
    mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
    const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { gcTime: Infinity } } });
    clients.push(client);
    client.setQueryData(['grading-navigation', 'csg', 7, mockQueue], { submissions: [submission] });
    const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
    await act(async () => {});
    // Stacked at large text, both buttons keep the full width instead of running off the screen.
    expect(screen.getByTestId('submission-queue-navigation')).toHaveStyle({ flexDirection });
    expect(screen.getByText('1 of 1').props.maxFontSizeMultiplier).toBe(fontScaleLimits.utility);
    for (const label of ['Previous', 'Next']) expect(screen.getByText(label).props.maxFontSizeMultiplier).toBe(fontScaleLimits.utility);
  } finally {
    Dimensions.set({ window, screen: Dimensions.get('screen') });
  }
});

it.each([
  { fontScale: 1, flexDirection: 'row', flex: 1 },
  { fontScale: 3.57, flexDirection: 'column', flex: undefined },
] as const)('lays out the student relationship cards as a $flexDirection at font scale $fontScale', async ({ fontScale, flexDirection, flex }) => {
  const window = Dimensions.get('window');
  Dimensions.set({ window: { ...window, fontScale }, screen: { ...Dimensions.get('screen'), fontScale } });
  try {
    mockCohortId = String(demoStudentProgress.cohort.id);
    const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, rubric: null };
    mockApi.submission.mockResolvedValue({ submission });
    mockApi.studentProgress.mockResolvedValue(demoStudentProgress);
    mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
    const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { gcTime: Infinity } } });
    clients.push(client);
    const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
    await act(async () => {});
    expect(screen.getByTestId('submission-relationship-row')).toHaveStyle({ flexDirection });
    const healthButton = screen.getByRole('button', { name: `Open ${submission.user_name}'s student health` });
    const messageButton = screen.getByRole('button', { name: `Message ${submission.user_name} in ${demoStudentProgress.cohort.name}` });
    for (const button of [healthButton, messageButton]) {
      const style = StyleSheet.flatten(button.props.style);
      expect(style.flex).toBe(flex);
      expect(style.paddingHorizontal).toBeGreaterThan(0);
      expect(style.paddingVertical).toBeGreaterThan(0);
    }
    for (const label of ['Student health', `Message in ${demoStudentProgress.cohort.name}`]) {
      const text = screen.getByText(label);
      expect(text.props.maxFontSizeMultiplier).toBe(fontScaleLimits.utility);
      expect(StyleSheet.flatten(text.props.style).flexShrink).toBe(1);
    }
  } finally {
    cleanup();
    Dimensions.set({ window, screen: Dimensions.get('screen') });
  }
});

it('advances to the next attempt only after the selected grade is saved', async () => {
  mockQueue = 'test-queue';
  const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, rubric: null };
  mockApi.submission.mockResolvedValue({ submission });
  mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
  mockApi.gradeSubmission.mockResolvedValue({ submission: { ...submission, grade: 'A' } });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { gcTime: Infinity } } });
  clients.push(client);
  client.setQueryData(['grading-navigation', 'csg', 7, mockQueue], { submissions: [submission, { id: 42, cohort_id: 4, user_id: 81 }] });
  const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
  await act(async () => {});
  fireEvent.press(screen.getByLabelText('Select grade A'));
  expect(mockReplace).not.toHaveBeenCalled();
  expect(mockApi.gradeSubmission).not.toHaveBeenCalled();
  await act(async () => { fireEvent.press(screen.getByLabelText('Save grade A')); });
  expect(mockReplace).toHaveBeenCalledWith({ pathname: '/staff/submission/[id]', params: { id: '42', queue: 'test-queue', cohort_id: '4', student_id: '81' } });
});

it('expires the GitHub save notice after 30 seconds while staying mounted on the last queue item', async () => {
  jest.useFakeTimers();
  try {
    mockQueue = 'test-queue';
    const submission = {
      ...demoStaffSubmissions[0],
      id: 41,
      latest_submission_id: 41,
      grade: null,
      feedback: null,
      rubric: null,
      github_issue_delivery: null,
    };
    mockApi.submission.mockResolvedValue({ submission });
    mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
    mockApi.gradeSubmission.mockResolvedValue({
      submission: {
        ...submission,
        grade: 'R',
        feedback: 'Handle empty input',
        github_issue_delivery: {
          status: 'pending',
          action: 'open_or_comment',
          issue_url: null,
          attempts: 0,
          last_error: null,
          delivered_at: null,
          updated_at: '2026-11-25T12:00:00Z',
        },
      },
    });
    const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { gcTime: Infinity } } });
    clients.push(client);
    client.setQueryData(['grading-navigation', 'csg', 7, mockQueue], { submissions: [submission] });
    const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
    await act(async () => {});
    fireEvent.press(screen.getByLabelText('Request redo'));
    fireEvent.changeText(screen.getByLabelText('Feedback for student'), 'Handle empty input');
    await act(async () => { fireEvent.press(screen.getByLabelText('Save redo request')); });
    expect(screen.getByText('Redo saved · GitHub issue queued')).toBeTruthy();
    await act(async () => { jest.advanceTimersByTime(31_000); });
    expect(screen.queryByText('Redo saved · GitHub issue queued')).toBeNull();
  } finally {
    jest.useRealTimers();
  }
});

it('grades a Pass / Redo submission with Pass, picked from the rubric until the reviewer chooses', async () => {
  const criteria = [{ id: 12, title: 'Correctness', description: 'Cases pass', position: 0, rating: null, feedback: null }, { id: 13, title: 'Style', description: 'Reads well', position: 1, rating: null, feedback: null }];
  const submission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, grading_scale: 'pass_redo' as const, updated_at: '2026-10-22T00:00:00.123456Z', rubric: { id: 1, title: 'Quality', description: null, criteria } };
  mockApi.submission.mockResolvedValue({ submission });
  mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
  mockApi.gradeSubmission.mockResolvedValue({ submission: { ...submission, grade: 'P' } });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { retry: false, gcTime: Infinity } } }); clients.push(client);
  const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
  await act(async () => {});
  expect(screen.queryByLabelText('Select grade A')).toBeNull();
  const ratings = () => screen.getAllByRole('button', { name: 'Meets' });
  await act(async () => { fireEvent.press(ratings()[0]); });
  expect(screen.queryByText('Suggested from rubric')).toBeNull();
  await act(async () => { fireEvent.press(ratings()[1]); });
  expect(screen.getByText('Suggested from rubric')).toBeTruthy();
  await act(async () => { fireEvent.press(screen.getAllByRole('button', { name: 'Revision' })[0]); });
  expect(screen.getByLabelText('Save redo request')).toBeTruthy();
  // A grade chosen by hand wins over later ratings.
  await act(async () => { fireEvent.press(screen.getByLabelText('Select Pass')); });
  await act(async () => { fireEvent.press(screen.getAllByRole('button', { name: 'Revision' })[1]); });
  await act(async () => { fireEvent.press(screen.getByLabelText('Save Pass')); });
  expect(mockApi.gradeSubmission).toHaveBeenCalledWith(41, 'P', '', submission.updated_at, [{ rubric_criterion_id: 12, rating: 'redo', feedback: '' }, { rubric_criterion_id: 13, rating: 'redo', feedback: '' }]);
});

describe('restored drafts and grades off the current scale', () => {
  const storage = jest.requireMock('@/lib/submission-storage') as { loadGradingDraft: jest.Mock; gradingDraftMatches: jest.Mock; saveGradingDraft: jest.Mock };
  const criteria = [{ id: 12, title: 'Correctness', description: 'Cases pass', position: 0, rating: null, feedback: null }, { id: 13, title: 'Style', description: 'Reads well', position: 1, rating: null, feedback: null }];
  const passSubmission = { ...demoStaffSubmissions[0], id: 41, latest_submission_id: 41, grade: null, feedback: null, grading_scale: 'pass_redo' as const, updated_at: '2026-10-22T00:00:00.123456Z', rubric: { id: 1, title: 'Quality', description: null, criteria } };
  const rated = { 12: { rating: 'meets', feedback: '' }, 13: { rating: 'meets', feedback: '' } };
  const draft = (extra: object) => ({ grade: 'P', feedback: 'Draft feedback', criterion_results: rated, base_submission_updated_at: passSubmission.updated_at, saved_at: '2026-10-22T01:00:00Z', ...extra });
  afterEach(() => { storage.loadGradingDraft.mockResolvedValue(null); storage.gradingDraftMatches.mockReset(); });

  async function open(submission: object) {
    mockApi.submission.mockResolvedValue({ submission });
    mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
    const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { retry: false, gcTime: Infinity } } }); clients.push(client);
    const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
    await act(async () => {});
    await act(async () => {});
    return screen;
  }

  it.each([false, true])('checks the exact draft revision against the refreshed submission after a cold restore (changed=%s)', async (changed) => {
    const hydrated = { ...passSubmission, updated_at: '2026-10-22T00:00:00.123000Z' };
    const current = changed ? { ...passSubmission, updated_at: '2026-10-22T00:00:00.123457Z' } : passSubmission;
    const savedDraft = draft({ grade_source: 'rubric' });
    storage.loadGradingDraft.mockResolvedValue(savedDraft);
    storage.gradingDraftMatches.mockImplementation((saved, version) => saved.base_submission_updated_at === version);
    let resolveSubmission!: (data: { submission: typeof current }) => void;
    mockApi.submission.mockReturnValue(new Promise((resolve) => { resolveSubmission = resolve; }));
    mockApi.feedbackSnippets.mockResolvedValue({ feedback_snippets: [] });
    mockApi.gradeSubmission.mockResolvedValue({ submission: { ...current, grade: 'P' } });
    const client = new QueryClient({ defaultOptions: {
      queries: { retry: false, staleTime: 60_000, gcTime: Infinity },
      mutations: { retry: false, gcTime: Infinity },
    } });
    clients.push(client);
    client.setQueryData(learningKeys.submission(7, 41), { submission: hydrated });
    const screen = render(<QueryClientProvider client={client}><StaffSubmissionScreen /></QueryClientProvider>);
    expect(storage.loadGradingDraft).not.toHaveBeenCalled();
    await act(async () => { resolveSubmission({ submission: current }); });
    expect(screen.getByDisplayValue('Draft feedback')).toBeTruthy();
    expect(storage.gradingDraftMatches).toHaveBeenCalledWith(savedDraft, current.updated_at);
    if (changed) {
      expect(screen.getByText(/This submission changed after the draft was saved/)).toBeTruthy();
      expect(screen.getByLabelText('Save Pass')).toBeDisabled();
    } else {
      expect(screen.queryByText(/This submission changed after the draft was saved/)).toBeNull();
      expect(screen.getByLabelText('Save Pass')).toBeEnabled();
      await act(async () => { fireEvent.press(screen.getByLabelText('Save Pass')); });
      expect(mockApi.gradeSubmission).toHaveBeenCalledWith(41, 'P', 'Draft feedback', passSubmission.updated_at, expect.any(Array));
    }
  });

  it('keeps a restored rubric-picked grade following the ratings', async () => {
    storage.loadGradingDraft.mockResolvedValue(draft({ grade_source: 'rubric' }));
    storage.gradingDraftMatches.mockReturnValue(true);
    const screen = await open(passSubmission);
    expect(screen.getByText('Suggested from rubric')).toBeTruthy();
    await act(async () => { fireEvent.press(screen.getAllByRole('button', { name: 'Revision' })[0]); });
    expect(screen.getByLabelText('Save redo request')).toBeTruthy();
    expect(storage.saveGradingDraft).toHaveBeenCalledWith(7, 41, expect.objectContaining({ grade: 'P', grade_source: 'rubric' }));
  });

  it.each([[{ grade_source: 'manual' }], [{}]])('keeps a restored hand-picked grade (or one from an older draft, %j) pinned', async (extra) => {
    storage.loadGradingDraft.mockResolvedValue(draft(extra));
    storage.gradingDraftMatches.mockReturnValue(true);
    const screen = await open(passSubmission);
    expect(screen.queryByText('Suggested from rubric')).toBeNull();
    await act(async () => { fireEvent.press(screen.getAllByRole('button', { name: 'Revision' })[0]); });
    expect(screen.getByLabelText('Save Pass')).toBeTruthy();
  });

  it('shows a historical A on a Pass / Redo curriculum but asks for a current-scale grade', async () => {
    mockApi.gradeSubmission.mockResolvedValue({ submission: { ...passSubmission, rubric: null, grade: 'P' } });
    const screen = await open({ ...passSubmission, rubric: null, grade: 'A', feedback: 'Old' });
    expect(screen.getByText('GRADE A')).toBeTruthy();
    expect(screen.queryByLabelText('Save grade A')).toBeNull();
    expect(screen.getByLabelText('Save review')).toBeDisabled();
    await act(async () => { fireEvent.press(screen.getByLabelText('Select Pass')); });
    await act(async () => { fireEvent.press(screen.getByLabelText('Save Pass')); });
    expect(mockApi.gradeSubmission).toHaveBeenCalledWith(41, 'P', 'Old', passSubmission.updated_at, []);
  });

  it('drops a restored grade from the other scale', async () => {
    storage.loadGradingDraft.mockResolvedValue(draft({ grade: 'B', grade_source: 'manual' }));
    storage.gradingDraftMatches.mockReturnValue(true);
    const screen = await open(passSubmission);
    expect(screen.queryByLabelText('Save grade B')).toBeNull();
    expect(screen.getByLabelText('Save review')).toBeDisabled();
  });

  it('never offers Select B on a Pass / Redo curriculum: the B suggestion is out of date', async () => {
    const suggestion = { outcome: 'suggest_b', suggested_grade: 'B', stale: false, stale_for_current_policy: false };
    const screen = await open({ ...passSubmission, rubric: null, grade_suggestion: suggestion });
    expect(screen.getByText('Out of date')).toBeTruthy();
    expect(screen.queryByRole('button', { name: 'Select B' })).toBeNull();
  });
});
