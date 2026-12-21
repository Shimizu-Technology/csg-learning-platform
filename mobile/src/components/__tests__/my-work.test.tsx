import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react-native';
import MyWork from '@/app/(app)/my-work';
import { themedAlert } from '@/lib/alerts';

const mockPush = jest.fn();
const mockMyWork = jest.fn();
const mockCreateCohortDm = jest.fn();
let mockFocusCallback: (() => void | (() => void)) | null = null;
let mockFocusCleanup: (() => void) | null = null;

function simulateBlur() {
  act(() => {
    mockFocusCleanup?.();
    mockFocusCleanup = null;
  });
}

function simulateFocus() {
  act(() => {
    const cleanup = mockFocusCallback?.();
    mockFocusCleanup = typeof cleanup === 'function' ? cleanup : null;
  });
}

jest.mock('@/lib/alerts', () => ({
  themedAlert: { alert: jest.fn() },
}));
jest.mock('expo-router', () => ({
  useRouter: () => ({ push: mockPush }),
  useLocalSearchParams: () => ({ cohort_id: '4' }),
  useFocusEffect: (cb: () => void | (() => void)) => {
    const { useEffect } = jest.requireActual('react');
    useEffect(() => {
      mockFocusCallback = cb;
      const cleanup = cb();
      mockFocusCleanup = typeof cleanup === 'function' ? cleanup : null;
      return () => {
        mockFocusCleanup?.();
        mockFocusCleanup = null;
        if (mockFocusCallback === cb) mockFocusCallback = null;
      };
    }, [cb]);
  },
}));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => (name === '__esModule' ? false : () => null) }));
jest.mock('react-native-safe-area-context', () => ({ SafeAreaView: jest.requireActual('react-native').View }));
jest.mock('@/components/back-button', () => ({ BackButton: () => null }));
jest.mock('@/components/authored-content', () => ({
  AuthoredContent: ({ body }: { body: string }) => {
    const { Text } = jest.requireActual('react-native');
    return <Text>{body}</Text>;
  },
}));
jest.mock('@/providers/session-provider', () => ({
  useSession: () => ({
    user: { id: 12, is_staff: false },
    api: { myWork: mockMyWork, createCohortDm: mockCreateCohortDm },
  }),
}));

describe('MyWork screen', () => {
  let client: QueryClient;

  beforeEach(() => {
    jest.clearAllMocks();
    client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity }, mutations: { retry: false, gcTime: Infinity } } });
    mockMyWork.mockResolvedValue({
      my_work: {
        cohort: { id: 4, name: 'Cohort 3' },
        read_only: false,
        review_response_time: 'usually within 1 business day',
        reviewer: { id: 2, full_name: 'Leon Shimizu' },
        contact: { id: 2, full_name: 'Leon Shimizu' },
        counts: { needs_you: 1, waiting: 1, graded: 0 },
        needs_you: [
          {
            submission_id: 101,
            status: 'redo',
            cohort_id: 4,
            lesson_id: 22,
            content_block_id: 88,
            lesson_title: 'Loops Exercise',
            block_title: 'FizzBuzz',
            module_name: 'Week 2',
            week: 2,
            attempt: 1,
            grade: 'R',
            feedback: 'Check your boundary condition.',
            submitted_at: '2026-11-20T00:00:00Z',
            graded_at: '2026-11-21T00:00:00Z',
            grader: { id: 2, full_name: 'Leon Shimizu' },
            submission_type: 'text',
            submissions_closed: false,
            can_resubmit: true,
            ask_to: { id: 2, full_name: 'Leon Shimizu' },
          },
        ],
        waiting: [
          {
            submission_id: 102,
            status: 'waiting',
            cohort_id: 4,
            lesson_id: 23,
            content_block_id: 89,
            lesson_title: 'Arrays Exercise',
            block_title: 'Map and Filter',
            module_name: 'Week 2',
            week: 2,
            attempt: 1,
            grade: null,
            feedback: null,
            submitted_at: '2026-11-22T00:00:00Z',
            graded_at: null,
            grader: null,
            submission_type: 'text',
            submissions_closed: false,
            can_resubmit: false,
            ask_to: null,
            expected_review_on: '2026-11-24',
          },
        ],
        graded: [],
      },
    });
    mockCreateCohortDm.mockResolvedValue({ direct_conversation: { id: 55 } });
  });

  afterEach(() => {
    cleanup();
    client.clear();
  });

  it.each([null, 'none', 'project'])('keeps submissions separate from reviews for %s', async review_offer => {
    const first = { submission_id: 1, lesson_title: 'First', attempt: 1, course_review_included: true, status: 'waiting' };
    const second = { ...first, submission_id: 2, lesson_title: 'Second', course_review_included: false, expected_review_on: '2030-06-03' };
    mockMyWork.mockResolvedValueOnce({ my_work: {
      review_offer, needs_you: [], counts: { needs_you: 0, waiting: 2, graded: 1 },
      waiting: [first, second], submitted: review_offer ? [{ ...second, status: 'submitted', submission_id: 3, lesson_title: 'Third' }] : undefined,
      graded: [{ ...first, submission_id: 4, lesson_title: 'Fourth', status: 'graded', feedback: 'Clear work.', grade: 'A' }],
    } });
    const view = render(<QueryClientProvider client={client}><MyWork /></QueryClientProvider>);
    await view.findByText('First');
    if (review_offer) {
      if (review_offer === 'none') expect(view.queryByRole('tab', { name: /Waiting/ })).toBeNull();
      else {
        expect(view.getByText('Your instructor will review your project.')).toBeTruthy();
        expect(view.queryByText('Second')).toBeNull();
        expect(view.getByRole('tab', { name: 'Waiting for review, 1' })).toBeTruthy();
      }
      fireEvent.press(view.getByRole('tab', { name: /Submitted/ }));
      expect(view.getByLabelText('Open Second, Submitted')).toBeTruthy();
      expect(view.getByLabelText('Open Third, Submitted')).toBeTruthy();
      expect(view.queryByText(/Feedback expected by/)).toBeNull();
    } else {
      expect(view.getByText(/Feedback expected by/)).toBeTruthy();
      expect(view.queryByRole('tab', { name: /Submitted/ })).toBeNull();
    }
    fireEvent.press(view.getByRole('tab', { name: review_offer ? /Graded/ : /Reviewed/ }));
    expect(view.getByText('Clear work.')).toBeTruthy();
  });

  // Side by side at the largest size, the tab labels broke mid-word and the badge left the title one letter wide.
  it.each([
    [1, { tabs: 'row', tabStretches: false, tabFlex: undefined, badgeUnderTitle: false }],
    [3, { tabs: 'column', tabStretches: true, tabFlex: undefined, badgeUnderTitle: true }],
  ])('at text scale %s lays out the tabs and status badge to fit', async (fontScale, expected) => {
    const { Dimensions, StyleSheet } = jest.requireActual('react-native');
    const window = Dimensions.get('window');
    const screenSize = Dimensions.get('screen');
    const hostView = (node: { parent: unknown } | null) => { let up = node?.parent as { type?: unknown; parent: unknown } | null; while (up && up.type !== 'View') up = up.parent as typeof up; return up; };
    Dimensions.set({ window: { ...window, fontScale }, screen: { ...screenSize, fontScale } });
    try {
      mockMyWork.mockResolvedValueOnce({ my_work: { review_offer: 'none', needs_you: [], waiting: [], graded: [], counts: {},
        submitted: [{ submission_id: 3, lesson_title: 'Harbor 1.3', attempt: 1, status: 'submitted' }] } });
      const view = render(<QueryClientProvider client={client}><MyWork /></QueryClientProvider>);
      const title = await view.findByText('Harbor 1.3');
      expect({
        tabs: StyleSheet.flatten(view.getByTestId('my-work-tabs').props.style).flexDirection,
        tabStretches: StyleSheet.flatten(view.getByRole('tab', { name: 'Submitted, 1' }).props.style).alignSelf === 'stretch',
        // flex: 1 would turn the tab's flexBasis into 0, so it shrinks instead of fitting its label.
        tabFlex: StyleSheet.flatten(view.getByRole('tab', { name: 'Submitted, 1' }).props.style).flex,
        badgeUnderTitle: view.getAllByText('Submitted').some(label => hostView(hostView(label)) === hostView(title)),
      }).toEqual(expected);
    } finally {
      Dimensions.set({ window, screen: screenSize });
    }
  });

  it('auto-selects Needs you, supports switching tabs, and opens DM from Ask about this feedback', async () => {
    const view = render(
      <QueryClientProvider client={client}>
        <MyWork />
      </QueryClientProvider>,
    );

    expect(await view.findByText('Loops Exercise · FizzBuzz')).toBeTruthy();
    expect(view.getByText('Check your boundary condition.')).toBeTruthy();

    fireEvent.press(view.getByText('Ask about this feedback'));
    await waitFor(() => expect(mockCreateCohortDm).toHaveBeenCalledWith(4, [2]));
    expect(mockPush).toHaveBeenCalledWith('/conversation/dm/55');

    fireEvent.press(view.getByRole('tab', { name: /Waiting/ }));
    expect(await view.findByText('Arrays Exercise · Map and Filter')).toBeTruthy();

    fireEvent.press(view.getByRole('tab', { name: /Reviewed/ }));
    expect(await view.findByText('No reviewed work yet')).toBeTruthy();
  });

  it('guards against duplicate DM requests and ignores resolution after unmount', async () => {
    let resolveDm: ((value: { direct_conversation: { id: number } }) => void) | undefined;
    mockCreateCohortDm.mockImplementation(
      () => new Promise((resolve) => { resolveDm = resolve; }),
    );
    const view = render(
      <QueryClientProvider client={client}>
        <MyWork />
      </QueryClientProvider>,
    );

    const askBtn = await view.findByText('Ask about this feedback');
    fireEvent.press(askBtn);
    fireEvent.press(askBtn);
    expect(mockCreateCohortDm).toHaveBeenCalledTimes(1);

    view.unmount();
    resolveDm?.({ direct_conversation: { id: 99 } });
    await Promise.resolve();
    expect(mockPush).not.toHaveBeenCalled();
  });

  it('suppresses stale DM success and rejection after blur and refocus, while uninterrupted rejection alerts', async () => {
    let resolveDm: ((value: { direct_conversation: { id: number } }) => void) | undefined;
    let rejectDm: ((reason?: unknown) => void) | undefined;
    mockCreateCohortDm.mockImplementationOnce(
      () => new Promise((resolve) => { resolveDm = resolve; }),
    );
    const view = render(
      <QueryClientProvider client={client}>
        <MyWork />
      </QueryClientProvider>,
    );

    const askBtn = await view.findByText('Ask about this feedback');
    fireEvent.press(askBtn);
    expect(mockCreateCohortDm).toHaveBeenCalledTimes(1);

    // Blur and refocus while request is pending (screen stays mounted; refocus also refreshes My Work).
    simulateBlur();
    simulateFocus();
    await waitFor(() => expect(mockMyWork).toHaveBeenCalledTimes(2));

    await act(async () => {
      resolveDm?.({ direct_conversation: { id: 77 } });
    });
    expect(mockPush).not.toHaveBeenCalled();
    expect(themedAlert.alert).not.toHaveBeenCalled();

    // Stale rejection after blur+refocus also suppresses alert, and unlocks for retry.
    mockCreateCohortDm.mockImplementationOnce(
      () => new Promise((_resolve, reject) => { rejectDm = reject; }),
    );
    fireEvent.press(view.getByText('Ask about this feedback'));
    simulateBlur();
    simulateFocus();
    await act(async () => {
      rejectDm?.(new Error('network'));
    });
    expect(themedAlert.alert).not.toHaveBeenCalled();

    // Uninterrupted focus rejection control case shows alert.
    mockCreateCohortDm.mockRejectedValueOnce(new Error('server error'));
    fireEvent.press(view.getByText('Ask about this feedback'));
    await waitFor(() => expect(themedAlert.alert).toHaveBeenCalledWith('Could not open conversation', 'Try again in a moment.'));
  });
});
