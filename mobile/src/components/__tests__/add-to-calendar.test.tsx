import { fireEvent, render, screen } from '@testing-library/react-native';
import { Linking } from 'react-native';

import { ScheduledSessionCalendar } from '@/components/add-to-calendar';
import { ThemeProvider } from '@/providers/theme-provider';

jest.mock('lucide-react-native', () => ({ CalendarPlus: () => null }));

jest.mock('@/lib/brand', () => ({
  brand: { schoolName: 'Demo School', appUrl: 'https://learn.example.test' },
}));

afterEach(() => jest.restoreAllMocks());

it.each(['live_class', 'office_hours'])('opens %s in Google Calendar beside the file action', (kind) => {
  const openURL = jest.spyOn(Linking, 'openURL').mockResolvedValue(undefined);
  render(
    <ThemeProvider>
      <ScheduledSessionCalendar schoolSlug="demo" path="/dashboard?cohort_id=8" session={{
        id: 42, kind, title: 'Demo session', starts_at: '2027-03-14T00:30:00+10:00', ends_at: '2027-03-14T03:45:00+10:00',
      }} />
    </ThemeProvider>,
  );
  const download = screen.getByRole('button', { name: 'Add to calendar' });
  const google = screen.getByRole('button', { name: 'Add to Google Calendar' });
  expect(screen.getAllByRole('button').map(button => button.props.accessibilityLabel)).toEqual([
    download.props.accessibilityLabel, google.props.accessibilityLabel,
  ]);
  fireEvent.press(google);
  expect(openURL).toHaveBeenCalledWith(
    'https://calendar.google.com/calendar/render?action=TEMPLATE&text=Demo%20session%20(Demo%20School)&dates=20270313T143000Z%2F20270313T174500Z&details=Open%20in%20Hafa%20Class%3A%20https%3A%2F%2Flearn.example.test%2Fdashboard%3Fcohort_id%3D8&location=',
  );
});
