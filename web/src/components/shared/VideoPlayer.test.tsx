// @vitest-environment jsdom

import { act, createRef } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { clearPlaybackRate, readPlaybackRate, rememberPlaybackRate } from '../../lib/playbackRate'
import { signOutViewer } from '../../lib/signOutViewer'
import { SectionCoverage } from '../../lib/sectionWatch'
import { VideoPlayer, type VideoPlayerHandle } from './VideoPlayer'

const viewer = vi.hoisted(() => ({ id: 17 }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: viewer }) }))

describe('VideoPlayer section seeking', () => {
  const roots: ReturnType<typeof createRoot>[] = []

  afterEach(() => {
    roots.splice(0).forEach((root) => act(() => root.unmount()))
    vi.useRealTimers()
    vi.restoreAllMocks()
    localStorage.clear()
    viewer.id = 17
  })

  it('applies all eight choices and restores the viewer speed on a different video', async () => {
    const mount = async (title: string) => {
      const container = document.createElement('div')
      const root = createRoot(container)
      roots.push(root)
      await act(async () => root.render(<VideoPlayer title={title} fetchStreamUrl={async () => '/synthetic.mp4'} onSaveProgress={vi.fn()} />))
      const video = container.querySelector('video')!
      act(() => video.dispatchEvent(new Event('loadedmetadata')))
      return { select: container.querySelector<HTMLSelectElement>('[aria-label="Playback speed"]')!, video }
    }
    const first = await mount('First lesson')
    expect(Array.from(first.select.options, ({ value }) => Number(value))).toEqual([0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2])
    act(() => {
      first.select.value = '1.75'
      first.select.dispatchEvent(new Event('change', { bubbles: true }))
    })
    expect(first.video.playbackRate).toBe(1.75)
    expect(first.video.defaultPlaybackRate).toBe(1.75)
    expect((await mount('Next lesson')).video.playbackRate).toBe(1.75)
    viewer.id = 99
    expect((await mount('Other learner')).video.playbackRate).toBe(1)
  })

  it('steps speed with ISO punctuation and skips composition, typing, modifiers and repeats', async () => {
    const container = document.body.appendChild(document.createElement('div'))
    const root = createRoot(container)
    roots.push(root)
    try {
      await act(async () => root.render(<>
        <VideoPlayer title="Lesson" fetchStreamUrl={async () => '/synthetic.mp4'} onSaveProgress={vi.fn()} enablePageShortcuts />
        <input /><textarea /><div contentEditable="plaintext-only" /><div data-code-editor><div tabIndex={0} /></div>
      </>))
      const video = container.querySelector('video')!
      const announcement = container.querySelector('[aria-live="polite"]')
      const press = (target: EventTarget, options: KeyboardEventInit = {}) =>
        act(() => { target.dispatchEvent(new KeyboardEvent('keydown', { key: '>', shiftKey: true, bubbles: true, ...options })) })

      press(document.body)
      expect(video.playbackRate).toBe(1.1)
      expect(announcement?.textContent).toBe('Playback speed 1.1×')
      for (const target of container.querySelectorAll('input, textarea, [contenteditable], [data-code-editor] > div')) press(target)
      for (const options of [{ isComposing: true }, { key: 'Process' }, { ctrlKey: true }, { altKey: true }, { metaKey: true }, { repeat: true }]) press(document.body, options)
      expect(video.playbackRate).toBe(1.1)
      press(container.querySelector('[tabindex="0"]')!, { key: '<', shiftKey: false, isComposing: true })
      expect(video.playbackRate).toBe(1.1)
      press(document.body, { key: '<', shiftKey: false })
      expect(video.playbackRate).toBe(1)
      for (let i = 0; i < 7; i += 1) press(document.body)
      expect(video.playbackRate).toBe(2)
      expect(announcement?.textContent).toBe('Playback speed 2×')
      const select = container.querySelector('select')!
      act(() => {
        select.value = '1.5'
        select.dispatchEvent(new Event('change', { bubbles: true }))
      })
      expect(announcement?.textContent).toBe('')
    } finally {
      container.remove()
    }
  })

  it('moves players already on the page, and in other tabs, to the viewer’s new speed only', async () => {
    const mount = async (title: string) => {
      const container = document.createElement('div')
      const root = createRoot(container)
      roots.push(root)
      await act(async () => root.render(<VideoPlayer title={title} fetchStreamUrl={async () => '/synthetic.mp4'} onSaveProgress={vi.fn()} />))
      const video = container.querySelector('video')!
      act(() => video.dispatchEvent(new Event('loadedmetadata')))
      return { select: container.querySelector<HTMLSelectElement>('[aria-label="Playback speed"]')!, video }
    }
    const first = await mount('Part 1')
    const second = await mount('Part 2')
    act(() => {
      first.select.value = '1.5'
      first.select.dispatchEvent(new Event('change', { bubbles: true }))
    })
    expect(second.video.playbackRate).toBe(1.5)
    expect(second.select.value).toBe('1.5')
    expect(readPlaybackRate(17)).toBe(1.5)

    // Another viewer on this browser keeps their own speed and doesn't move this one.
    act(() => rememberPlaybackRate(18, 0.75))
    expect(second.video.playbackRate).toBe(1.5)

    // A change in another tab arrives as a storage event for this viewer's key.
    act(() => {
      localStorage.setItem('csg:playback-rate:v1:17', '1.25')
      window.dispatchEvent(new StorageEvent('storage', { key: 'csg:playback-rate:v1:17', newValue: '1.25' }))
      window.dispatchEvent(new StorageEvent('storage', { key: 'csg:playback-rate:v1:18', newValue: '2' }))
    })
    expect(first.video.playbackRate).toBe(1.25)
    expect(second.video.playbackRate).toBe(1.25)
    expect(first.select.value).toBe('1.25')
  })

  it('syncs external rates, clamps above 2× and ignores the loading reset', async () => {
    rememberPlaybackRate(17, 1.5)
    const container = document.createElement('div')
    const root = createRoot(container)
    roots.push(root)
    const fetchStreamUrl = async () => '/synthetic.mp4'
    const render = () => root.render(<VideoPlayer title="Synthetic" fetchStreamUrl={fetchStreamUrl} onSaveProgress={vi.fn()} />)
    await act(async () => render())
    const video = container.querySelector('video')!
    const select = container.querySelector('select')!
    const externalRate = (rate: number) => act(() => {
      video.playbackRate = rate
      video.dispatchEvent(new Event('ratechange'))
    })
    externalRate(1)
    expect(readPlaybackRate(17)).toBe(1.5)
    expect(select.value).toBe('1.5')
    Object.defineProperty(video, 'readyState', { value: HTMLMediaElement.HAVE_METADATA })
    act(() => video.dispatchEvent(new Event('loadedmetadata')))
    externalRate(0.5)
    expect(video.defaultPlaybackRate).toBe(0.5)
    expect(select.value).toBe('0.5')
    expect(readPlaybackRate(17)).toBe(0.5)
    externalRate(3)
    expect(video.playbackRate).toBe(2)
    expect(video.defaultPlaybackRate).toBe(2)
    expect(select.value).toBe('2')
    expect(readPlaybackRate(17)).toBe(2)

    viewer.id = 18
    rememberPlaybackRate(18, 0.9)
    await act(async () => render())
    expect(video.playbackRate).toBe(0.9)
    expect(video.defaultPlaybackRate).toBe(0.9)
    expect(select.value).toBe('0.9')
  })

  it('keeps the saved 1.5× rate through a signed URL refresh', async () => {
    vi.useFakeTimers()
    rememberPlaybackRate(17, 1.5)
    const container = document.createElement('div')
    const root = createRoot(container)
    roots.push(root)
    const fetchStreamUrl = vi.fn<() => Promise<string>>()
      .mockResolvedValueOnce('/synthetic.mp4?token=first')
      .mockResolvedValueOnce('/synthetic.mp4?token=refresh')
    await act(async () => root.render(<VideoPlayer title="Synthetic" fetchStreamUrl={fetchStreamUrl} onSaveProgress={vi.fn()} />))
    const video = container.querySelector('video')!
    Object.defineProperty(video, 'readyState', { value: HTMLMediaElement.HAVE_METADATA })
    act(() => video.dispatchEvent(new Event('loadedmetadata')))
    video.currentTime = 24

    await act(async () => { await vi.advanceTimersByTimeAsync(90 * 60 * 1000) })
    expect(video.getAttribute('src')).toBe('/synthetic.mp4?token=refresh')
    act(() => {
      video.playbackRate = 1
      video.dispatchEvent(new Event('ratechange'))
    })
    expect(readPlaybackRate(17)).toBe(1.5)
    expect(container.querySelector('select')?.value).toBe('1.5')

    act(() => video.dispatchEvent(new Event('loadedmetadata')))
    expect(video.currentTime).toBe(24)
    expect(video.playbackRate).toBe(1.5)
    expect(video.defaultPlaybackRate).toBe(1.5)
    expect(readPlaybackRate(17)).toBe(1.5)
  })

  it('sign-out clears saved playback rates before and after Clerk runs', async () => {
    rememberPlaybackRate(17, 1.75)
    rememberPlaybackRate(18, 0.9)
    const signOut = vi.fn(async () => {
      expect(readPlaybackRate(17)).toBe(1)
      // An embedded player can report a final change mid sign-out.
      rememberPlaybackRate(17, 2)
    })
    await signOutViewer(signOut)
    expect(signOut).toHaveBeenCalledOnce()
    expect(readPlaybackRate(17)).toBe(1)
    expect(readPlaybackRate(18)).toBe(1)
  })

  it('clears one viewer’s playback rate without touching another’s', () => {
    rememberPlaybackRate(17, 1.75)
    rememberPlaybackRate(18, 0.9)
    clearPlaybackRate(17)
    expect(readPlaybackRate(17)).toBe(1)
    expect(readPlaybackRate(18)).toBe(0.9)
  })

  it('exposes the actual clip duration at the end when the catalog has no duration', async () => {
    const rootElement = document.createElement('div')
    const root = createRoot(rootElement)
    roots.push(root)
    const ref = createRef<VideoPlayerHandle>()
    const ended = vi.fn(() => ref.current?.getDuration())
    await act(async () => root.render(<VideoPlayer ref={ref} title="Clip" fetchStreamUrl={async () => '/short.mp4'} onSaveProgress={vi.fn()} onEnded={ended} />))
    const video = rootElement.querySelector('video')!
    Object.defineProperty(video, 'duration', { value: 3 })
    act(() => video.dispatchEvent(new Event('ended')))
    expect(ended).toHaveReturnedWith(3)
  })

  it('ending after a seek saves observed credit only', async () => {
    const container = document.createElement('div')
    const root = createRoot(container)
    roots.push(root)
    const save = vi.fn()
    await act(async () => root.render(<VideoPlayer title="Synthetic" fetchStreamUrl={async () => '/synthetic.mp4'} onSaveProgress={save} />))
    const video = container.querySelector('video')!
    Object.defineProperty(video, 'duration', { configurable: true, value: 100 })
    Object.defineProperty(video, 'currentTime', { configurable: true, value: 100 })
    act(() => video.dispatchEvent(new Event('ended')))
    expect(save).toHaveBeenLastCalledWith({last_position_seconds:100,total_watched_seconds:0,duration_seconds:100},true)
  })

  it('does not save when the parent passes a new save callback', async () => {
    const container = document.createElement('div')
    const root = createRoot(container)
    roots.push(root)
    const first = vi.fn()
    const second = vi.fn()
    const fetchStreamUrl = async () => '/synthetic.mp4'
    await act(async () => root.render(<VideoPlayer title="Synthetic" fetchStreamUrl={fetchStreamUrl} onSaveProgress={first} />))
    const video = container.querySelector('video')!
    Object.defineProperty(video, 'duration', { configurable: true, value: 100 })
    Object.defineProperty(video, 'currentTime', { configurable: true, value: 40 })
    // A completed save reloads the lesson, which re-renders with a new callback.
    await act(async () => root.render(<VideoPlayer title="Synthetic" fetchStreamUrl={fetchStreamUrl} onSaveProgress={second} />))
    await act(async () => root.render(<VideoPlayer title="Synthetic" fetchStreamUrl={fetchStreamUrl} onSaveProgress={vi.fn()} />))
    expect(first).not.toHaveBeenCalled()
    expect(second).not.toHaveBeenCalled()
  })

  it('autosaves through the latest save callback on the original schedule', async () => {
    vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval'] })
    try {
      const container = document.createElement('div')
      const root = createRoot(container)
      roots.push(root)
      const first = vi.fn()
      const second = vi.fn()
      const fetchStreamUrl = async () => '/synthetic.mp4'
      await act(async () => root.render(<VideoPlayer title="Synthetic" fetchStreamUrl={fetchStreamUrl} onSaveProgress={first} />))
      const video = container.querySelector('video')!
      Object.defineProperty(video, 'duration', { configurable: true, value: 100 })
      Object.defineProperty(video, 'currentTime', { configurable: true, value: 40 })
      act(() => video.dispatchEvent(new Event('play')))
      act(() => vi.advanceTimersByTime(5000))
      await act(async () => root.render(<VideoPlayer title="Synthetic" fetchStreamUrl={fetchStreamUrl} onSaveProgress={second} />))
      act(() => vi.advanceTimersByTime(5000))
      expect(first).not.toHaveBeenCalled()
      expect(second).toHaveBeenCalledOnce()
      expect(second).toHaveBeenLastCalledWith({ last_position_seconds: 40, total_watched_seconds: 0, duration_seconds: 100 }, false)
    } finally {
      vi.useRealTimers()
    }
  })

  it('switches streams at the current position and retains cumulative watched time', async () => {
    const container = document.createElement('div')
    const root = createRoot(container)
    roots.push(root)
    const ref = createRef<VideoPlayerHandle>()
    const save = vi.fn()
    const play = vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue()
    const first = vi.fn(async () => '/studio.mp4')
    const second = vi.fn(async () => '/desktop.mp4')
    await act(async () => root.render(<VideoPlayer ref={ref} title="Versions" initialTotalWatched={35} fetchStreamUrl={first} onSaveProgress={save} />))
    const video = container.querySelector('video')!
    Object.defineProperty(video, 'duration', { configurable: true, value: 120 })
    Object.defineProperty(video, 'paused', { configurable: true, value: false })
    act(() => video.dispatchEvent(new Event('loadedmetadata')))
    video.currentTime = 42
    act(() => (container.querySelector('button[aria-label="Mute"]') as HTMLButtonElement).click())
    expect(video.muted).toBe(true)
    vi.spyOn(video, 'pause').mockImplementation(() => undefined)
    act(() => ref.current?.prepareSourceChange())
    video.currentTime = 0
    act(() => ref.current?.prepareSourceChange())
    await act(async () => root.render(<VideoPlayer ref={ref} title="Versions" initialTotalWatched={0} fetchStreamUrl={second} onSaveProgress={save} />))
    const replacement = container.querySelector('video')!
    Object.defineProperty(replacement, 'duration', { configurable: true, value: 120 })
    replacement.currentTime = 0
    act(() => replacement.dispatchEvent(new Event('loadedmetadata')))
    expect(replacement.currentTime).toBe(42)
    expect(replacement.muted).toBe(true)
    expect(play).toHaveBeenCalledOnce()
    expect(replacement.getAttribute('src')).toBe('/desktop.mp4')
    act(() => replacement.dispatchEvent(new Event('pause')))
    expect(save).toHaveBeenLastCalledWith({ last_position_seconds: 42, total_watched_seconds: 35, duration_seconds: 120 }, false)
  })

  it('recovers from a rejected stream request without leaving the loading state stuck', async () => {
    const container = document.createElement('div')
    const root = createRoot(container)
    roots.push(root)
    const save = vi.fn()
    await act(async () => root.render(<VideoPlayer title="Versions" fetchStreamUrl={async () => { throw new Error('offline') }} onSaveProgress={save} />))
    expect(container.textContent).toContain('Failed to load video')
    await act(async () => root.render(<VideoPlayer title="Versions" fetchStreamUrl={async () => '/recovered.mp4'} onSaveProgress={save} />))
    const video = container.querySelector('video')!
    Object.defineProperty(video, 'duration', { configurable: true, value: 120 })
    act(() => video.dispatchEvent(new Event('loadedmetadata')))
    act(() => video.dispatchEvent(new Event('pause')))
    expect(save).toHaveBeenLastCalledWith({ last_position_seconds: 0, total_watched_seconds: 0, duration_seconds: 120 }, false)
  })

  it('applies a section jump requested before the stream metadata is ready', async () => {
    let resolveStream!: (value: string) => void
    const stream = new Promise<string>((resolve) => { resolveStream = resolve })
    const fetchStreamUrl = vi.fn(() => stream)
    const ref = createRef<VideoPlayerHandle>()
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    roots.push(root)

    await act(async () => {
      root.render(<VideoPlayer ref={ref} title="Class recording" fetchStreamUrl={fetchStreamUrl} onSaveProgress={vi.fn()} />)
    })
    act(() => ref.current?.seekTo(75, true))
    await act(async () => resolveStream('https://example.com/class.mp4'))

    const video = container.querySelector('video') as HTMLVideoElement
    Object.defineProperty(video, 'duration', { configurable: true, value: 180 })
    Object.defineProperty(video, 'readyState', { configurable: true, value: HTMLMediaElement.HAVE_METADATA })
    const play = vi.spyOn(video, 'play').mockResolvedValue()
    act(() => video.dispatchEvent(new Event('loadedmetadata')))

    expect(video.currentTime).toBe(75)
    expect(play).toHaveBeenCalledOnce()
    container.remove()
  })

  it('restores initialPosition on load and reports playback state for section highlighting', async () => {
    const container = document.createElement('div')
    const root = createRoot(container)
    roots.push(root)
    const onState = vi.fn()
    const onUserSeek = vi.fn()
    await act(async () => root.render(
      <VideoPlayer
        title="Resumed"
        initialPosition={68}
        fetchStreamUrl={async () => '/synthetic.mp4'}
        onSaveProgress={vi.fn()}
        onPlaybackStateChange={onState}
        onUserSeek={onUserSeek}
      />,
    ))
    const video = container.querySelector('video') as HTMLVideoElement
    Object.defineProperty(video, 'duration', { configurable: true, value: 240 })
    let paused = true
    Object.defineProperty(video, 'paused', { configurable: true, get: () => paused })
    act(() => video.dispatchEvent(new Event('loadedmetadata')))
    expect(video.currentTime).toBe(68)
    expect(onState).toHaveBeenLastCalledWith({ currentTime: 68, playing: false })

    paused = false
    act(() => video.dispatchEvent(new Event('play')))
    expect(onState).toHaveBeenLastCalledWith({ currentTime: 68, playing: true })

    video.currentTime = 72
    act(() => video.dispatchEvent(new Event('timeupdate')))
    expect(onState).toHaveBeenLastCalledWith({ currentTime: 72, playing: true })

    const slider = container.querySelector('input[type="range"]') as HTMLInputElement
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(slider, '130')
    act(() => slider.dispatchEvent(new Event('input', { bubbles: true })))
    act(() => slider.dispatchEvent(new Event('change', { bubbles: true })))
    expect(onUserSeek).toHaveBeenCalledWith(130)

    paused = true
    act(() => video.dispatchEvent(new Event('pause')))
    expect(onState).toHaveBeenLastCalledWith({ currentTime: 130, playing: false })
  })

  it.each([[1, 6], [1.5, 7]])('credits a paused timeupdate before the pause event at %sx and %ss', async (rate, pauseAt) => {
    const container = document.createElement('div')
    const root = createRoot(container)
    roots.push(root)
    const finished: string[] = []
    const coverage = new SectionCoverage([{ label: 'Overview', start_seconds: 0, end_seconds: 8, required: true }])
    const stop = vi.fn()
    await act(async () => root.render(<VideoPlayer title="Lesson" stopAtSeconds={8} fetchStreamUrl={async () => '/synthetic.mp4'}
      onSaveProgress={vi.fn()} onStopAtReached={stop}
      onPlaybackSample={(from, to, watched) => finished.push(...coverage.observe(from, to, watched))} />))
    const video = container.querySelector('video')!
    Object.defineProperty(video, 'duration', { configurable: true, value: 100 })
    let paused = true
    Object.defineProperty(video, 'paused', { configurable: true, get: () => paused })
    vi.spyOn(video, 'pause').mockImplementation(() => { paused = true })
    const clock = vi.spyOn(performance, 'now')
    let now = 10_000
    clock.mockImplementation(() => now)
    const tick = (position: number, from: number) => {
      now += (position - from) / rate * 1000
      video.currentTime = position
      video.dispatchEvent(new Event('timeupdate'))
    }
    act(() => {
      video.dispatchEvent(new Event('loadedmetadata'))
      video.playbackRate = rate
      paused = false
      video.dispatchEvent(new Event('play'))
      for (let second = 1; second < pauseAt; second++) tick(second, second - 1)
      paused = true
      tick(pauseAt, pauseAt - 1)
      video.dispatchEvent(new Event('pause'))
    })
    expect(finished).toEqual([])
    act(() => {
      now += 30_000
      paused = false
      video.dispatchEvent(new Event('play'))
      for (let second = pauseAt + 1; second <= 8; second++) tick(second, second - 1)
    })
    expect(finished).toEqual(['0:8'])
    expect(stop).toHaveBeenCalledExactlyOnceWith({ last_position_seconds: 8, total_watched_seconds: 8, duration_seconds: 100 })
  })
})

describe('VideoPlayer full screen', () => {
  const roots: ReturnType<typeof createRoot>[] = []

  afterEach(() => {
    roots.splice(0).forEach((root) => act(() => root.unmount()))
    vi.restoreAllMocks()
  })

  async function renderPlayer() {
    const container = document.createElement('div')
    const root = createRoot(container)
    roots.push(root)
    await act(async () => root.render(<VideoPlayer title="Versions" fetchStreamUrl={async () => '/studio.mp4'} onSaveProgress={vi.fn()} />))
    const video = container.querySelector('video')!
    const frame = container.firstElementChild as HTMLDivElement
    const button = container.querySelector('button[aria-label="Full screen"]') as HTMLButtonElement
    return { video, frame, button }
  }

  it('uses the native video player where only the video can go full screen (iPhone Safari)', async () => {
    const { video, frame, button } = await renderPlayer()
    expect('requestFullscreen' in frame).toBe(false)
    const enter = vi.fn()
    Object.defineProperty(video, 'webkitEnterFullscreen', { configurable: true, value: enter })
    act(() => button.click())
    expect(enter).toHaveBeenCalledOnce()
  })

  it('puts the whole player in full screen where the element API exists, and exits from it', async () => {
    const { video, frame, button } = await renderPlayer()
    const request = vi.fn().mockResolvedValue(undefined)
    const enter = vi.fn()
    Object.defineProperty(frame, 'requestFullscreen', { configurable: true, value: request })
    Object.defineProperty(video, 'webkitEnterFullscreen', { configurable: true, value: enter })
    act(() => button.click())
    expect(request).toHaveBeenCalledOnce()
    expect(enter).not.toHaveBeenCalled()

    const exit = vi.fn().mockResolvedValue(undefined)
    Object.defineProperty(document, 'fullscreenElement', { configurable: true, value: frame })
    Object.defineProperty(document, 'exitFullscreen', { configurable: true, value: exit })
    try {
      act(() => button.click())
      expect(exit).toHaveBeenCalledOnce()
      expect(request).toHaveBeenCalledOnce()
    } finally {
      Reflect.deleteProperty(document, 'fullscreenElement')
      Reflect.deleteProperty(document, 'exitFullscreen')
    }
  })

  it('falls back to the native video player when the element request is refused', async () => {
    const { video, frame, button } = await renderPlayer()
    const request = vi.fn().mockRejectedValue(new TypeError('not allowed'))
    Object.defineProperty(frame, 'requestFullscreen', { configurable: true, value: request })
    const enter = vi.fn()
    Object.defineProperty(video, 'webkitEnterFullscreen', { configurable: true, value: enter })
    await act(async () => button.click())
    expect(request).toHaveBeenCalledOnce()
    expect(enter).toHaveBeenCalledOnce()
  })

  it('keeps the mute button in step with the native player', async () => {
    const { video, frame } = await renderPlayer()
    video.muted = true
    act(() => video.dispatchEvent(new Event('volumechange')))
    expect(frame.querySelector('button[aria-label="Unmute"]')).not.toBeNull()
  })
})
