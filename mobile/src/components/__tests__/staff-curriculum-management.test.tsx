import { act } from '@testing-library/react-native';
import { Alert, Modal } from 'react-native';
import { fireEvent, render, waitFor } from '@testing-library/react-native';

import { demoLessonFor } from '@/lib/demo-learning';
import { demoStaffCurriculum } from '@/lib/demo-staff';
import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';

let mockSessionUser = { id: 7, is_admin: true, is_staff: true, role: 'admin' };
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ user: mockSessionUser }) }));

beforeEach(() => { mockSessionUser = { id: 7, is_admin: true, is_staff: true, role: 'admin' }; });

jest.mock('lucide-react-native', () => {
  const Icon = () => null;
  return { AlertCircle: Icon, Archive: Icon, CalendarDays: Icon, Check: Icon, Plus: Icon, RotateCcw: Icon, Save: Icon, X: Icon };
});
// Native dependencies must be mocked before loading the component.
// eslint-disable-next-line import/first
import { ExerciseEditorModal, LessonSettingsModal, ModuleEditorModal } from '../staff-curriculum-management';

describe('staff curriculum management', () => {
  const module = demoStaffCurriculum.modules[0];

  it('creates a lesson at the chosen calendar placement and opens with a useful prompt', async () => {
    const onSave = jest.fn(async () => undefined);
    const screen = render(<ExerciseEditorModal visible module={module} defaultWeek={2} onClose={jest.fn()} onSave={onSave} />);

    fireEvent.changeText(screen.getByLabelText('New lesson title'), 'CSS layout lab');
    fireEvent.changeText(screen.getByLabelText('New lesson instructions'), '\nBuild a **responsive** card layout.  \n');
    fireEvent.press(screen.getByText('Wednesday'));
    fireEvent.press(screen.getByLabelText('Create and continue'));

    await waitFor(() => expect(onSave).toHaveBeenCalledWith(expect.objectContaining({ title: 'CSS layout lab', instructions: '\nBuild a **responsive** card layout.  \n', release_day: 9, required: true, submission_type: 'manual_complete' })));
  });

  it('rejects structural rich-text markup that has no student-visible content', async () => {
    const onSave = jest.fn(async () => undefined);
    const screen = render(<ExerciseEditorModal visible module={module} defaultWeek={2} onClose={jest.fn()} onSave={onSave} />);

    fireEvent.changeText(screen.getByLabelText('New lesson title'), 'Empty lesson');
    fireEvent.changeText(screen.getByLabelText('New lesson instructions'), '<p><br></p><div>&nbsp;</div>');
    fireEvent.press(screen.getByLabelText('Create and continue'));

    expect(await screen.findByText('Add a starting prompt so the new lesson is useful immediately.')).toBeTruthy();
    expect(onSave).not.toHaveBeenCalled();
  });

  it('preserves module metadata and carries its version on edit', async () => {
    const onSave = jest.fn(async () => undefined);
    const screen = render(<ModuleEditorModal visible module={module} defaultPosition={2} onClose={jest.fn()} onSave={onSave} />);

    fireEvent.changeText(screen.getByLabelText('Module name'), 'Updated Live Class');
    fireEvent.press(screen.getByLabelText('Save module'));

    await waitFor(() => expect(onSave).toHaveBeenCalledWith(expect.objectContaining({ name: 'Updated Live Class', position: module.position, schedule_days: module.schedule_days, base_updated_at: module.updated_at })));
  });

  it('moves a lesson without changing its authored content', async () => {
    const lesson = { ...demoLessonFor(101), curriculum_id: demoStaffCurriculum.id, module_id: module.id, release_day: 1 };
    const onMove = jest.fn(async () => undefined);
    const screen = render(<LessonSettingsModal visible lesson={lesson} module={module} onClose={jest.fn()} onMove={onMove} onToggleArchived={jest.fn()} />);

    fireEvent.press(screen.getByText('Week 2'));
    fireEvent.press(screen.getByText('Wednesday'));
    fireEvent.press(screen.getByLabelText('Move lesson'));

    await waitFor(() => expect(onMove).toHaveBeenCalledWith(9));
  });
});

it('does not mount direct management forms for instructors', () => {
  mockSessionUser = { id: 8, is_admin: false, is_staff: true, role: 'instructor' };
  const screen = render(<><ModuleEditorModal visible defaultPosition={1} onClose={jest.fn()} onSave={jest.fn()} /><ExerciseEditorModal visible module={demoStaffCurriculum.modules[0]} defaultWeek={1} onClose={jest.fn()} onSave={jest.fn()} /><LessonSettingsModal visible lesson={demoLessonFor(101)} module={demoStaffCurriculum.modules[0]} onClose={jest.fn()} onMove={jest.fn()} onToggleArchived={jest.fn()} /></>);
  expect(screen.toJSON()).toBeNull();
});


it('confirms widening a module schedule before saving without moving exercises', async () => {
  const onSave = jest.fn(async () => undefined);
  const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => undefined);
  const module = { ...demoStaffCurriculum.modules[0], schedule_days: 'mwf' };
  const screen = render(<ModuleEditorModal visible module={module} defaultPosition={1} onClose={jest.fn()} onSave={onSave} />);
  try {
    fireEvent(screen.UNSAFE_getByType(Modal), 'show');
    fireEvent.press(screen.getByText('Mon–Fri'));
    expect(screen.getByText('Adds Tuesday/Thursday slots. Existing exercises keep their days.')).toBeTruthy();
    fireEvent.press(screen.getByLabelText('Save module'));
    expect(onSave).not.toHaveBeenCalled();
    expect(alert).toHaveBeenCalledWith('Change module schedule?', 'Adds Tuesday/Thursday slots. Existing exercises keep their days.', expect.anything(), expect.anything());
    await act(async () => alert.mock.calls[0][2]![1].onPress!());
    await waitFor(() => expect(onSave).toHaveBeenCalledWith(expect.objectContaining({ schedule_days: 'weekdays' })));
  } finally { alert.mockRestore(); }
});

it('preselects the expanded empty day in the exercise editor', () => {
  const screen = render(<ExerciseEditorModal visible module={demoStaffCurriculum.modules[0]} defaultWeek={2} defaultDayIndex={4} onClose={jest.fn()} onSave={jest.fn()} />);
  fireEvent(screen.UNSAFE_getByType(Modal), 'show');
  expect(screen.getByRole('radio', { name: 'Friday', checked: true })).toBeTruthy();
});

it('reopens Mon–Thu and shows only its four days in week two', () => {
  const module = { ...demoStaffCurriculum.modules[0], schedule_days: 'mon_thu' };
  const props = { visible: true, module, onClose: jest.fn(), onSave: jest.fn() };
  const screen = render(<ModuleEditorModal {...props} defaultPosition={1} />);
  fireEvent(screen.UNSAFE_getByType(Modal), 'show');
  expect(screen.getByRole('radio', { name: 'Mon–Thu', checked: true })).toBeTruthy();

  screen.unmount();
  const exercise = render(<ExerciseEditorModal {...props} defaultWeek={2} />);
  fireEvent(exercise.UNSAFE_getByType(Modal), 'show');
  expect(exercise.getByRole('radio', { name: 'Monday', checked: true })).toBeTruthy();
  expect(exercise.getByRole('radio', { name: 'Thursday' })).toBeTruthy();
  expect(exercise.queryByRole('radio', { name: 'Friday' })).toBeNull();
});

it('creates a lesson whose instructions are only a Markdown autolink', async () => {
  const onSave = jest.fn(async () => undefined);
  const screen = render(<ExerciseEditorModal visible module={demoStaffCurriculum.modules[0]} defaultWeek={2} onClose={jest.fn()} onSave={onSave} />);
  fireEvent.changeText(screen.getByLabelText('New lesson title'), 'Read the link');
  fireEvent.changeText(screen.getByLabelText('New lesson instructions'), '<https://example.com>');
  fireEvent.press(screen.getByLabelText('Create and continue'));
  await waitFor(() => expect(onSave).toHaveBeenCalledWith(expect.objectContaining({ instructions: '<https://example.com>' })));
});

it('keeps module and new lesson fields clear of the keyboard inside the page sheet', () => {
  const module = demoStaffCurriculum.modules[0];
  const moduleSheet = render(<ModuleEditorModal visible module={module} defaultPosition={2} onClose={jest.fn()} onSave={jest.fn()} />);
  for (const label of ['Module name', 'Module description']) {
    // The KeyboardAvoidingView makes the room; adding inset adjustment too scrolled fields under the header.
    expect(expectKeptAboveKeyboard(moduleSheet.getByLabelText(label)).props.automaticallyAdjustKeyboardInsets).toBeUndefined();
  }
  moduleSheet.unmount();
  const lessonSheet = render(<ExerciseEditorModal visible module={module} defaultWeek={2} onClose={jest.fn()} onSave={jest.fn()} />);
  // The Markdown editor takes its props from the sheet through KeepInputAboveKeyboard.
  for (const label of ['New lesson title', 'New lesson instructions']) expectKeptAboveKeyboard(lessonSheet.getByLabelText(label));
});
