import AsyncStorage from '@react-native-async-storage/async-storage';
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react-native';
import { NativeVideoPlayer } from '../native-video-player';
import { InAppMediaPlayer } from '../in-app-media-player';

const mockListeners: Record<string, (event: never) => void> = {};
const mockPlayer = {
  replaceAsync: jest.fn().mockResolvedValue(undefined),
  pause: jest.fn(() => { mockPlayer.playing = false; }),
  play: jest.fn(),
  currentTime: 0,
  rate: 1,
  get playbackRate() { return this.rate; },
  set playbackRate(rate: number) {
    this.rate = rate;
    // Simulate the iOS setter starting a paused player while it is loading.
    if (this.status === 'loading') this.playing = true;
  },
  playing: false,
  status: 'readyToPlay',
};
jest.mock('@react-native-async-storage/async-storage', () => jest.requireActual('@react-native-async-storage/async-storage/jest/async-storage-mock'));
jest.mock('expo', () => ({ useEventListener: (_player: unknown, name: string, listener: (event: never) => void) => { mockListeners[name] = listener; } }));
jest.mock('expo-video', () => ({ useVideoPlayer: () => mockPlayer, VideoView: jest.requireActual('react-native').View }));
jest.mock('expo-screen-orientation', () => ({ lockAsync: jest.fn().mockResolvedValue(undefined), OrientationLock: { PORTRAIT_UP: 1 } }));
jest.mock('react-native-webview', () => ({ WebView: jest.requireActual('react-native').View }));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));
jest.mock('@/lib/external-links', () => ({ openExternalPage: jest.fn() }));
const fetchStream = () => Promise.resolve({ stream_url: 'https://example.com/video.mp4', expires_at: new Date(Date.now() + 3600000).toISOString() });

beforeEach(() => {
  mockPlayer.playbackRate = 1;
  mockPlayer.playing = false;
  mockPlayer.status = 'readyToPlay';
  mockPlayer.pause.mockClear();
  mockPlayer.play.mockClear();
});
afterEach(cleanup);
it.each(['native', 'embedded'])('%s player stops cleanup, queued, and later event saves when tracking is disabled', async (kind) => {
  let finishSave!: () => void;
  const save = jest.fn(() => new Promise<void>(resolve => { finishSave = resolve; }));
  const nextSave = jest.fn().mockResolvedValue(undefined);
  const element = (trackProgress: boolean, saveProgress = save) => kind === 'native'
    ? <NativeVideoPlayer title="Test" fetchStream={fetchStream} saveProgress={saveProgress} trackProgress={trackProgress} />
    : <InAppMediaPlayer title="Test" url="https://www.youtube.com/watch?v=dQw4w9WgXcQ" saveProgress={saveProgress} trackProgress={trackProgress} />;
  const screen = render(element(true));
  await act(async () => {});
  const progress = (playing = false) => {
    if (kind === 'native') {
      mockListeners.sourceLoad({ duration: 100 } as never);
      mockListeners.playingChange({ isPlaying: false } as never);
    } else {
      screen.getByLabelText('Test YouTube player').props.onMessage({ nativeEvent: { data: JSON.stringify({ type: 'progress', position: 12, duration: 100, playing }) } });
    }
  };
  act(() => progress(true));
  expect(save).toHaveBeenCalledTimes(1);
  act(() => progress());
  screen.rerender(element(false, nextSave));
  expect(save).toHaveBeenCalledTimes(1);
  expect(nextSave).not.toHaveBeenCalled();
  await act(async () => { finishSave(); });
  act(() => {
    progress(true);
    progress();
  });
  screen.unmount();
  expect(save).toHaveBeenCalledTimes(1);
  expect(nextSave).not.toHaveBeenCalled();
});

it('lets lesson section saves through when rounded native progress has not changed', async () => {
  const saveProgress = jest.fn().mockResolvedValue(undefined);
  const screen = render(<NativeVideoPlayer title="Test" fetchStream={fetchStream} saveProgress={saveProgress} onPlaybackSample={jest.fn()} trackProgress />);
  await act(async () => {});

  await act(async () => {
    mockListeners.sourceLoad({ duration: 100 } as never);
    mockListeners.playingChange({ isPlaying: true } as never);
  });
  await act(async () => {
    mockListeners.timeUpdate({ currentTime: 0.2 } as never);
    mockListeners.playingChange({ isPlaying: false } as never);
  });

  expect(saveProgress).toHaveBeenCalledTimes(2);
  expect(saveProgress.mock.calls[1]).toEqual(saveProgress.mock.calls[0]);
  screen.unmount();
});

it('keeps a direct native stream loaded through progress refreshes', async () => {
  mockPlayer.replaceAsync.mockClear();
  const saveProgress = jest.fn().mockResolvedValue(undefined);
  const element = (url: string, position: number) => <InAppMediaPlayer
    title="Test" url={url} initialPosition={position} initialTotalWatched={position} saveProgress={saveProgress} trackProgress
  />;
  const url = 'https://example.com/video.mp4';
  const screen = render(element(url, 0));
  await act(async () => {});
  expect(mockPlayer.replaceAsync).toHaveBeenCalledTimes(1);
  screen.rerender(element(url, 8));
  await act(async () => {});
  expect(mockPlayer.replaceAsync).toHaveBeenCalledTimes(1);

  const nextUrl = 'https://example.com/alternate.mp4';
  screen.rerender(element(nextUrl, 8));
  await act(async () => {});
  expect(mockPlayer.replaceAsync).toHaveBeenCalledTimes(2);
  expect(mockPlayer.replaceAsync).toHaveBeenLastCalledWith(expect.objectContaining({ uri: nextUrl }));
});

it('resumes native playback at initialPosition and reports playback state for section highlighting', async () => {
  mockPlayer.currentTime = 0;
  const onPlaybackStateChange = jest.fn();
  const screen = render(
    <NativeVideoPlayer
      title="Class recording"
      initialPosition={75}
      fetchStream={fetchStream}
      saveProgress={jest.fn().mockResolvedValue(undefined)}
      onPlaybackStateChange={onPlaybackStateChange}
      trackProgress
    />,
  );
  await act(async () => {});
  act(() => {
    mockListeners.sourceLoad({ duration: 240 } as never);
  });
  expect(mockPlayer.currentTime).toBe(75);
  expect(onPlaybackStateChange).toHaveBeenLastCalledWith({ currentTime: 75, playing: false });

  act(() => {
    mockListeners.playingChange({ isPlaying: true } as never);
    mockListeners.timeUpdate({ currentTime: 78 } as never);
  });
  expect(onPlaybackStateChange).toHaveBeenLastCalledWith({ currentTime: 78, playing: true });

  act(() => {
    mockListeners.playingChange({ isPlaying: false } as never);
  });
  expect(onPlaybackStateChange).toHaveBeenLastCalledWith({ currentTime: 75, playing: false });
  screen.unmount();
});

it('shows an Open recording action for Google Drive links instead of an embed', () => {
  const openExternalPage = jest.requireMock('@/lib/external-links').openExternalPage as jest.Mock;
  openExternalPage.mockClear();
  const screen = render(
    <InAppMediaPlayer
      kind="recording"
      title="Week 1 Replay"
      url="https://drive.google.com/file/d/abc123/view"
    />,
  );
  expect(screen.getByText('This recording opens in your browser')).toBeTruthy();
  expect(screen.getByText(/Automatic watch progress isn’t tracked/)).toBeTruthy();
  expect(screen.getByRole('link', { name: 'Open recording' })).toBeTruthy();
});

it('shows the current speed in a compact picker and restores a choice on the next video', async () => {
  await AsyncStorage.clear();
  const props = { fetchStream, saveProgress: jest.fn().mockResolvedValue(undefined), userId: 42 };
  const first = render(<NativeVideoPlayer title="First lesson" {...props} />);
  await act(async () => {});
  act(() => mockListeners.sourceLoad({ duration: 100 } as never));
  const trigger = first.getByRole('button', { name: 'Playback speed, 1 times' });
  await waitFor(() => expect(trigger).toBeEnabled());
  expect(first.queryAllByRole('radio')).toHaveLength(0);
  fireEvent.press(trigger);
  expect(first.getAllByRole('radio').map((option) => option.props.accessibilityLabel)).toEqual(
    [0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2].map((rate) => `Play at ${rate} times speed`),
  );
  fireEvent.press(first.getByRole('radio', { name: 'Play at 1.1 times speed' }));
  expect(first.getByRole('button', { name: 'Playback speed, 1.1 times' })).toBeVisible();
  expect(first.queryAllByRole('radio')).toHaveLength(0);
  expect(mockPlayer.pause).toHaveBeenCalledTimes(1);
  expect(mockPlayer.play).not.toHaveBeenCalled();
  act(() => {
    mockListeners.sourceLoad({ duration: 100 } as never);
    mockPlayer.playbackRate = Math.fround(1.1);
    mockListeners.playbackRateChange({ playbackRate: mockPlayer.playbackRate } as never);
  });
  expect(first.getByRole('button', { name: 'Playback speed, 1.1 times' })).toBeVisible();
  first.unmount();

  mockPlayer.playbackRate = 1;
  const next = render(<NativeVideoPlayer title="Next lesson" {...props} />);
  await waitFor(() => expect(next.getByRole('button', { name: 'Playback speed, 1.1 times' })).toBeEnabled());
  expect(mockPlayer).toHaveProperty('playbackRate', 1.1);
  mockPlayer.playbackRate = 1;
  act(() => mockListeners.sourceLoad({ duration: 100 } as never));
  expect(mockPlayer).toHaveProperty('playbackRate', 1.1);
  next.unmount();

  const other = render(<NativeVideoPlayer title="Other learner" {...props} userId={43} />);
  await waitFor(() => expect(other.getByRole('button', { name: 'Playback speed, 1 times' })).toBeEnabled());
});

it('stays paused when applying a saved speed before playback is ready', async () => {
  let finishRead!: (rate: string) => void;
  const pendingRead = new Promise<string>((resolve) => { finishRead = resolve; });
  jest.mocked(AsyncStorage.getItem).mockReturnValueOnce(pendingRead);
  mockPlayer.status = 'loading';
  const screen = render(<NativeVideoPlayer title="Test" fetchStream={fetchStream} saveProgress={jest.fn().mockResolvedValue(undefined)} userId={52} />);
  await act(async () => {});
  // Metadata can arrive before Expo has buffered enough to finish loading.
  act(() => mockListeners.sourceLoad({ duration: 100 } as never));
  await act(async () => { finishRead('1.5'); });

  expect(screen.getByRole('button', { name: 'Playback speed, 1.5 times' })).toBeVisible();
  expect(mockPlayer.playbackRate).toBe(1.5);
  expect(mockPlayer.pause).toHaveBeenCalledTimes(1);
  expect(mockPlayer.play).not.toHaveBeenCalled();
  expect(mockPlayer.playing).toBe(false);
});

it('leaves playback waiting for the buffer when changing speed', async () => {
  const screen = render(<NativeVideoPlayer title="Test" fetchStream={fetchStream} saveProgress={jest.fn().mockResolvedValue(undefined)} />);
  await act(async () => {});
  act(() => {
    mockListeners.sourceLoad({ duration: 100 } as never);
    mockPlayer.playing = true;
    mockListeners.playingChange({ isPlaying: true } as never);
  });
  await act(async () => {
    mockPlayer.status = 'loading';
    mockPlayer.playing = false;
    mockListeners.playingChange({ isPlaying: false } as never);
  });

  fireEvent.press(screen.getByRole('button', { name: 'Playback speed, 1 times' }));
  fireEvent.press(screen.getByRole('radio', { name: 'Play at 1.5 times speed' }));
  expect(mockPlayer.playbackRate).toBe(1.5);
  expect(mockPlayer.pause).not.toHaveBeenCalled();
  expect(mockPlayer.play).not.toHaveBeenCalled();
});

it('stays paused when changing speed after the learner pauses and loading starts', async () => {
  const screen = render(<NativeVideoPlayer title="Test" fetchStream={fetchStream} saveProgress={jest.fn().mockResolvedValue(undefined)} />);
  await act(async () => {});
  act(() => {
    mockListeners.sourceLoad({ duration: 100 } as never);
    mockPlayer.playing = true;
    mockListeners.playingChange({ isPlaying: true } as never);
  });
  await act(async () => {
    mockPlayer.playing = false;
    mockListeners.playingChange({ isPlaying: false } as never);
    mockPlayer.status = 'loading';
  });

  fireEvent.press(screen.getByRole('button', { name: 'Playback speed, 1 times' }));
  fireEvent.press(screen.getByRole('radio', { name: 'Play at 1.5 times speed' }));
  expect(mockPlayer.playbackRate).toBe(1.5);
  expect(mockPlayer.pause).toHaveBeenCalledTimes(1);
  expect(mockPlayer.play).not.toHaveBeenCalled();
  expect(mockPlayer.playing).toBe(false);
});

it.each(['app picker', 'native controls'])('keeps a newer choice from the %s when a stale saved rate arrives', async (control) => {
  const key = 'csg:playback-rate:v1:51';
  let finishRead!: (rate: string) => void;
  const pendingRead = new Promise<string>((resolve) => { finishRead = resolve; });
  jest.mocked(AsyncStorage.getItem).mockReturnValueOnce(pendingRead);

  const screen = render(<NativeVideoPlayer title="Test" fetchStream={fetchStream} saveProgress={jest.fn().mockResolvedValue(undefined)} userId={51} />);
  await act(async () => {});
  act(() => mockListeners.sourceLoad({ duration: 100 } as never));

  if (control === 'app picker') {
    fireEvent.press(screen.getByRole('button', { name: 'Playback speed, 1 times' }));
    fireEvent.press(screen.getByRole('radio', { name: 'Play at 1.5 times speed' }));
  } else {
    act(() => {
      mockPlayer.playbackRate = 1.5;
      mockListeners.playbackRateChange({ playbackRate: 1.5 } as never);
    });
  }
  await act(async () => { finishRead('1.75'); });

  expect(screen.getByRole('button', { name: 'Playback speed, 1.5 times' })).toBeVisible();
  expect(mockPlayer.playbackRate).toBe(1.5);
  expect(await AsyncStorage.getItem(key)).toBe('1.5');
});

it('clamps an external native speed and exposes the checked and selected state', async () => {
  const key = 'csg:playback-rate:v1:48';
  const screen = render(<NativeVideoPlayer title="Test" fetchStream={fetchStream} saveProgress={jest.fn().mockResolvedValue(undefined)} userId={48} />);
  await waitFor(() => expect(screen.getByRole('button', { name: 'Playback speed, 1 times' })).toBeEnabled());
  act(() => {
    mockListeners.sourceLoad({ duration: 100 } as never);
    mockPlayer.playbackRate = 3;
    mockListeners.playbackRateChange({ playbackRate: 3 } as never);
  });
  expect(mockPlayer.playbackRate).toBe(2);
  fireEvent.press(screen.getByRole('button', { name: 'Playback speed, 2 times' }));
  expect(screen.getByRole('radio', { name: 'Play at 2 times speed', checked: true, selected: true })).toBeVisible();
  await waitFor(async () => expect(await AsyncStorage.getItem(key)).toBe('2'));
  mockPlayer.playbackRate = 1;
});

it('keeps the saved speed through a native reset before sourceLoad', async () => {
  const key = 'csg:playback-rate:v1:49';
  await AsyncStorage.setItem(key, '1.75');
  const screen = render(<NativeVideoPlayer title="Test" fetchStream={fetchStream} saveProgress={jest.fn().mockResolvedValue(undefined)} userId={49} />);
  await act(async () => {});
  expect(mockPlayer.playbackRate).toBe(1.75);

  await act(async () => {
    mockPlayer.playbackRate = 1;
    mockListeners.playbackRateChange({ playbackRate: 1 } as never);
  });
  act(() => mockListeners.sourceLoad({ duration: 100 } as never));
  // A delayed reset event can also arrive after the player has restored its speed.
  act(() => mockListeners.playbackRateChange({ playbackRate: 1 } as never));

  expect(mockPlayer.playbackRate).toBe(1.75);
  expect(await AsyncStorage.getItem(key)).toBe('1.75');
  expect(screen.getByRole('button', { name: 'Playback speed, 1.75 times' })).toBeVisible();
});

it.each([0, NaN])('keeps the active speed and section credit after an invalid rate of %s', async (invalidRate) => {
  const key = 'csg:playback-rate:v1:50';
  await AsyncStorage.setItem(key, '1.75');
  const onPlaybackSample = jest.fn();
  const screen = render(
    <NativeVideoPlayer title="Test" fetchStream={fetchStream} saveProgress={jest.fn().mockResolvedValue(undefined)}
      userId={50} onPlaybackSample={onPlaybackSample} />,
  );
  await act(async () => {});
  const clock = jest.spyOn(Date, 'now');
  try {
    clock.mockReturnValue(10_000);
    await act(async () => {
      mockListeners.sourceLoad({ duration: 100 } as never);
      mockListeners.playingChange({ isPlaying: true } as never);
    });
    clock.mockReturnValue(11_000);
    act(() => mockListeners.timeUpdate({ currentTime: 1.75 } as never));
    expect(onPlaybackSample).toHaveBeenLastCalledWith(0, 1.75, 1.75);

    clock.mockReturnValue(12_000);
    act(() => {
      mockPlayer.playbackRate = invalidRate;
      mockListeners.playbackRateChange({ playbackRate: invalidRate } as never);
      mockListeners.timeUpdate({ currentTime: 3.5 } as never);
    });
    expect(onPlaybackSample).toHaveBeenLastCalledWith(1.75, 3.5, 1.75);
    expect(screen.getByRole('button', { name: 'Playback speed, 1.75 times' })).toBeVisible();
    expect(await AsyncStorage.getItem(key)).toBe('1.75');
  } finally {
    clock.mockRestore();
    mockPlayer.playbackRate = 1;
  }
});

it('applies the last speed in embedded HTML and saves only explicit rate messages', async () => {
  const key = 'csg:playback-rate:v1:42';
  await AsyncStorage.setItem(key, '1.75');
  const view = render(<InAppMediaPlayer title="Linked recording" url="https://vimeo.com/123456" userId={42} />);
  const webView = await view.findByLabelText('Linked recording Vimeo player');
  expect(webView.props.source.html).toContain('restoringRate = 1.75');
  const report = (message: object) => fireEvent(webView, 'message', { nativeEvent: { data: JSON.stringify(message) } });
  report({ type: 'progress', position: 1, duration: 100, rate: 1 });
  expect(await AsyncStorage.getItem(key)).toBe('1.75');
  report({ type: 'playbackratechange', rate: 1.25 });
  await waitFor(async () => expect(await AsyncStorage.getItem(key)).toBe('1.25'));
  expect(webView.props.source.html).toContain('restoringRate = 1.75');
});
