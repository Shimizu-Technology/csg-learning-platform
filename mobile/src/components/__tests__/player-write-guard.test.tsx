import AsyncStorage from '@react-native-async-storage/async-storage';
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react-native';
import { createRef } from 'react';
import { SectionCoverage } from '@/lib/section-watch';
import { NativeVideoPlayer, type NativeVideoPlayerHandle } from '../native-video-player';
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
  mockPlayer.currentTime = 0;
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

it('remembers a saved speed without starting playback before it is ready', async () => {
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
  expect(mockPlayer.playbackRate).toBe(1);
  expect(mockPlayer.pause).not.toHaveBeenCalled();
  expect(mockPlayer.play).not.toHaveBeenCalled();
  expect(mockPlayer.playing).toBe(false);
});

it('defers a speed change during buffering and applies it when playback resumes', async () => {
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
  expect(mockPlayer.playbackRate).toBe(1);
  expect(mockPlayer.pause).not.toHaveBeenCalled();
  expect(mockPlayer.play).not.toHaveBeenCalled();
  act(() => {
    mockPlayer.status = 'readyToPlay';
    mockPlayer.playing = true;
    mockListeners.playingChange({ isPlaying: true } as never);
  });
  expect(mockPlayer.playbackRate).toBe(1.5);
  expect(mockPlayer.pause).not.toHaveBeenCalled();
});

it('keeps a native pause made during buffering even when it emits no new playing event', async () => {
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
  // Native controls pause an already stalled AVPlayer without a JS event.

  fireEvent.press(screen.getByRole('button', { name: 'Playback speed, 1 times' }));
  fireEvent.press(screen.getByRole('radio', { name: 'Play at 1.5 times speed' }));
  expect(screen.getByRole('button', { name: 'Playback speed, 1.5 times' })).toBeVisible();
  expect(mockPlayer.playbackRate).toBe(1);
  expect(mockPlayer.pause).not.toHaveBeenCalled();
  expect(mockPlayer.play).not.toHaveBeenCalled();
  expect(mockPlayer.playing).toBe(false);
  act(() => {
    mockPlayer.status = 'readyToPlay';
    mockListeners.statusChange({ status: 'readyToPlay' } as never);
  });
  expect(mockPlayer.playing).toBe(false);
});

it.each([[1, 6, 0], [1.5, 7, 0], [1, 6, 1]])('checks section coverage at %sx with a pause at %ss and a %ss skip', async (rate, pauseAt, skip) => {
  const ref = createRef<NativeVideoPlayerHandle>();
  const coverage = new SectionCoverage([{ label: 'Overview', start_seconds: 0, end_seconds: 8, required: true }]);
  const finished: string[] = [];
  const saveProgress = jest.fn().mockResolvedValue(undefined);
  const onStopAtReached = jest.fn();
  const screen = render(<NativeVideoPlayer ref={ref} title="Test" fetchStream={fetchStream} saveProgress={saveProgress}
    onStopAtReached={onStopAtReached} onPlaybackSample={(from, to, watched) => finished.push(...coverage.observe(from, to, watched))} />);
  await act(async () => {});
  const clock = jest.spyOn(Date, 'now');
  let now = 10_000;
  clock.mockImplementation(() => now);
  const tick = (position: number, previous: number) => {
    now += (position - previous) / rate * 1000;
    mockPlayer.currentTime = position;
    mockListeners.timeUpdate({ currentTime: position } as never);
  };
  try {
    act(() => {
      mockListeners.sourceLoad({ duration: 100 } as never);
      if (rate !== 1) {
        fireEvent.press(screen.getByRole('button', { name: 'Playback speed, 1 times' }));
      }
    });
    if (rate !== 1) fireEvent.press(screen.getByRole('radio', { name: 'Play at 1.5 times speed' }));
    await act(async () => {
      ref.current!.seekTo(0, true, 8);
      mockPlayer.playing = true;
      mockListeners.playingChange({ isPlaying: true } as never);
      tick(0, 0); // Seek landing starts coverage at the actual playhead.
      for (let second = 1; second < pauseAt; second++) tick(second, second - 1);
      now += 1000 / rate;
      mockPlayer.currentTime = pauseAt;
      mockPlayer.playing = false;
      mockListeners.playingChange({ isPlaying: false } as never);
    });
    expect(finished).toEqual([]);
    expect(saveProgress).toHaveBeenLastCalledWith(expect.objectContaining({ total_watched_seconds: pauseAt }));
    await act(async () => {
      now += 30_000;
      if (skip) tick(pauseAt + skip, pauseAt);
      mockPlayer.playing = true;
      mockListeners.playingChange({ isPlaying: true } as never);
      for (let second = pauseAt + skip + 1; second <= 8; second++) tick(second, second - 1);
    });
    expect(finished).toEqual(skip ? [] : ['0:8']);
    expect(onStopAtReached).toHaveBeenCalledTimes(1);
    expect(saveProgress).toHaveBeenLastCalledWith({ last_position_seconds: 8, total_watched_seconds: 8 - skip, duration_seconds: 100 });
  } finally {
    clock.mockRestore();
  }
});

it.each([
  ['app picker', 2, 0.75, 250, 200],
  ['native controls', 2, 0.75, 250, 200],
  ['app picker', 1.5, 1, 1000, 750],
  ['native controls', 1.5, 1, 1000, 750],
] as const)('finishes a fully watched section after the %s slows playback from %sx to %sx', async (control, oldRate, nextRate, tickMs, changeMs) => {
  const ref = createRef<NativeVideoPlayerHandle>();
  const coverage = new SectionCoverage([{ label: 'Overview', start_seconds: 0, end_seconds: 8, required: true }]);
  const finished: string[] = [];
  const sample = jest.fn((from: number, to: number, watched: number) => finished.push(...coverage.observe(from, to, watched)));
  const saveProgress = jest.fn().mockResolvedValue(undefined);
  const screen = render(<NativeVideoPlayer ref={ref} title="Test" fetchStream={fetchStream} saveProgress={saveProgress} onPlaybackSample={sample} />);
  await act(async () => {});
  let now = 10_000;
  const clock = jest.spyOn(Date, 'now').mockImplementation(() => now);
  const tick = (ms: number, rate: number) => {
    const time = Math.min(8, mockPlayer.currentTime + ms * rate / 1000);
    now += ms;
    mockPlayer.currentTime = time;
    mockListeners.timeUpdate({ currentTime: time } as never);
  };
  try {
    act(() => mockListeners.sourceLoad({ duration: 100 } as never));
    fireEvent.press(screen.getByRole('button', { name: 'Playback speed, 1 times' }));
    fireEvent.press(screen.getByRole('radio', { name: `Play at ${oldRate} times speed` }));
    act(() => {
      ref.current!.seekTo(0, true, 8);
      mockPlayer.playing = true;
      mockListeners.playingChange({ isPlaying: true } as never);
      tick(0, oldRate);
      tick(tickMs, oldRate);
    });
    const beforeChange = mockPlayer.currentTime;
    const atChange = beforeChange + changeMs * oldRate / 1000;
    now += changeMs;
    mockPlayer.currentTime = atChange;
    if (control === 'app picker') {
      fireEvent.press(screen.getByRole('button', { name: `Playback speed, ${oldRate} times` }));
      fireEvent.press(screen.getByRole('radio', { name: `Play at ${nextRate} times speed` }));
    }
    act(() => {
      mockPlayer.playbackRate = nextRate;
      mockListeners.playbackRateChange({ playbackRate: nextRate } as never);
    });
    expect(sample).toHaveBeenLastCalledWith(beforeChange, atChange, atChange - beforeChange);
    await act(async () => {
      tick(tickMs - changeMs, nextRate);
      while (mockPlayer.currentTime < 8) tick(tickMs, nextRate);
    });
    expect(finished).toEqual(['0:8']);
    expect(sample.mock.calls.reduce((total, [, , watched]) => total + watched, 0)).toBeCloseTo(8);
    expect(saveProgress).toHaveBeenLastCalledWith(expect.objectContaining({ last_position_seconds: 8, total_watched_seconds: 8 }));
  } finally {
    clock.mockRestore();
  }
});

it('carries a same-millisecond playback tail across pause and duplicate paused ticks', async () => {
  const ref = createRef<NativeVideoPlayerHandle>();
  const coverage = new SectionCoverage([{ label: 'Overview', start_seconds: 0, end_seconds: 8, required: true }]);
  const finished: string[] = [];
  const sample = jest.fn((from: number, to: number, watched: number) => finished.push(...coverage.observe(from, to, watched)));
  const saveProgress = jest.fn().mockResolvedValue(undefined);
  render(<NativeVideoPlayer ref={ref} title="Test" fetchStream={fetchStream} saveProgress={saveProgress} onPlaybackSample={sample} />);
  await act(async () => {});
  let now = 10_000;
  const clock = jest.spyOn(Date, 'now').mockImplementation(() => now);
  const tick = (time: number, elapsed = 0) => {
    now += elapsed;
    mockPlayer.currentTime = time;
    mockListeners.timeUpdate({ currentTime: time } as never);
  };
  try {
    await act(async () => {
      mockListeners.sourceLoad({ duration: 100 } as never);
      ref.current!.seekTo(0, true, 8);
      mockPlayer.playing = true;
      mockListeners.playingChange({ isPlaying: true } as never);
      tick(0);
      for (let time = 1; time <= 6; time++) tick(time, 1000);
      tick(6.0625);
      mockPlayer.currentTime = 6.125;
      mockPlayer.playing = false;
      mockListeners.playingChange({ isPlaying: false } as never);
      tick(6.125, 30_000);
    });
    expect(sample).toHaveBeenLastCalledWith(5, 6, 1);
    await act(async () => {
      mockPlayer.playing = true;
      mockListeners.playingChange({ isPlaying: true } as never);
      tick(6.375, 250);
    });
    expect(sample).toHaveBeenLastCalledWith(6, 6.375, 0.375);
    await act(async () => tick(8, 1625));
    expect(finished).toEqual(['0:8']);
    expect(saveProgress).toHaveBeenLastCalledWith(expect.objectContaining({ last_position_seconds: 8, total_watched_seconds: 8 }));
  } finally {
    clock.mockRestore();
  }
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
