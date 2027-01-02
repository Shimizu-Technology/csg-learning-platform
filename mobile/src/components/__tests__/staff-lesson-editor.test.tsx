import { fontScaleLimits, themes } from '@/constants/csg-theme';
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react-native';
import { Alert, ScrollView, StyleSheet } from 'react-native';

import { demoLesson } from '@/lib/demo-learning';
import { ApiError } from '@/lib/api';
import { fieldsForLesson, lessonForEditorInput } from '@/lib/lesson-editor';
import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';

jest.mock('expo-router', () => ({ useRouter: () => ({ back: jest.fn(), canGoBack: () => true }), usePathname: () => '/staff/lesson/1/edit' }));

const mockLoadDraft = jest.fn();
const mockSaveDraft = jest.fn();
const mockClearDraft = jest.fn();
let mockVideoBusyChange: ((busy: boolean) => void) | undefined;

let mockSessionUser = { id: 7, is_admin: true, is_staff: true, role: 'admin' };
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ user: mockSessionUser }) }));

beforeEach(() => { mockSessionUser = { id: 7, is_admin: true, is_staff: true, role: 'admin' }; });

jest.mock('@/lib/curriculum-draft-storage', () => ({
  loadLessonEditorDraft: (...args: unknown[]) => mockLoadDraft(...args),
  saveLessonEditorDraft: (...args: unknown[]) => mockSaveDraft(...args),
  clearLessonEditorDraft: (...args: unknown[]) => mockClearDraft(...args),
}));
jest.mock('lucide-react-native', () => {
  const Icon = () => null;
  return { AlertCircle: Icon, ArrowLeft: Icon, Braces: Icon, Check: Icon, ClipboardCheck: Icon, Cloud: Icon, Eye: Icon, FileCode2: Icon, Film: Icon, Gem: Icon, Lightbulb: Icon, Pencil: Icon, Plus: Icon, RefreshCw: Icon, RotateCcw: Icon, Save: Icon, ShieldCheck: Icon, Target: Icon, Trash2: Icon, X: Icon };
});
jest.mock('../lesson-content-block', () => ({ LessonContentBlockCard: () => null }));
jest.mock('../lesson-objectives', () => ({ LessonObjectives: () => null }));
jest.mock('../rubric-panel', () => ({ RubricPanel: () => null }));
jest.mock('../staff-video-source-editor', () => ({ StaffVideoSourceEditor: (props: { onBusyChange?: (busy: boolean) => void }) => { mockVideoBusyChange = props.onBusyChange; return null; } }));

// Native dependencies must be mocked before loading the component.
// eslint-disable-next-line import/first
import { StaffLessonEditor } from '../staff-lesson-editor';

const lesson = { ...demoLesson, updated_at: '2026-09-12T01:02:03.123456Z' };
const uploadProps = { onUploadVideo: jest.fn(), onAbandonVideo: jest.fn().mockResolvedValue(undefined), onScheduleVideoCleanup: jest.fn().mockResolvedValue(undefined), onRetryVideoCleanups: jest.fn().mockResolvedValue(undefined) };

beforeEach(() => {
  mockVideoBusyChange = undefined;
  mockLoadDraft.mockResolvedValue(null);
  mockSaveDraft.mockResolvedValue(undefined);
  mockClearDraft.mockResolvedValue(undefined);
});

afterEach(() => jest.clearAllMocks());

describe('native staff lesson editor', () => {
  it('saves a guarded atomic lesson update and clears the recovered draft', async () => {
    const onSave = jest.fn(async (input) => lessonForEditorInput(lesson, input, '2026-09-12T02:00:00.000000Z'));
    const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={7} onBack={jest.fn()} onSave={onSave} onReload={async () => lesson} />);
    await waitFor(() => expect(screen.getByLabelText('Save lesson')).toBeDisabled());

    fireEvent.changeText(screen.getByLabelText('Lesson title'), 'Grid systems');
    fireEvent.changeText(screen.getByLabelText('Exercise instructions'), 'Build a resilient grid.');
    fireEvent.press(screen.getByLabelText('Save lesson'));

    await waitFor(() => expect(onSave).toHaveBeenCalledWith(expect.objectContaining({
      base_updated_at: '2026-09-12T01:02:03.123456Z',
      title: 'Grid systems',
      exercise: expect.objectContaining({ id: 203, body: 'Build a resilient grid.', solution: expect.stringContaining('auto-fit') }),
      alignments: [{ learning_objective_id: 301, content_block_id: 203 }],
      retrieval_check: expect.objectContaining({ enabled: true, content_block_id: 202, correct_option: 1 }),
    })));
    await waitFor(() => expect(screen.getByText('Lesson saved. View as student now uses this version.')).toBeTruthy());
    expect(screen.getByText('Lesson saved. View as student now uses this version.')).toHaveStyle({ color: themes.light.colors.status.success.fg });
    expect(screen.getByText('Ready')).toHaveStyle({ color: themes.light.colors.status.success.fg });
    expect(mockClearDraft).toHaveBeenCalledWith(7, 101);
  });

  it('restores a device draft and previews its unsaved title', async () => {
    mockLoadDraft.mockResolvedValue({
      title: 'Recovered grid lesson', required: false, video_url: '', filename: 'styles.css', instructions: 'Recovered instructions', solution: '', submission_type: 'text_submission', base_updated_at: lesson.updated_at, saved_at: '2026-09-12T01:30:00Z',
    });
    const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn()} onReload={async () => lesson} />);

    expect(await screen.findByDisplayValue('Recovered grid lesson')).toBeTruthy();
    expect(screen.getByText('Draft recovered')).toBeTruthy();
    fireEvent.press(screen.getByText('Preview draft'));
    expect(screen.getAllByText('Recovered grid lesson').length).toBeGreaterThan(0);
    expect(screen.getByText('Viewing as student: unsaved draft')).toBeTruthy();
  });

  it.each([
    ['python', 'ruby', false, 'Ruby'],
    ['ruby', 'python', true, 'Python'],
    ['javascript', 'ruby', false, 'Ruby'],
    ['javascript', 'ruby', true, 'JavaScript'],
    ['ruby', 'javascript', true, 'Ruby'],
    ['future-lang', 'javascript', false, 'JavaScript'],
    ['python', 'future-lang', false, 'future-lang'],
  ] as const)('restores a %s draft over %s (picked=%s) as %s', async (draftLanguage, language, picked, label) => {
    const runner = { enabled: false, language, starter_code: 'start', checks: [] };
    const runnerLesson = { ...lesson, content_blocks: lesson.content_blocks.map((block) => block.id === 203 ? { ...block, submission_config: { runner } } : block) };
    mockLoadDraft.mockResolvedValue({
      ...fieldsForLesson(runnerLesson), title: 'Recovered lesson', base_updated_at: 'older', saved_at: '2026-09-12T01:30:00Z',
      runner: { enabled: true, language: draftLanguage, ...(picked && { languagePicked: true }) },
    });
    const onSave = jest.fn(async (input) => lessonForEditorInput(runnerLesson, input, '2026-09-12T02:00:00.000000Z'));
    const screen = render(<StaffLessonEditor {...uploadProps} lesson={runnerLesson} userId={7} onBack={jest.fn()} onSave={onSave} onReload={async () => runnerLesson} />);

    expect(await screen.findByText('Draft recovered')).toBeTruthy();
    if (label === 'Ruby' || label === 'JavaScript') {
      expect(screen.getByRole('radio', { name: label, checked: true })).toBeTruthy();
    } else {
      expect(screen.getByText(label)).toBeTruthy();
      expect(screen.queryByLabelText('Runner language')).toBeNull();
    }
    fireEvent.press(screen.getByLabelText('Save lesson'));
    await waitFor(() => expect(onSave).toHaveBeenCalledWith(expect.objectContaining({
      exercise: expect.objectContaining({ submission_config: { runner: { ...runner, enabled: true, language: label.toLowerCase() } } }),
    })));
  });

  it('recovers a legacy language-only pick on the same lesson version and records it for future refreshes', async () => {
    const runner = { enabled: true, language: 'ruby' };
    const original = { ...lesson, content_blocks: lesson.content_blocks.map((block) => block.id === 203 ? { ...block, submission_config: { runner } } : block) };
    mockLoadDraft.mockResolvedValue({
      ...fieldsForLesson(original), base_updated_at: original.updated_at, saved_at: '2026-09-12T01:30:00Z',
      runner: { enabled: true, language: 'javascript' },
    });
    const screen = render(<StaffLessonEditor {...uploadProps} lesson={original} userId={7} onBack={jest.fn()} onSave={jest.fn()} onReload={async () => original} />);

    expect(await screen.findByText('Draft recovered')).toBeTruthy();
    expect(screen.getByRole('radio', { name: 'JavaScript', checked: true })).toBeTruthy();
    await waitFor(() => expect(mockSaveDraft).toHaveBeenCalledWith(7, 101, expect.objectContaining({
      runner: { enabled: true, language: 'javascript', languagePicked: true },
    }), original.updated_at));
  });

  it('edits browser runner settings as part of the guarded lesson save', async () => {
    const runnerLesson = { ...lesson, content_blocks: lesson.content_blocks.map((block) => block.id === 203 ? { ...block, submission_config: { runner: { enabled: false, language: 'ruby' } } } : block) };
    const onSave = jest.fn(async (input) => lessonForEditorInput(runnerLesson, input, '2026-09-12T02:00:00.000000Z'));
    const screen = render(<StaffLessonEditor {...uploadProps} lesson={runnerLesson} userId={7} onBack={jest.fn()} onSave={onSave} onReload={async () => runnerLesson} />);

    await waitFor(() => expect(screen.getByLabelText('Enable browser code runner')).toBeTruthy());
    fireEvent(screen.getByLabelText('Enable browser code runner'), 'valueChange', true);
    fireEvent.press(screen.getByRole('radio', { name: 'JavaScript' }));
    fireEvent.press(screen.getByLabelText('Save lesson'));

    await waitFor(() => expect(onSave).toHaveBeenCalledWith(expect.objectContaining({
      exercise: expect.objectContaining({ submission_config: { runner: { enabled: true, language: 'javascript' } } }),
    })));
  });

  it('preserves current attempt evidence instead of restoring editable stale check data', async () => {
    const attemptedLesson = { ...lesson, content_blocks: lesson.content_blocks.map((block) => block.id === 202 && block.knowledge_check ? { ...block, knowledge_check: { ...block.knowledge_check, attempt_count: 2 } } : block) };
    const staleFields = fieldsForLesson(lesson);
    mockLoadDraft.mockResolvedValue({ ...staleFields, title: 'Recovered lesson title', retrieval_check: { ...staleFields.retrieval_check, prompt: 'Unsafe stale question', attempt_count: 0 }, base_updated_at: lesson.updated_at, saved_at: '2026-09-12T01:30:00Z' });

    const screen = render(<StaffLessonEditor {...uploadProps} lesson={attemptedLesson} userId={7} onBack={jest.fn()} onSave={jest.fn()} onReload={async () => attemptedLesson} />);

    expect(await screen.findByDisplayValue('Recovered lesson title')).toBeTruthy();
    expect(screen.getByDisplayValue('Which function sets a flexible minimum and maximum track size?')).toBeTruthy();
    expect(screen.queryByDisplayValue('Unsafe stale question')).toBeNull();
    expect(screen.getByLabelText('Include quick recall check').props.disabled).toBe(true);
  });

  it('keeps the current check when a recovered draft references a replaced checkpoint', async () => {
    const staleFields = fieldsForLesson(lesson);
    mockLoadDraft.mockResolvedValue({ ...staleFields, title: 'Recovered lesson title', retrieval_check: { ...staleFields.retrieval_check, content_block_id: 999, prompt: 'Question from removed checkpoint' }, base_updated_at: lesson.updated_at, saved_at: '2026-09-12T01:30:00Z' });

    const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn()} onReload={async () => lesson} />);

    expect(await screen.findByDisplayValue('Recovered lesson title')).toBeTruthy();
    expect(screen.getByDisplayValue('Which function sets a flexible minimum and maximum track size?')).toBeTruthy();
    expect(screen.queryByDisplayValue('Question from removed checkpoint')).toBeNull();
  });

  it('keeps a staged upload when discarding cannot refresh the saved lesson', async () => {
    const stagedFields = { ...fieldsForLesson(lesson), s3_video_key: 'content_videos/staged/recovered.mp4', s3_video_content_type: 'video/mp4', s3_video_size: 4096 };
    mockLoadDraft.mockResolvedValue({ ...stagedFields, base_updated_at: lesson.updated_at, saved_at: '2026-09-12T01:30:00Z' });
    const onReload = jest.fn().mockRejectedValue(new Error('Could not refresh lesson'));
    const onScheduleVideoCleanup = jest.fn().mockResolvedValue(undefined);
    const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => undefined);
    const screen = render(<StaffLessonEditor {...uploadProps} onScheduleVideoCleanup={onScheduleVideoCleanup} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn()} onReload={onReload} />);

    expect(await screen.findByText('Draft recovered')).toBeTruthy();
    fireEvent.press(screen.getByText('Discard device draft'));
    const actions = alert.mock.calls.at(-1)?.[2] || [];
    act(() => actions.find((action) => action.text === 'Discard draft')?.onPress?.());

    await waitFor(() => expect(onReload).toHaveBeenCalled());
    expect(onScheduleVideoCleanup).not.toHaveBeenCalled();
    expect(mockClearDraft).not.toHaveBeenCalled();
    expect(await screen.findByText('Could not refresh lesson')).toBeTruthy();
    alert.mockRestore();
  });

  it('keeps a staged upload and device draft when discard cleanup fails', async () => {
    const stagedFields = { ...fieldsForLesson(lesson), s3_video_key: 'content_videos/staged/recovered.mp4', s3_video_content_type: 'video/mp4', s3_video_size: 4096 };
    mockLoadDraft.mockResolvedValue({ ...stagedFields, base_updated_at: lesson.updated_at, saved_at: '2026-09-12T01:30:00Z' });
    const onReload = jest.fn().mockResolvedValue(lesson);
    const onScheduleVideoCleanup = jest.fn().mockRejectedValue(new Error('Storage cleanup failed'));
    const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => undefined);
    const screen = render(<StaffLessonEditor {...uploadProps} onScheduleVideoCleanup={onScheduleVideoCleanup} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn()} onReload={onReload} />);

    expect(await screen.findByText('Draft recovered')).toBeTruthy();
    fireEvent.press(screen.getByText('Discard device draft'));
    const actions = alert.mock.calls.at(-1)?.[2] || [];
    act(() => actions.find((action) => action.text === 'Discard draft')?.onPress?.());

    await waitFor(() => expect(onScheduleVideoCleanup).toHaveBeenCalledWith('content_videos/staged/recovered.mp4'));
    expect(mockClearDraft).not.toHaveBeenCalled();
    expect(screen.getByText('Draft recovered')).toBeTruthy();
    expect(await screen.findByText('Storage cleanup failed')).toBeTruthy();
    alert.mockRestore();
  });

  it('does not delete a queued upload when local draft clearing fails', async () => {
    const stagedFields = { ...fieldsForLesson(lesson), title: 'Recovered staged lesson', s3_video_key: 'content_videos/staged/clear-failure.mp4', s3_video_content_type: 'video/mp4', s3_video_size: 4096 };
    mockLoadDraft.mockResolvedValue({ ...stagedFields, base_updated_at: lesson.updated_at, saved_at: '2026-09-12T01:30:00Z' });
    mockClearDraft.mockRejectedValueOnce(new Error('Could not clear device draft'));
    const onScheduleVideoCleanup = jest.fn().mockResolvedValue(undefined);
    const onRetryVideoCleanups = jest.fn().mockResolvedValue(undefined);
    const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => undefined);
    const screen = render(<StaffLessonEditor {...uploadProps} onScheduleVideoCleanup={onScheduleVideoCleanup} onRetryVideoCleanups={onRetryVideoCleanups} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn()} onReload={async () => lesson} />);

    expect(await screen.findByDisplayValue('Recovered staged lesson')).toBeTruthy();
    fireEvent.press(screen.getByText('Discard device draft'));
    const actions = alert.mock.calls.at(-1)?.[2] || [];
    act(() => actions.find((action) => action.text === 'Discard draft')?.onPress?.());

    await waitFor(() => expect(onScheduleVideoCleanup).toHaveBeenCalledWith('content_videos/staged/clear-failure.mp4'));
    expect(onRetryVideoCleanups).not.toHaveBeenCalled();
    expect(await screen.findByText('Could not clear device draft')).toBeTruthy();
    expect(screen.getByDisplayValue('Recovered staged lesson')).toBeTruthy();
    alert.mockRestore();
  });

  it('keeps the uploader mounted by disabling preview during an active upload', async () => {
    const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn()} onReload={async () => lesson} />);
    await waitFor(() => expect(mockVideoBusyChange).toBeDefined());

    act(() => mockVideoBusyChange?.(true));

    const preview = screen.getByRole('button', { name: 'Preview draft' });
    expect(preview.props.accessibilityState).toMatchObject({ disabled: true, selected: false });
    fireEvent.press(preview);
    expect(screen.queryByText('Saved student preview')).toBeNull();
  });

  it('keeps edits safe through a stale-version conflict and rebases on demand', async () => {
    const onSave = jest.fn().mockRejectedValue(new ApiError('Lesson changed', 409, 'stale_editor'));
    const latest = { ...lesson, content_blocks: lesson.content_blocks.map((block) => block.id === 203
      ? { ...block, submission_config: { runner: { enabled: true, language: 'python' } } } : block), title: 'Updated elsewhere', updated_at: '2026-09-12T03:00:00.000000Z' };
    let finishReload!: (value: typeof latest) => void;
    const onReload = jest.fn(() => new Promise<typeof latest>((resolve) => { finishReload = resolve; }));
    const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={7} onBack={jest.fn()} onSave={onSave} onReload={onReload} />);
    await waitFor(() => expect(screen.getByLabelText('Save lesson')).toBeDisabled());

    fireEvent.changeText(screen.getByLabelText('Lesson title'), 'My safe draft');
    fireEvent.press(screen.getByLabelText('Save lesson'));
    expect(await screen.findByText('Someone else updated this lesson')).toBeTruthy();
    fireEvent.press(screen.getByText('Refresh base and keep draft'));

    await waitFor(() => expect(onReload).toHaveBeenCalled());
    fireEvent.changeText(screen.getByLabelText('Lesson title'), 'Typed during refresh');
    await act(async () => { finishReload(latest); });
    expect(await screen.findByText('Latest version loaded underneath your draft. Review your edits, then save again.')).toBeTruthy();
    expect(screen.getByDisplayValue('Typed during refresh')).toBeTruthy();
    expect(screen.getByText('Python')).toBeTruthy();
    expect(mockSaveDraft).toHaveBeenCalledWith(7, 101, expect.objectContaining({
      title: 'Typed during refresh', runner: { enabled: false, language: 'python' },
    }), latest.updated_at);
  });
});

it('shows why a watched video replacement was refused and keeps the draft', async () => {
  const message = 'Students have watched this video. Replace it from the web lesson editor, which asks before resetting their watch time.';
  const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn().mockRejectedValue(new ApiError(message, 422))} onReload={async () => lesson} />);
  await waitFor(() => expect(screen.getByLabelText('Save lesson')).toBeDisabled());
  fireEvent.changeText(screen.getByLabelText('Lesson title'), 'Draft with a new video');
  fireEvent.press(screen.getByLabelText('Save lesson'));
  expect(await screen.findByText(message)).toBeTruthy();
  expect(screen.getByDisplayValue('Draft with a new video')).toBeTruthy();
});

it('shows the server refusal when lesson editing access was removed, and keeps the draft', async () => {
  // The API enforces per-cohort editing access (W5 PR 5.3 part 2); installed builds show its message.
  const message = 'Other cohorts use this curriculum too (Cohort 4), so only an admin can change it. Your editing access covers Cohort 3.';
  const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn().mockRejectedValue(new ApiError(message, 403, 'curriculum_shared'))} onReload={async () => lesson} />);
  await waitFor(() => expect(screen.getByLabelText('Save lesson')).toBeDisabled());
  fireEvent.changeText(screen.getByLabelText('Lesson title'), 'Draft kept after refusal');
  fireEvent.press(screen.getByLabelText('Save lesson'));
  expect(await screen.findByText(message)).toBeTruthy();
  expect(screen.getByDisplayValue('Draft kept after refusal')).toBeTruthy();
});

it('keeps save error body copy in the danger family', async () => {
  const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn().mockRejectedValue(new Error('Synthetic save failure'))} onReload={async () => lesson} />);
  await waitFor(() => expect(screen.getByLabelText('Save lesson')).toBeDisabled());
  fireEvent.changeText(screen.getByLabelText('Lesson title'), 'My draft stays safe');
  fireEvent.press(screen.getByLabelText('Save lesson'));
  expect(await screen.findByText('Synthetic save failure')).toHaveStyle({ color: themes.light.colors.status.danger.fg });
  expect(screen.getByText('Something needs attention')).toHaveStyle({ color: themes.light.colors.status.danger.fg });
  expect(screen.getByDisplayValue('My draft stays safe')).toBeTruthy();
});

it('renders only a preview for instructors without hydrating writable drafts or native settings', () => {
  mockSessionUser = { id: 8, is_admin: false, is_staff: true, role: 'instructor' };
  const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={8} onBack={jest.fn()} onSave={jest.fn()} onReload={async () => lesson} canCreateResources />);
  expect(screen.getByText('Only admins can change the shared course library.')).toBeTruthy();
  expect(screen.getByText(lesson.title)).toBeTruthy();
  expect(screen.queryByLabelText('Lesson title')).toBeNull();
  expect(screen.queryByLabelText('Save lesson')).toBeNull();
  expect(screen.queryByLabelText('Instructor solution')).toBeNull();
  expect(mockVideoBusyChange).toBeUndefined();
  expect(mockLoadDraft).not.toHaveBeenCalled();
});

beforeEach(() => jest.useFakeTimers({ doNotFake: ['performance'] }));
afterEach(() => {
  cleanup();
  jest.clearAllTimers();
  jest.useRealTimers();
});

it('keeps Markdown unchanged through preview and title-only save, then edits one paragraph', async () => {
  const body = '\n# Build\n\nFirst paragraph.\n\nKeep chap\\_01 &nbsp; and `code`.  \n';
  const source = { ...lesson, content_blocks: lesson.content_blocks.map((block) => block.block_type === 'exercise' ? { ...block, body } : block) };
  const onSave = jest.fn(async (input) => lessonForEditorInput(source, input));
  const screen = render(<StaffLessonEditor {...uploadProps} lesson={source} userId={7} onBack={jest.fn()} onSave={onSave} onReload={async () => source} />);
  await waitFor(() => expect(screen.getByLabelText('Save lesson')).toBeDisabled());
  expect(screen.getByLabelText('Exercise instructions')).toHaveProp('value', body);
  expect(screen.getByLabelText('Exercise instructions')).toHaveProp('autoCorrect', true);
  fireEvent.press(screen.getByText('Preview draft'));
  fireEvent.press(screen.getByText('Edit'));
  expect(screen.getByLabelText('Save lesson')).toBeDisabled();
  fireEvent.changeText(screen.getByLabelText('Lesson title'), 'New title');
  fireEvent.press(screen.getByLabelText('Save lesson'));
  await waitFor(() => expect(onSave).toHaveBeenCalledTimes(1));
  expect(onSave.mock.calls[0][0].exercise.body).toBe(body);
  await waitFor(() => expect(screen.getByLabelText('Save lesson')).toBeDisabled());
  const edited = body.replace('First paragraph.', 'Edited paragraph.');
  fireEvent.changeText(screen.getByLabelText('Exercise instructions'), edited);
  fireEvent.press(screen.getByLabelText('Save lesson'));
  await waitFor(() => expect(onSave).toHaveBeenCalledTimes(2));
  expect(onSave.mock.calls[1][0].exercise.body).toBe(edited);
});

it.each(['Keep saved Markdown', 'Use draft anyway'])('requires an explicit choice for an old HTML draft: %s', async (choice) => {
  const body = '# Saved Markdown\n\nKeep this.';
  const htmlDraft = '<div>Old HTML draft</div>';
  const source = { ...lesson, content_blocks: lesson.content_blocks.map((block) => block.block_type === 'exercise' ? { ...block, body } : block) };
  mockLoadDraft.mockResolvedValue({ ...fieldsForLesson(source), title: 'Recovered title', instructions: htmlDraft, base_updated_at: source.updated_at });
  const onSave = jest.fn(async (input) => lessonForEditorInput(source, input));
  const screen = render(<StaffLessonEditor {...uploadProps} lesson={source} userId={7} onBack={jest.fn()} onSave={onSave} onReload={async () => source} />);
  expect(await screen.findByText('This draft came from an older app version and is in HTML.')).toBeTruthy();
  expect(screen.getByLabelText('Save lesson')).toBeDisabled();
  fireEvent.press(screen.getByText(choice));
  expect(screen.getByLabelText('Exercise instructions')).toHaveProp('value', choice === 'Keep saved Markdown' ? body : htmlDraft);
  expect(screen.getByLabelText('Lesson title')).toHaveProp('value', 'Recovered title');
  fireEvent.press(screen.getByLabelText('Save lesson'));
  await waitFor(() => expect(onSave).toHaveBeenCalledTimes(1));
  expect(onSave.mock.calls[0][0].exercise.body).toBe(choice === 'Keep saved Markdown' ? body : htmlDraft);
});

it('keeps every editor field, including those in child editors, clear of the keyboard', async () => {
  const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn()} onReload={async () => lesson} />);
  await waitFor(() => expect(screen.getByLabelText('Save lesson')).toBeDisabled());
  for (const label of ['Lesson title', 'Exercise instructions', 'Exercise filename', 'Instructor solution']) {
    const scroll = expectKeptAboveKeyboard(screen.getByLabelText(label));
    // The KeyboardAvoidingView makes the room; adding inset adjustment too scrolled fields under the header.
    expect(scroll.props.automaticallyAdjustKeyboardInsets).toBeUndefined();
  }
  // The header stays one line tall at the largest text, so the fields keep room above the keyboard.
  expect(screen.getByText('CURRICULUM EDITOR').props.maxFontSizeMultiplier).toBe(fontScaleLimits.utility);
});

it('keeps Edit, Preview draft and the draft status on one row that scrolls sideways (UI-01)', async () => {
  const screen = render(<StaffLessonEditor {...uploadProps} lesson={lesson} userId={7} onBack={jest.fn()} onSave={jest.fn()} onReload={async () => lesson} />);
  await waitFor(() => expect(screen.getByLabelText('Save lesson')).toBeDisabled());
  let row = screen.getByText('Preview draft').parent;
  while (row && row.type !== ScrollView) row = row.parent;
  expect(row?.props.horizontal).toBe(true);
  expect(StyleSheet.flatten(row?.props.contentContainerStyle).flexWrap).toBeUndefined();
  for (const label of ['Edit', 'Preview draft']) expect(screen.getByText(label).props.numberOfLines).toBe(1);
});
