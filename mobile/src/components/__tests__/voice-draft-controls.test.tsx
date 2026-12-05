import AsyncStorage from '@react-native-async-storage/async-storage';
import { act, fireEvent, render, renderHook } from '@testing-library/react-native';
import { StyleSheet } from 'react-native';

import { useVoiceDraft } from '@/hooks/use-voice-draft';
import type { CsgApi } from '@/lib/api';
import { VoiceDraftButton, VoiceDraftPanel } from '../voice-draft-controls';

jest.mock('expo-audio', () => ({
  AudioModule: { getRecordingPermissionsAsync: jest.fn(async () => ({ granted: true })) },
  setAudioModeAsync: jest.fn(async () => {}),
}));
jest.mock('expo-file-system', () => ({ File: jest.fn(() => ({ exists: true, delete: mockDeleteFile })) }));

jest.mock('lucide-react-native', () => {
  const Icon = () => null;
  return { AudioLines: Icon, CircleAlert: Icon, Mic: Icon, RotateCcw: Icon, Square: Icon, X: Icon };
});

const mockUser = { is_staff: false };
const mockSchool = { voiceDictation: false };
const mockEnrollments: { cohort: { id: number; features?: { voice_dictation: boolean } } }[] = [];
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ schoolScope: 'actualize', school: mockSchool, user: mockUser, enrollments: mockEnrollments }) }));
const mockDeleteFile = jest.fn();
const mockRecorder = {
  uri: 'file:///voice.m4a',
  prepareToRecordAsync: jest.fn(async () => {}),
  record: jest.fn(),
  stop: jest.fn(async () => {}),
  getStatus: jest.fn(() => ({ isRecording: true, durationMillis: 5_000 })),
};
const mockRecorderState = { isRecording: true, durationMillis: 5_000 };
let mockOwner: string | null = null;
const mockClaim = (owner: string) => { mockOwner = owner; return true; };
const mockOwns = (owner: string) => mockOwner === owner;
const mockRelease = (owner: string) => { if (mockOwns(owner)) mockOwner = null; };
jest.mock('@/providers/voice-recorder-provider', () => ({
  useSharedVoiceRecorder: () => ({
    recorder: mockRecorder, recorderState: mockRecorderState, claim: mockClaim, owns: mockOwns, release: mockRelease,
  }),
}));
jest.mock('@react-native-async-storage/async-storage', () => jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'));

function Composer({ cohortId }: { cohortId?: number }) {
  const voice = useVoiceDraft({
    api: {} as CsgApi, demo: false, surface: 'message', cohortId, draft: '',
    selection: { start: 0, end: 0 }, onDraftChange: jest.fn(), onSelectionChange: jest.fn(),
  });
  return <VoiceDraftButton enabled={voice.enabled} state={voice.state} onPress={() => void voice.start()} />;
}

beforeEach(() => {
  jest.clearAllMocks();
  mockOwner = null;
  mockRecorderState.isRecording = true;
  mockRecorderState.durationMillis = 5_000;
  mockSchool.voiceDictation = false;
  mockUser.is_staff = false;
  mockEnrollments.length = 0;
});

it('hides the mic when the selected school has dictation off', () => {
  const view = render(<Composer />);
  expect(view.queryByLabelText('Dictate a draft')).toBeNull();
  mockSchool.voiceDictation = true;
  view.rerender(<Composer />);
  expect(view.getByLabelText('Dictate a draft')).toBeTruthy();
  mockEnrollments.push({ cohort: { id: 1, features: { voice_dictation: false } } }, { cohort: { id: 2 } });
  view.rerender(<Composer cohortId={1} />);
  expect(view.queryByLabelText('Dictate a draft')).toBeNull();
  view.rerender(<Composer cohortId={2} />);
  expect(view.getByLabelText('Dictate a draft')).toBeTruthy();
});

it('keeps the staff composer mic available with an opted-out enrollment', () => {
  mockSchool.voiceDictation = true;
  mockUser.is_staff = true;
  mockEnrollments.push({ cohort: { id: 1, features: { voice_dictation: false } } });

  const view = render(<Composer />);
  expect(view.getByLabelText('Dictate a draft')).toBeTruthy();
});

it.each([false, true])('discards audio without uploading on opt-out (stop already requested: %s)', async (stopping) => {
  mockSchool.voiceDictation = true;
  await AsyncStorage.setItem('csg.voice.permission-explained.v1.actualize', 'true');
  const transcribeVoice = jest.fn();
  const api = { transcribeVoice } as unknown as CsgApi;
  const onDraftChange = jest.fn();
  const onSelectionChange = jest.fn();
  const { result, rerender } = renderHook(() => useVoiceDraft({
    api, demo: false, surface: 'message', cohortId: 1, draft: 'Typed draft',
    selection: { start: 0, end: 0 }, onDraftChange, onSelectionChange,
  }));
  await act(async () => result.current.start());
  expect(result.current.state).toBe('recording');

  let finishStop: (() => void) | undefined;
  if (stopping) {
    mockRecorder.stop.mockImplementationOnce(() => new Promise<void>((resolve) => { finishStop = resolve; }));
    act(() => { void result.current.stop(); });
  }

  mockEnrollments.push({ cohort: { id: 1, features: { voice_dictation: false } } });
  rerender({});
  expect(mockRecorder.stop).toHaveBeenCalledTimes(1);
  await act(async () => { finishStop?.(); });
  expect(result.current.state).toBe('idle');
  expect(result.current.hasRecording).toBe(false);
  expect(mockDeleteFile).toHaveBeenCalled();
  expect(mockOwner).toBeNull();

  mockRecorderState.isRecording = false;
  mockRecorderState.durationMillis = 300_000;
  rerender({});
  await act(async () => { result.current.retry(); });
  expect(transcribeVoice).not.toHaveBeenCalled();
  expect(onDraftChange).not.toHaveBeenCalled();
});

const handlers = {
  onStop: jest.fn(),
  onCancel: jest.fn(),
  onRetry: jest.fn(),
  onRecordAgain: jest.fn(),
  onRestore: jest.fn(),
  onDismiss: jest.fn(),
};

describe('VoiceDraftPanel', () => {
  beforeEach(() => jest.clearAllMocks());

  it('shows an open-ended listening experience until the final warning window', () => {
    const view = render(
      <VoiceDraftPanel state="recording" durationMillis={91_000} maxDurationSeconds={300} metering={-20} error={null} notice={null} hasReview={false} {...handlers} />,
    );

    expect(view.getByText('Listening…')).toBeTruthy();
    expect(view.getByText('1:31')).toBeTruthy();
    expect(view.queryByText(/left/)).toBeNull();
    expect(view.getByLabelText('Stop and transcribe recording')).toBeTruthy();
  });

  it('warns when a five-minute recording is nearly full', () => {
    const view = render(
      <VoiceDraftPanel state="recording" durationMillis={280_000} maxDurationSeconds={300} error={null} notice={null} hasReview={false} {...handlers} />,
    );

    expect(view.getByText('4:40 · 20s left')).toBeTruthy();
  });

  it('preserves failed audio for retry or a fresh recording', () => {
    const view = render(
      <VoiceDraftPanel state="error" durationMillis={0} error="The voice service is temporarily unavailable." notice={null} hasReview={false} hasRecording {...handlers} />,
    );

    fireEvent.press(view.getByText('Retry transcription'));
    fireEvent.press(view.getByText('Record again'));
    expect(handlers.onRetry).toHaveBeenCalledTimes(1);
    expect(handlers.onRecordAgain).toHaveBeenCalledTimes(1);
  });

  it('stacks the primary retry action above flexible secondary actions', () => {
    const view = render(
      <VoiceDraftPanel state="error" durationMillis={0} error="The voice service is temporarily unavailable. Try again when your connection is stable." notice={null} hasReview={false} hasRecording {...handlers} />,
    );

    const retryStyle = StyleSheet.flatten(view.getByLabelText('Retry transcription').props.style);
    const recordAgainStyle = StyleSheet.flatten(view.getByLabelText('Discard this recording and record again').props.style);
    const dismissStyle = StyleSheet.flatten(view.getByLabelText('Dismiss voice draft error').props.style);

    expect(retryStyle).toMatchObject({ width: '100%', minHeight: 48 });
    expect(recordAgainStyle).toMatchObject({ flex: 1, minHeight: 46 });
    expect(dismissStyle).toMatchObject({ flex: 1, minHeight: 46 });
    expect(view.getByTestId('voice-error-actions')).toBeTruthy();
    expect(view.getByText('Your recording is saved for this retry.')).toBeTruthy();
  });
});
