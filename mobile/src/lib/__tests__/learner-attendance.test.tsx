import { render, screen, within } from '@testing-library/react-native';
import { Dimensions } from 'react-native';
import { LearnerAttendance } from '@/components/learner-attendance';
import type { components } from '@/lib/api.generated';

const mockAttendance: components['schemas']['AttendanceHistory'] = {
  full_name: 'Native Learner',
  cohort_name: 'QA Program',
  summary: {
    attendance_sessions_taken: 1,
    absences: 0,
    lates: 0,
    excused: 0,
    at_or_over_attendance_threshold: false,
  },
  history: [{ id: 1, title: 'Review the project together', class_date: '2026-11-30', status: 'present' }],
};

jest.mock('@tanstack/react-query', () => ({ useQuery: () => ({ data: mockAttendance }) }));
jest.mock('lucide-react-native', () => ({}));
jest.mock('@/providers/session-provider', () => ({
  useSession: () => ({ api: {}, user: { id: 1 }, schoolScope: 'school-1' }),
}));

afterEach(() => jest.restoreAllMocks());

it.each([
  { fontScale: 1, flexDirection: 'row', alignItems: 'center' },
  { fontScale: 3.12, flexDirection: 'column', alignItems: 'stretch' },
] as const)('renders attendance history as a $flexDirection at font scale $fontScale', ({ fontScale, flexDirection, alignItems }) => {
  const getDimensions = Dimensions.get.bind(Dimensions);
  jest.spyOn(Dimensions, 'get').mockImplementation((kind) => {
    const dimensions = getDimensions(kind);
    return kind === 'window' ? { ...dimensions, fontScale } : dimensions;
  });

  render(<LearnerAttendance cohortId={1} />);

  const row = screen.getByTestId('learner-attendance-row');
  expect(row).toHaveStyle({ flexDirection, alignItems });
  const history = within(row);
  expect(history.getByText('Review the project together')).toBeVisible();
  const date = history.getByText('Nov 30, 2026');
  expect(date).toBeVisible();
  expect(date).not.toHaveProp('numberOfLines');
  expect(history.getByText('Present')).toBeVisible();
  expect(screen.getByText('1 recorded · 0 missed · 0 late · 0 excused')).toBeVisible();
});
