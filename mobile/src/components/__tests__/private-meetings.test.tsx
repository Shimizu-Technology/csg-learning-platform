import { act, fireEvent, render } from '@testing-library/react-native';
import { AccessibilityInfo } from 'react-native';
import { MeetingCohort, MeetingConfirmation } from '../private-meetings';
import { booking, cohort, now } from '@/lib/meeting-test-fixtures';
import { configureSchoolTime, configureViewerTime, resolveClassTimeZone } from '@/lib/school-time';
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));
const select = jest.fn();
const message = jest.fn();
const join = jest.fn();
function show(c = cohort, disabled = false, time = now) { return render(<MeetingCohort cohort={c} now={time} disabled={disabled} onSelect={select} onMessage={message} onJoin={join} />); }
const fixedWallClock = Date.parse('2026-12-06T02:00:00Z');
let dateNowSpy: jest.SpyInstance<number, []> | null = null;
beforeEach(() => { dateNowSpy = jest.spyOn(Date, 'now').mockReturnValue(fixedWallClock); });
afterEach(() => { dateNowSpy?.mockRestore(); dateNowSpy = null; });
beforeEach(() => { jest.clearAllMocks(); configureSchoolTime({ time_zone: 'Pacific/Guam', time_zone_label: 'ChST' }); jest.spyOn(AccessibilityInfo, 'isReduceMotionEnabled').mockResolvedValue(true); });
afterEach(() => { configureSchoolTime({ time_zone: 'Pacific/Guam', time_zone_label: 'ChST' }); });
async function settle() { await act(async () => {}); }
it('orders weeks and hides past meetings until expanded; completed meetings never join', async () => {
  const screen = show({ ...cohort, bookings: [{ ...booking, week_number: 1, starts_at: '2026-12-05T02:00:00Z', ends_at: '2026-12-05T03:00:00Z' }] });
  await settle();
  expect(screen.queryByText('Week 1')).toBeNull();
  expect(screen.getAllByRole('header').map((h) => [h.props.children].flat().join(''))).toEqual(['Python Fundamentals', 'Week 2', 'Week 3']);
  fireEvent.press(screen.getByTestId('past-weeks-2'));
  expect(screen.getByText('Completed')).toBeTruthy();
  expect(screen.queryByText('Join meeting')).toBeNull();
});
it('selects a time without writing until the confirmation, with ChST labels', async () => {
  const screen = show(); await settle();
  fireEvent.press(screen.getByTestId('meeting-slot-2-0'));
  expect(select).toHaveBeenCalledWith(expect.objectContaining({ kind: 'book', week: 2, slot: expect.objectContaining({ id: 11 }) }));
  expect(screen.getByLabelText(/Choose Week 2, Sat, Dec 12.*ChST/)).toBeTruthy();
});
it('disabled offline controls cannot select a slot or create a DM', async () => {
  const screen = show(cohort, true); await settle();
  fireEvent.press(screen.getByTestId('meeting-slot-2-0'));
  fireEvent.press(screen.getByLabelText('Message your instructor for Python Fundamentals'));
  expect(select).not.toHaveBeenCalled(); expect(message).not.toHaveBeenCalled();
});
it('offers one reschedule and keeps cancellation after the change is used', async () => {
  const screen = show({ ...cohort, bookings: [{ ...booking, reschedule_count: 1 }] }); await settle();
  expect(screen.queryByTestId('reschedule-week-2')).toBeNull();
  fireEvent.press(screen.getByTestId('cancel-week-2'));
  expect(select).toHaveBeenCalledWith(expect.objectContaining({ kind: 'cancel' }));
});
it('distinguishes empty openings from closed weeks and exhausted changes', async () => {
  const screen = show({ ...cohort, slots: [] }); await settle();
  expect(screen.getByText('No openings are available for Week 2 yet. Message your instructor if you need help.')).toBeTruthy();
  const closed = show({ ...cohort, slots: [] }, false, Date.parse('2026-12-13T14:00:00+10:00')); await settle();
  expect(closed.getByText('Booking for Week 2 has closed — message your instructor.')).toBeTruthy();
});
it('warns before moving and lets Keep meeting dismiss cancellation without saving', async () => {
  const dismiss = jest.fn(), confirm = jest.fn();
  const screen = render(<MeetingConfirmation action={{ kind: 'cancel', cohort, week: 2, booking }} busy={false} disabled={false} onDismiss={dismiss} onConfirm={confirm} />); await settle();
  expect(screen.getByText(/only schedule change/)).toBeTruthy();
  fireEvent.press(screen.getByText('Keep meeting')); expect(dismiss).toHaveBeenCalledTimes(1); expect(confirm).not.toHaveBeenCalled();
  screen.rerender(<MeetingConfirmation action={{ kind: 'reschedule', cohort, week: 2, booking, slot: cohort.slots[0] }} busy={false} disabled={false} onDismiss={dismiss} onConfirm={confirm} />); await settle();
  expect(screen.getByText(/only remaining schedule change/)).toBeTruthy();
});
it('prevents confirmation and dismissal during submission', async () => {
  const dismiss = jest.fn(), confirm = jest.fn();
  const screen = render(<MeetingConfirmation action={{ kind: 'book', cohort, week: 2, slot: cohort.slots[0] }} busy disabled={false} onDismiss={dismiss} onConfirm={confirm} />); await settle();
  fireEvent.press(screen.getByTestId('meeting-confirm-submit')); fireEvent.press(screen.getByTestId('meeting-confirm-dismiss'));
  expect(confirm).not.toHaveBeenCalled(); expect(dismiss).not.toHaveBeenCalled();
});
it('retains long instructor names, course titles, empty slots and scaled labels without truncation', async () => {
  const long = 'Aleksandra Wiśniewska-Kowalczyk';
  const screen = show({ ...cohort, instructor_name: long, name: 'Python Fundamentals — December invited beginner cohort with weekend private meetings', slots: [], bookings: [{ ...booking, instructor_name: long, zoom_url: null }] }); await settle();
  expect(screen.getByText(`60 minutes with ${long}`)).toBeTruthy();
  expect(screen.getByText(/Your meeting link is being prepared/)).toBeTruthy();
  expect(screen.getByText(`60 minutes with ${long}`).props.numberOfLines).toBeUndefined();
});
it('keeps the cached meeting link usable near the hour even while availability refresh is unavailable', async () => {
  const screen = show({ ...cohort, bookings: [booking] }, true, Date.parse(booking.starts_at)); await settle();
  fireEvent.press(screen.getByLabelText('Join Week 2 meeting'));
  expect(join).toHaveBeenCalledWith(booking.zoom_url);
});

it('does not label or focus a current booking as the missing notification target', async () => {
  const onTargetLayout = jest.fn();
  const screen = render(<MeetingCohort cohort={{ ...cohort, bookings: [booking] }} targetBookingId={999} targetWeek={2} onTargetLayout={onTargetLayout} now={now} disabled={false} onSelect={select} onMessage={message} onJoin={join} />);
  await settle();
  expect(screen.getByText(/This booking is no longer available/)).toBeTruthy();
  expect(screen.queryByText(/Meeting from your update/)).toBeNull();
  expect(screen.getByText('Booked')).toBeTruthy();
  fireEvent(screen.getByTestId(`meeting-week-${cohort.id}-2`), 'layout', { target: { measureLayout: jest.fn() }, nativeEvent: { layout: { y: 300 } } });
  expect(onTargetLayout).not.toHaveBeenCalled();
});
it('runs the target layout callback using a native component ref and the booking’s actual week', async () => {
  const onTargetLayout = jest.fn();
  const node = { measureLayout: jest.fn() };
  const screen = render(<MeetingCohort cohort={{ ...cohort, bookings: [booking] }} targetBookingId={booking.id} targetWeek={3} onTargetLayout={onTargetLayout} now={now} disabled={false} onSelect={select} onMessage={message} onJoin={join} />, { createNodeMock: () => node });
  await settle();
  fireEvent(screen.getByTestId(`meeting-week-${cohort.id}-2`), 'layout', { nativeEvent: { layout: { x: 0, y: 200, width: 300, height: 100 } } });
  expect(onTargetLayout).toHaveBeenCalledTimes(1);
  expect(typeof onTargetLayout.mock.calls[0][0].measureLayout).toBe('function');
  expect(screen.getByText('Meeting from your update')).toBeTruthy();
});

it('uses a 30-minute configuration in the intro and actual slot duration for confirmation and saved bookings', async () => {
  const shortBooking = { ...booking, ends_at: '2026-12-12T12:30:00+10:00' };
  const shortCohort = { ...cohort, duration_minutes: 30, bookings: [shortBooking] };
  const screen = show(shortCohort); await settle();
  expect(screen.getByText(/One private 30-minute meeting/)).toBeTruthy();
  expect(screen.getByText('30 minutes with Leon')).toBeTruthy();
  screen.unmount();
  const confirmation = render(<MeetingConfirmation action={{ kind: 'book', cohort: shortCohort, week: 2, slot: { ...cohort.slots[0], starts_at: shortBooking.starts_at, ends_at: shortBooking.ends_at } }} busy={false} disabled={false} onDismiss={jest.fn()} onConfirm={jest.fn()} />);
  expect(confirmation.getByText('30 minutes with Leon')).toBeTruthy();
  expect(confirmation.queryByText(/full hour|private hour/)).toBeNull();
});

it('renders slots, bookings, and confirmations in the cohort timezone over opposite school defaults', async () => {
  configureSchoolTime({ time_zone: 'Pacific/Guam', time_zone_label: 'ChST' });
  const chicagoSlot = { ...cohort.slots[0], starts_at: '2026-12-12T18:00:00Z', ends_at: '2026-12-12T19:00:00Z' };
  const chicagoCohort = { ...cohort, timezone: 'America/Chicago', slots: [chicagoSlot], bookings: [] };
  const screen = show(chicagoCohort);
  await settle();
  expect(screen.getByText(/Class time is Central Time \(CT\)\./)).toBeTruthy();
  expect(screen.queryByText(/CT time \(CT\)/)).toBeNull();
  expect(screen.getByLabelText(/Choose Week 2, Sun, Dec 13, 4:00 AM your time · Sat, Dec 12, 12:00 PM class time \(CT\) · 60 min/)).toBeTruthy();
  screen.unmount();

  const confirmation = render(<MeetingConfirmation action={{ kind: 'book', cohort: chicagoCohort, week: 2, slot: chicagoSlot }} busy={false} disabled={false} onDismiss={jest.fn()} onConfirm={jest.fn()} />);
  expect(confirmation.getByText(/Sun, Dec 13, 4:00 AM your time · Sat, Dec 12, 12:00 PM class time \(CT\) · 60 min/)).toBeTruthy();
  confirmation.unmount();

  configureSchoolTime({ time_zone: 'America/Chicago', time_zone_label: 'CST' });
  const guamCohort = { ...cohort, timezone: 'Pacific/Guam', slots: [{ ...cohort.slots[0], starts_at: '2026-12-12T02:00:00Z', ends_at: '2026-12-12T03:00:00Z' }], bookings: [] };
  const guamScreen = show(guamCohort);
  await settle();
  expect(guamScreen.getByText(/All times are Guam time \(ChST\)\./)).toBeTruthy();
  expect(guamScreen.getByLabelText(/Choose Week 2, Sat, Dec 12, 12:00 PM – 1:00 PM ChST/)).toBeTruthy();
});

it('uses singular hour wording when the reschedule cutoff is 1 hour', async () => {
  const screen = show({ ...cohort, reschedule_cutoff_hours: 1 });
  await settle();
  expect(screen.getByText(/Changes close 1 hour before your meeting\./)).toBeTruthy();
  expect(screen.queryByText(/1 hours/)).toBeNull();
});

it('hides dead Message your instructor actions and shows plain guidance when no contact is messageable', async () => {
  const screen = show({ ...cohort, message_instructor_id: null, message_instructor_name: null, slots: [] });
  await settle();
  expect(screen.queryByText('Message your instructor')).toBeNull();
  expect(screen.getByText(/for scheduling help\./)).toBeTruthy();
});

it('keeps existing upcoming bookings visible and cancelable without reschedule or extra weeks when booking_enabled is false', async () => {
  const screen = show({
    ...cohort,
    booking_enabled: false,
    bookable_week_numbers: [],
    slots: [],
    bookings: [{
      id: 91,
      cohort_id: cohort.id,
      instructor_name: cohort.instructor_name,
      starts_at: '2026-12-09T03:00:00Z',
      ends_at: '2026-12-09T04:00:00Z',
      zoom_url: 'https://zoom.us/j/123',
      status: 'confirmed',
      week_number: 2,
      reschedule_count: 0,
    }],
  });
  await settle();
  expect(screen.getByText('Week 2')).toBeTruthy();
  expect(screen.queryByText('Week 1')).toBeNull();
  expect(screen.getByTestId('cancel-week-2')).toBeTruthy();
  expect(screen.queryByTestId('reschedule-week-2')).toBeNull();
  expect(screen.getByText(/New bookings are currently turned off for this course\./)).toBeTruthy();
});


it('shows a Chicago learner the Guam host clock in the slot and in confirmation', async () => {
  const instructorTimeZone = resolveClassTimeZone();
  configureSchoolTime({ time_zone: 'America/Chicago', time_zone_label: 'CT' });
  configureViewerTime({ time_zone: 'America/Chicago', time_zone_source: 'manual' });
  try {
    const slot = { ...cohort.slots[0], instructor_name: 'Leon Shimizu', instructor_time_zone: instructorTimeZone, starts_at: '2027-03-16T13:00:00Z', ends_at: '2027-03-16T13:30:00Z' };
    const actualize = { ...cohort, start_date: '2027-03-14', timezone: 'America/Chicago', bookable_week_numbers: [1], slots: [slot], bookings: [] };
    const clock = /8:00 AM your time · Leon's time .*11:00 PM ChST/;
    const screen = show(actualize, false, Date.parse('2027-03-14T10:00:00Z'));
    await settle();
    expect(screen.getByLabelText(clock)).toBeTruthy();
    fireEvent.press(screen.getByTestId('meeting-slot-1-0'));
    expect(select).toHaveBeenCalledWith(expect.objectContaining({ kind: 'book', slot }));
    screen.unmount();

    const confirm = jest.fn();
    const confirmation = render(<MeetingConfirmation action={{ kind: 'book', cohort: actualize, week: 1, slot }} busy={false} disabled={false} onDismiss={jest.fn()} onConfirm={confirm} />);
    expect(confirmation.getByText(clock)).toBeTruthy();
    fireEvent.press(confirmation.getByText('Book meeting'));
    expect(confirm).toHaveBeenCalledTimes(1);
  } finally {
    configureViewerTime(null);
  }
});
