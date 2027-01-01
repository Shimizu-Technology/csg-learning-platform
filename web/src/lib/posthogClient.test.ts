// @vitest-environment jsdom
// @vitest-environment-options {"url":"https://learn.codeschoolofguam.com/"}
import { afterEach, describe, expect, it, vi } from 'vitest'

afterEach(() => {
  vi.unstubAllEnvs()
  vi.resetModules()
})

describe('lazy PostHog client', () => {
  it('never loads analytics when no key is configured', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', '')
    const module = await import('./posthogClient')
    const importer = vi.fn()
    module.__testing.reset(importer)
    expect(module.isPostHogEnabled).toBe(false)
    expect(module.withPostHog(() => {})).toBe(false)
    expect(await module.loadPostHog()).toBeNull()
    expect(importer).not.toHaveBeenCalled()
  })

  it('queues calls until the browser is idle, then loads once and replays them', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    const idle: Array<() => void> = []
    vi.stubGlobal('requestIdleCallback', (cb: () => void) => { idle.push(cb); return 1 })
    const module = await import('./posthogClient')
    const fake = { init: vi.fn(), capture: vi.fn(), reset: vi.fn(), startSessionRecording: vi.fn(), opt_out_capturing: vi.fn() }
    const importer = vi.fn(async () => ({ default: fake as never }))
    module.__testing.reset(importer)
    module.setPostHogIdentity({ kind: 'anonymous' })

    expect(module.withPostHog((ph) => ph.capture('$pageview'))).toBe(true)
    module.withPostHog((ph) => ph.capture('second'))
    expect(importer).not.toHaveBeenCalled()
    expect(module.__testing.queued()).toBe(2)

    idle.forEach((cb) => cb())
    await module.loadPostHog()
    expect(importer).toHaveBeenCalledTimes(1)
    expect(fake.init).toHaveBeenCalledWith(
      'phc_test',
      expect.objectContaining({
        autocapture: false,
        disable_session_recording: true,
        session_recording: { maskAllInputs: true, maskTextSelector: '*' },
      }),
    )
    expect(fake.capture.mock.calls.map((call) => call[0])).toEqual(['$pageview', 'second'])
    expect(module.isPostHogLoaded()).toBe(true)

    module.withPostHog((ph) => ph.capture('third'))
    expect(fake.capture).toHaveBeenCalledTimes(3)
    vi.unstubAllGlobals()
  })

  function fakePostHog(order: string[]) {
    return {
      init: vi.fn(() => order.push('init')),
      identify: vi.fn((id: string) => order.push(`identify:${id}`)),
      reset: vi.fn(() => order.push('reset')),
      startSessionRecording: vi.fn(() => order.push('startSessionRecording')),
      capture: vi.fn((event: string) => order.push(`capture:${event}`)),
      stopSessionRecording: vi.fn(() => order.push('stop')),
      set_config: vi.fn(),
      opt_out_capturing: vi.fn(),
    }
  }

  it('identifies the signed-in user before flushing a pageview queued earlier (no leak to a persisted identity)', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    vi.stubEnv('DEV', false)
    vi.stubGlobal('requestIdleCallback', () => 1)
    const module = await import('./posthogClient')
    const order: string[] = []
    module.__testing.reset(vi.fn(async () => ({ default: fakePostHog(order) as never })))

    module.setPostHogIdentity({ kind: 'user', id: '42', properties: { role: 'student' } })
    module.withPostHog((ph) => ph.capture('$pageview'))
    await module.loadPostHog()
    expect(order).toEqual(['init', 'identify:42', 'startSessionRecording', 'capture:$pageview'])
    vi.unstubAllGlobals()
  })

  it('resets a persisted identity for a signed-out visitor before flushing, and only once', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    vi.stubEnv('DEV', false)
    vi.stubGlobal('requestIdleCallback', () => 1)
    const module = await import('./posthogClient')
    const order: string[] = []
    module.__testing.reset(vi.fn(async () => ({ default: fakePostHog(order) as never })))

    module.setPostHogIdentity({ kind: 'anonymous' })
    module.withPostHog((ph) => ph.capture('$pageview'))
    await module.loadPostHog()
    module.setPostHogIdentity({ kind: 'anonymous' })
    expect(order).toEqual(['init', 'reset', 'startSessionRecording', 'capture:$pageview'])

    module.setPostHogIdentity({ kind: 'user', id: '7', properties: { role: 'student' } })
    expect(order.at(-1)).toBe('identify:7')
    expect(order.filter((item) => item === 'startSessionRecording')).toHaveLength(1)
    vi.unstubAllGlobals()
  })

  it('never imports for unresolved sessions and discards queued work during import', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    vi.stubGlobal('requestIdleCallback', () => 1)
    const module = await import('./posthogClient')
    const fake = fakePostHog([])
    const importer = vi.fn(async () => ({ default: fake as never }))
    module.__testing.reset(importer)
    const task = vi.fn()
    expect(module.withPostHog(task)).toBe(false)
    expect(await module.loadPostHog()).toBeNull()
    expect(importer).not.toHaveBeenCalled()

    module.setPostHogIdentity({ kind: 'anonymous' })
    module.withPostHog(task)
    const loading = module.loadPostHog()
    module.setPostHogIdentity(null)
    expect(await loading).toBeNull()
    expect(fake.init).not.toHaveBeenCalled()
    expect(module.__testing.queued()).toBe(0)
    module.setPostHogIdentity({ kind: 'user', id: '42', properties: {} })
    await module.loadPostHog()
    expect(fake.identify).toHaveBeenCalledOnce()
    expect(task).not.toHaveBeenCalled()
    vi.unstubAllGlobals()
  })

  it('allows only the root exception during teardown and never starts replay for it', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    vi.stubEnv('DEV', false)
    const module = await import('./posthogClient')
    const fake = fakePostHog([])
    module.__testing.reset(async () => ({ default: fake as never }))
    module.setPostHogIdentity({ kind: 'user', id: '41', properties: {} })
    module.releasePostHogViewer()
    const report = vi.fn()
    expect(module.reportDepartingViewerError(report)).toBe(true)
    expect(module.reportDepartingViewerError(report)).toBe(false)
    expect(module.withPostHog(report)).toBe(false)
    await module.loadPostHog()
    expect(report).toHaveBeenCalledOnce()
    expect(fake.startSessionRecording).not.toHaveBeenCalled()
    expect(fake.reset).toHaveBeenCalledOnce()
  })

  it('cancels a pending root report when authorization changes during import', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    const module = await import('./posthogClient')
    const fake = fakePostHog([])
    module.__testing.reset(async () => ({ default: fake as never }))
    module.setPostHogIdentity({ kind: 'user', id: '41', properties: {} })
    module.releasePostHogViewer()
    const report = vi.fn()
    module.reportDepartingViewerError(report)
    const loading = module.loadPostHog()
    module.setPostHogIdentity(null)
    expect(await loading).toBeNull()
    expect(report).not.toHaveBeenCalled()
    expect(fake.init).not.toHaveBeenCalled()
  })

  it('stops replay, clears identity and blocks direct and SDK events until CSG resumes', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    vi.stubEnv('DEV', false)
    const module = await import('./posthogClient')
    const order: string[] = []
    const fake = fakePostHog(order)
    module.__testing.reset(async () => ({ default: fake as never }))
    const user = { kind: 'user' as const, id: '42', properties: { role: 'student' } }
    module.setPostHogIdentity(user)
    await module.loadPostHog()
    const options = (fake.init.mock.calls[0] as unknown[])[1] as { before_send: (event: unknown) => unknown }
    module.setPostHogIdentity(null)
    expect(module.withPostHog(ph => ph.capture('blocked'))).toBe(false)
    expect(options.before_send({ event: '$exception' })).toBeNull()
    expect(await module.loadPostHog()).toBeNull()
    module.setPostHogIdentity(user)
    module.withPostHog(ph => ph.capture('allowed'))
    expect(order).toEqual(['init', 'identify:42', 'startSessionRecording', 'stop', 'reset',
      'identify:42', 'startSessionRecording', 'capture:allowed'])
  })

  it('blocks a remembered CSG identity and replay while signing in for another school', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    vi.stubEnv('DEV', false)
    const module = await import('./posthogClient')
    const order: string[] = []
    const fake = fakePostHog(order)
    module.__testing.reset(async () => ({ default: fake as never }))
    module.setPostHogIdentity({ kind: 'anonymous' })
    await module.loadPostHog()
    module.setPostHogDestinationAllowed(false)
    module.setPostHogIdentity({ kind: 'user', id: '42', properties: {} })
    expect(module.withPostHog(ph => ph.capture('blocked'))).toBe(false)
    expect(order).toEqual(['init', 'reset', 'startSessionRecording', 'stop', 'reset'])
    module.setPostHogIdentity(null)
    module.setPostHogDestinationAllowed(true)
    expect(fake.identify).not.toHaveBeenCalled()
    expect(fake.startSessionRecording).toHaveBeenCalledOnce()
  })

  it('rejects SDK and direct events after the live anonymous destination becomes excluded', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    vi.stubEnv('DEV', false)
    const module = await import('./posthogClient')
    const fake = fakePostHog([])
    module.__testing.reset(async () => ({ default: fake as never }))
    module.setPostHogIdentity({ kind: 'anonymous' })
    await module.loadPostHog()
    const options = (fake.init.mock.calls[0] as unknown[])[1] as { before_send: (event: unknown) => unknown }
    expect(fake.startSessionRecording).toHaveBeenCalledOnce()
    try {
      window.history.pushState(null, '', '/sign-in?school_slug=actualize')
      expect(options.before_send({ event: '$exception' })).toBeNull()
      expect(module.withPostHog(() => {})).toBe(false)
      expect(fake.stopSessionRecording).toHaveBeenCalledOnce()
    } finally {
      window.history.replaceState(null, '', '/')
    }
  })

  it('bounds the queue while analytics is still loading', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    vi.stubGlobal('requestIdleCallback', () => 1)
    const module = await import('./posthogClient')
    module.__testing.reset(vi.fn())
    module.setPostHogIdentity({ kind: 'anonymous' })
    for (let i = 0; i < module.MAX_QUEUED_ANALYTICS_CALLS + 10; i += 1) module.withPostHog(() => {})
    expect(module.__testing.queued()).toBe(module.MAX_QUEUED_ANALYTICS_CALLS)
    vi.unstubAllGlobals()
  })

  it('drops queued calls and allows a retry when the bundle is blocked', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    vi.stubGlobal('requestIdleCallback', () => 1)
    const module = await import('./posthogClient')
    module.__testing.reset(vi.fn(async () => { throw new Error('blocked') }))
    module.setPostHogIdentity({ kind: 'anonymous' })
    module.withPostHog(() => {})
    expect(await module.loadPostHog()).toBeNull()
    expect(module.__testing.queued()).toBe(0)
    vi.unstubAllGlobals()
  })
})

describe('hand-off cleaner (before_send)', () => {
  const CANARY = 'CANARY7f3a'

  it('removes anything that names a Get a hint hand-off from every event before it is sent', async () => {
    const { withoutHintHandoff } = await import('./posthogClient')
    const event = {
      event: '$exception',
      properties: {
        $current_url: `https://learn.example/lessons/42?cohort_id=2#handoff=${CANARY}`,
        $referrer: `https://learn.example/hint-handoff?lesson=42&block=8#HANDOFF=${CANARY}`,
        $pathname: '/lessons/42',
        note: `copied handoff=${CANARY}`,
        $exception_list: [{ value: `bad #handoff=${CANARY}`, stacktrace: { frames: [{ filename: `https://learn.example/x#a&handoff=${CANARY}` }] } }],
        count: 3,
        empty: null,
      },
      $set: { $current_url: `https://learn.example/#handoff=${CANARY}` },
    }
    const cleaned = withoutHintHandoff(event)
    expect(JSON.stringify(cleaned)).not.toContain(CANARY)
    expect(cleaned.properties.$current_url).toBe('https://learn.example/lessons/42?cohort_id=2')
    expect(cleaned.properties.$referrer).toBe('https://learn.example/hint-handoff?lesson=42&block=8')
    expect(cleaned.properties).not.toHaveProperty('note')
    expect(cleaned.properties.$exception_list[0].value).toBe('bad ')
    expect(cleaned.properties.$pathname).toBe('/lessons/42')
    expect(cleaned.properties.count).toBe(3)
    expect(cleaned.properties.empty).toBeNull()
    expect(cleaned.$set.$current_url).toBe('https://learn.example/')
  })

  it('leaves the event timestamp and other non-plain values as they are', async () => {
    const { withoutHintHandoff } = await import('./posthogClient')
    const timestamp = new Date('2026-12-08T00:00:00Z')
    const event = {
      event: '$pageview',
      timestamp,
      properties: { $current_url: `https://learn.example/lessons/42#handoff=${CANARY}`, nested: { deeper: { note: `see #handoff=${CANARY}` } } },
    }
    const cleaned = withoutHintHandoff(event)
    expect(cleaned.timestamp).toBe(timestamp)
    expect(JSON.stringify(cleaned)).toContain('"timestamp":"2026-12-08T00:00:00.000Z"')
    expect(JSON.stringify(cleaned)).not.toContain(CANARY)
    expect(cleaned.properties.$current_url).toBe('https://learn.example/lessons/42')
    expect(cleaned.properties.nested.deeper.note).toBe('see ')
  })

  it('is installed as before_send when PostHog loads', async () => {
    vi.stubEnv('VITE_PUBLIC_POSTHOG_KEY', 'phc_test')
    const module = await import('./posthogClient')
    const fake = { init: vi.fn(), capture: vi.fn(), reset: vi.fn(), startSessionRecording: vi.fn(), opt_out_capturing: vi.fn() }
    module.__testing.reset(async () => ({ default: fake as never }))
    module.setPostHogIdentity({ kind: 'anonymous' })
    await module.loadPostHog()
    const options = (fake.init.mock.calls[0] as unknown[])[1] as { before_send: (event: unknown) => { properties: Record<string, string> } | null }
    const beforeSend = options.before_send
    expect(beforeSend({ event: '$pageview', properties: { $current_url: `https://learn.example/lessons/42#handoff=${CANARY}` } })?.properties.$current_url).toBe('https://learn.example/lessons/42')
    expect(beforeSend(null)).toBeNull()
  })
})
