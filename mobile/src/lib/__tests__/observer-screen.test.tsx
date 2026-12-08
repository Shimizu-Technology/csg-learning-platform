import { fireEvent, render, screen, waitFor } from '@testing-library/react-native';
import { ScrollView } from 'react-native';
import { Directory, Paths } from 'expo-file-system';
import { resolveClassTimeZone } from '@/lib/school-time';
import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';
import ObserverScreen from '../../app/(app)/observer/[...view]';

const mockRequest = jest.fn();
const mockPush = jest.fn();
const mockGradeProgressCsv = jest.fn();
const mockListCache = jest.fn();
const mockCreateDirectory = jest.fn();
const mockDeleteDirectory = jest.fn();
const mockWriteFile = jest.fn();
const mockShare = jest.fn();
const mockSession = {
  user: { role: 'observer' } as { role: string; time_zone?: string },
  deviceZone: undefined as string | undefined,
  schoolActivationOn: false,
  updateTimeZone: jest.fn(),
  availableSchools: [{ slug: 'csg' }, { slug: 'actualize' }],
  schoolScope: 'csg',
  api: { request: mockRequest, gradeProgressCsv: mockGradeProgressCsv },
};
let mockView: string[];
jest.mock('expo-router', () => ({
  useLocalSearchParams: () => ({ view: mockView, cohort_id: '11' }),
  useRouter: () => ({ push: mockPush }),
  useIsFocused: () => true,
}));
jest.mock('@/providers/session-provider', () => ({ useSession: () => mockSession }));
jest.mock('@/lib/school-brand', () => ({ useSchoolBrand: () => ({ schoolName: 'Bay Lab School' }) }));
jest.mock('expo-file-system', () => {
  class Directory {
    name: string;
    constructor(_parent: unknown, name: string) { this.name = name; }
    create() { mockCreateDirectory(this.name); }
    delete() { mockDeleteDirectory(this.name); }
  }
  class File {
    uri: string;
    constructor(directory: Directory, name: string) { this.uri = `${directory.name}/${name}`; }
    write(csv: string) { mockWriteFile(csv); }
  }
  return { Directory, File, Paths: { cache: { list: () => mockListCache() } } };
});
jest.mock('expo-sharing', () => ({
  isAvailableAsync: async () => true,
  shareAsync: (uri: string) => mockShare(uri),
}));
jest.mock('react-native-safe-area-context', () => ({ SafeAreaView: ({ children }: React.PropsWithChildren) => children }));
jest.mock('@/lib/api', () => ({
  ApiError: class extends Error {
    status?: number;
    code?: string;
    constructor(message: string, mockStatus?: number, mockCode?: string) {
      super(message);
      this.status = mockStatus;
      this.code = mockCode;
    }
  },
}));
jest.mock('@/components/ui/button', () => {
  const { Text, Pressable } = jest.requireActual('react-native');
  return { Button: ({ label, onPress }: { label: string; onPress: () => void }) =>
    <Pressable onPress={onPress} accessibilityRole="button"><Text>{label}</Text></Pressable> };
});
jest.mock('@/components/ota-update-notice', () => {
  const { View } = jest.requireActual('react-native');
  return { OtaUpdateNotice: (props: object) => <View testID="ota-update-notice" {...props} /> };
});
jest.mock('@/components/time-zone-settings', () => {
  const { Text, TextInput } = jest.requireActual('react-native');
  const { useKeepInputProps } = jest.requireActual('@/hooks/use-keep-input-above-keyboard');
  // Takes the screen's keyboard handling through context, as the real settings' search does.
  return { TimeZoneSettings: () => <><Text>Time zone</Text><TextInput accessibilityLabel="Search time zones" {...useKeepInputProps()} /></> };
});
jest.mock('@/components/screen-states', () => ({
  LoadingState: () => null,
}));
jest.mock('@/providers/theme-provider', () => ({
  makeStyles: (make: (theme: unknown) => unknown) => () => make({
    colors: { surface: { page: '#fff' }, text: { strong: '#111', body: '#333' } },
  }),
}));

const { ApiError } = jest.requireMock('@/lib/api');
const cohort = { id: 11, name: 'Bay Lab Cohort', modules: [{ id: 31, name: 'Foundations', lessons: [{ id: 71, title: 'First exercise' }] }] };
const fixtures: Record<string, unknown> = {
  '/api/v1/dashboard': { cohort_count: 1, learner_count: 1 },
  '/api/v1/cohorts': { cohorts: [{ ...cohort, active_count: 1, curriculum_name: 'Web Foundations' }] },
  '/api/v1/cohorts/11': { cohort },
  '/api/v1/cohorts/11/enrollments': { enrollments: [{ id: 1, user: { id: 2, full_name: 'Demo Learner' }, status: 'active' }] },
  '/api/v1/grading_queue?filter=all&cohort_id=11&page=1': { submissions: [{ id: 49, user_name: 'Demo Learner', content_block_title: 'Build a page', grade: 'A' }] },
  '/api/v1/lessons/71?cohort_id=11': { lesson: { title: 'First exercise', content_blocks: [{ id: 91, body: 'Start with a heading.', knowledge_check: { prompt: 'Which element is a heading?', options: ['h1', 'p'] } }] } },
  '/api/v1/cohorts/11/files': { class_files: [{ id: 81, title: 'Course handout', kind: 'doc' }] },
  '/api/v1/cohorts/11/office_hours': { upcoming: [{ office_hour_id: 36, title: 'Live class', starts_at: '2026-12-02T06:00:00Z', timezone: 'Pacific/Guam' }] },
  '/api/v1/staff/private_meetings?cohort_id=11': { cohorts: [{ bookings: [] }] },
};

beforeEach(() => {
  jest.clearAllMocks();
  mockSession.user = { role: 'observer', time_zone: undefined };
  mockSession.deviceZone = undefined;
  mockSession.schoolActivationOn = false;
  mockRequest.mockImplementation(async (path: string) => {
    if (path in fixtures) return fixtures[path];
    if (path.includes('/99')) throw new ApiError('Forbidden', 403, 'observer_read_only');
    throw new ApiError('Missing', 404);
  });
});

it.each([
  ['school', 'School overview'],
  ['cohorts/11', 'Bay Lab Cohort'],
  ['cohorts/11/roster', 'Demo Learner · Active'],
  ['cohorts/11/grading', 'Build a page · Demo Learner · A'],
  ['lessons/71', 'Start with a heading.'],
  ['cohorts/11/files', 'Course handout'],
  ['cohorts/11/meetings', 'Live class'],
])('renders %s without editing or meeting controls', async (path, content) => {
  mockView = path.split('/');
  render(<ObserverScreen />);
  expect(await screen.findByText(content, { exact: false })).toBeTruthy();
  expect(screen.queryByRole('button', { name: /add|edit|save|upload|join|submit/i })).toBeNull();
  expect(mockRequest.mock.calls.every(([, options]) => options.method === undefined)).toBe(true);
});

it('shows checkpoint prompts and options without an answer control', async () => {
  mockView = ['lessons', '71'];
  render(<ObserverScreen />);
  expect(await screen.findByText('Which element is a heading?')).toBeTruthy();
  expect(screen.getByText('h1')).toBeTruthy();
  expect(screen.getByText('p')).toBeTruthy();
  expect(screen.queryByRole('button', { name: /h1|submit answer/i })).toBeNull();
});

it('cleans up an older grade export and keeps the current shared file', async () => {
  mockView = ['cohorts', '11', 'grading'];
  mockRequest.mockResolvedValueOnce({ cohort: { ...cohort, grade_progress_csv_available: true } });
  mockListCache.mockReturnValue([
    new Directory(Paths.cache, 'observer-export-previous'),
    new Directory(Paths.cache, 'unrelated-cache'),
  ]);
  mockGradeProgressCsv.mockResolvedValue('Grade\nA');
  render(<ObserverScreen />);

  fireEvent.press(await screen.findByRole('button', { name: 'Download grades CSV' }));
  await waitFor(() => expect(mockShare).toHaveBeenCalledWith(expect.stringMatching(/^observer-export-.*\/cohort-11-grades\.csv$/)));
  expect(mockGradeProgressCsv).toHaveBeenCalledWith(11);
  expect(mockWriteFile).toHaveBeenCalledWith('Grade\nA');
  expect(mockCreateDirectory).toHaveBeenCalledTimes(1);
  expect(mockDeleteDirectory.mock.calls).toEqual([['observer-export-previous']]);
});

it.each(['cohorts/11/settings', 'lessons/99', 'lessons/98'])('offers a neutral recovery for %s', async (path) => {
  mockView = path.split('/');
  render(<ObserverScreen />);
  await waitFor(() => expect(screen.getByText("This page isn't available with observer access.")).toBeTruthy());
  fireEvent.press(screen.getByRole('button', { name: 'Back to cohort overview' }));
  expect(mockPush).toHaveBeenCalledWith('/observer/cohorts/11');
  expect(mockRequest).toHaveBeenCalledTimes(path.includes('settings') ? 0 : 1);
  expect(screen.queryByRole('button', { name: /retry|try again/i })).toBeNull();
});

it('does not mount observer reads for staff', () => {
  mockView = ['school'];
  mockSession.user = { role: 'instructor' };
  render(<ObserverScreen />);
  expect(screen.queryByText('School overview')).toBeNull();
  expect(mockRequest).not.toHaveBeenCalled();
});


it('hides Profile navigation and settings for a matching clock with activation off', async () => {
  mockView = ['profile'];
  mockSession.user.time_zone = resolveClassTimeZone();
  mockSession.deviceZone = resolveClassTimeZone();
  render(<ObserverScreen />);
  expect(screen.queryByRole('button', { name: 'Profile' })).toBeNull();
  expect(screen.queryByText('Time zone')).toBeNull();
  expect(screen.getByText("This page isn't available with observer access.")).toBeTruthy();
});

it('offers Profile and an in-screen return to school when activation is on', () => {
  mockView = ['profile'];
  mockSession.schoolActivationOn = true;
  render(<ObserverScreen />);
  expect(screen.getByRole('button', { name: 'Profile' })).toBeTruthy();
  expect(screen.getByText('Time zone')).toBeTruthy();
  fireEvent.press(screen.getByRole('button', { name: 'Back to school' }));
  expect(mockPush).toHaveBeenCalledWith('/observer/school');
});

it('keeps the time zone search above the keyboard, with taps landing while it is open', () => {
  mockView = ['profile'];
  mockSession.schoolActivationOn = true;
  render(<ObserverScreen />);
  const scroll = expectKeptAboveKeyboard(screen.getByLabelText('Search time zones'));
  expect({ insets: scroll.props.automaticallyAdjustKeyboardInsets, taps: scroll.props.keyboardShouldPersistTaps }).toEqual({ insets: true, taps: 'handled' });
  expect(screen.getByRole('header', { name: 'Profile' }).props.maxFontSizeMultiplier).toBeDefined();
});

it('docks the update notice under the ScrollView, so the last roster or grading row scrolls clear of it', async () => {
  mockView = ['cohorts', '11', 'roster'];
  render(<ObserverScreen />);
  expect(await screen.findByText('Demo Learner · Active')).toBeTruthy();
  const notice = screen.getByTestId('ota-update-notice');
  expect(notice.props).toMatchObject({ active: true });
  expect(notice.props.inline).toBeUndefined();
  // Outside the ScrollView: the scroll area ends above the card instead of running under it.
  const [scroll] = screen.UNSAFE_getAllByType(ScrollView);
  expect(scroll.findAll((node) => node === notice)).toHaveLength(0);
});
