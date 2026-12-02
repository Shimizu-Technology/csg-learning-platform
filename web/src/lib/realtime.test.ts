// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api } from './api'
import { clearMaintenanceState, resetMaintenanceStateForTests, setMaintenanceState } from './maintenance'
import { isMessageTypingEvent, resetRealtimeConnection, subscribeToStaffPresence, subscribeToUserMessages } from './realtime'

class FakeWebSocket {
  static readonly OPEN = 1
  static instances: FakeWebSocket[] = []

  readyState = FakeWebSocket.OPEN
  sent: string[] = []
  listeners = new Map<string, Array<(event: MessageEvent) => void>>()
  url: string

  constructor(url: string) {
    this.url = url
    FakeWebSocket.instances.push(this)
  }

  addEventListener(type: string, callback: (event: MessageEvent) => void) {
    this.listeners.set(type, [...(this.listeners.get(type) || []), callback])
  }

  send(value: string) {
    this.sent.push(value)
  }

  frame(payload: object) {
    this.emit('message', { data: JSON.stringify(payload) } as MessageEvent)
  }

  close() {
    this.readyState = 3
  }

  emit(type: string, event = {} as MessageEvent) {
    this.listeners.get(type)?.forEach((callback) => callback(event))
  }
}

const userIdentifier = JSON.stringify({ channel: 'UserMessagesChannel' })
const presenceIdentifier = JSON.stringify({ channel: 'PresenceChannel' })
const tokenResponse = (token: string) => ({ data: { token, expires_in: 90 }, error: null })

beforeEach(() => {
  vi.spyOn(api, 'createCableToken').mockResolvedValue(tokenResponse('test-token'))
  vi.stubGlobal('WebSocket', FakeWebSocket)
})

afterEach(() => {
  resetRealtimeConnection()
  resetMaintenanceStateForTests()
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  FakeWebSocket.instances = []
})

describe('message realtime subscription', () => {
  it('performs a typing action over the subscribed Action Cable socket', async () => {

    const subscription = await subscribeToUserMessages(() => undefined)
    const socket = FakeWebSocket.instances[0]
    socket.frame({ type: 'welcome' })

    socket.frame({ type: 'confirm_subscription', identifier: userIdentifier })
    expect(subscription.perform('typing', { target_type: 'channel', target_id: 4, active: true })).toBe(true)
    expect(socket.sent.map((value) => JSON.parse(value))).toEqual([
      { command: 'subscribe', identifier: JSON.stringify({ channel: 'UserMessagesChannel' }) },
      {
        command: 'message',
        identifier: JSON.stringify({ channel: 'UserMessagesChannel' }),
        data: JSON.stringify({ action: 'typing', target_type: 'channel', target_id: 4, active: true }),
      },
    ])

    subscription()
    expect(subscription.perform('typing', { target_type: 'channel', target_id: 4, active: false })).toBe(false)
  })

  it('accepts only complete typing payloads', () => {
    expect(isMessageTypingEvent({
      event: 'typing', channel_id: 4, direct_conversation_id: null, thread_root_id: null, active: true,
      user: { id: 2, full_name: 'Ada', avatar_url: null },
    })).toBe(true)
    expect(isMessageTypingEvent({ event: 'typing', active: true, user: { id: 2 } })).toBe(false)
    expect(isMessageTypingEvent({
      event: 'typing', channel_id: 4, direct_conversation_id: null, thread_root_id: null, active: true,
      user: { id: 2, full_name: 'Ada' },
    })).toBe(false)
    expect(isMessageTypingEvent({
      event: 'typing', channel_id: 4, direct_conversation_id: null, thread_root_id: null, active: true,
      user: { id: 2, full_name: 'Ada', avatar_url: 4 },
    })).toBe(false)
    expect(isMessageTypingEvent({ event: 'created' })).toBe(false)
  })
})

describe('staff presence subscription', () => {
  it('keeps the PresenceChannel identifier and passes the unchanged payload through', async () => {
    const received: unknown[] = []

    await subscribeToStaffPresence((event) => received.push(event))
    const socket = FakeWebSocket.instances[0]
    socket.frame({ type: 'welcome' })
    const identifier = JSON.stringify({ channel: 'PresenceChannel' })
    expect(socket.sent.map((value) => JSON.parse(value))).toEqual([{ command: 'subscribe', identifier }])

    const event = { event: 'presence.updated', user_id: 5, last_seen_at: '2026-11-15T09:30:00.000Z' }
    socket.emit('message', { data: JSON.stringify({ identifier, message: event }) } as MessageEvent)
    socket.emit('message', { data: JSON.stringify({ identifier, message: { event: 'presence.updated', user_id: 'x' } }) } as MessageEvent)

    expect(received).toEqual([event])
  })
})

describe('shared Action Cable connection', () => {
  it('shares one server subscription and keeps it until the last listener leaves', async () => {
    const firstMessage = vi.fn()
    const secondMessage = vi.fn()
    const firstStatus = vi.fn()
    const secondStatus = vi.fn()
    const [first, second] = await Promise.all([
      subscribeToUserMessages(firstMessage, firstStatus),
      subscribeToUserMessages(secondMessage, secondStatus),
    ])
    expect(api.createCableToken).toHaveBeenCalledTimes(1)
    expect(FakeWebSocket.instances).toHaveLength(1)
    const [socket] = FakeWebSocket.instances
    socket.frame({ type: 'welcome' })
    expect(socket.sent.map((value) => JSON.parse(value))).toEqual([{ command: 'subscribe', identifier: userIdentifier }])

    socket.frame({ type: 'confirm_subscription', identifier: userIdentifier })
    expect(firstStatus).toHaveBeenCalledWith('connected')
    expect(secondStatus).toHaveBeenCalledWith('connected')
    const laterStatus = vi.fn()
    const later = await subscribeToUserMessages(vi.fn(), laterStatus)
    expect(laterStatus).toHaveBeenCalledWith('connected')
    later()

    socket.frame({ identifier: userIdentifier, message: { event: 'created' } })
    expect(firstMessage).toHaveBeenCalledWith({ event: 'created' })
    expect(secondMessage).toHaveBeenCalledWith({ event: 'created' })
    first()
    first()
    expect(socket.sent).toHaveLength(1)
    socket.frame({ identifier: userIdentifier, message: { event: 'updated' } })
    expect(firstMessage).toHaveBeenCalledTimes(1)
    expect(secondMessage).toHaveBeenLastCalledWith({ event: 'updated' })

    second()
    expect(JSON.parse(socket.sent[1])).toEqual({ command: 'unsubscribe', identifier: userIdentifier })
    expect(socket.readyState).toBe(3)
  })

  it('multiplexes different identifiers and routes each event to its listeners', async () => {
    const onUserMessage = vi.fn()
    const onPresence = vi.fn()
    const user = await subscribeToUserMessages(onUserMessage)
    const [socket] = FakeWebSocket.instances
    socket.frame({ type: 'welcome' })
    const presence = await subscribeToStaffPresence(onPresence)
    expect(FakeWebSocket.instances).toHaveLength(1)
    expect(socket.sent.map((value) => JSON.parse(value))).toEqual([
      { command: 'subscribe', identifier: userIdentifier },
      { command: 'subscribe', identifier: presenceIdentifier },
    ])
    const message = { event: 'presence.updated', user_id: 5, last_seen_at: '2026-11-15T09:30:00.000Z' }
    socket.frame({ identifier: presenceIdentifier, message })
    expect(onPresence).toHaveBeenCalledWith(message)
    expect(onUserMessage).not.toHaveBeenCalled()
    user()
    expect(socket.readyState).toBe(FakeWebSocket.OPEN)
    presence()
    expect(socket.readyState).toBe(3)
  })

  it('gets a fresh token and restores every active identifier after a reconnectable disconnect', async () => {
    vi.useFakeTimers()
    vi.mocked(api.createCableToken)
      .mockResolvedValueOnce(tokenResponse('first-token'))
      .mockResolvedValueOnce(tokenResponse('second-token'))
    const statuses = [vi.fn(), vi.fn(), vi.fn()]
    await subscribeToUserMessages(vi.fn(), statuses[0])
    await subscribeToUserMessages(vi.fn(), statuses[1])
    await subscribeToStaffPresence(vi.fn(), statuses[2])

    const [first] = FakeWebSocket.instances
    const confirm = (socket: FakeWebSocket) => {
      socket.frame({ type: 'welcome' })
      for (const identifier of [userIdentifier, presenceIdentifier]) {
        socket.frame({ type: 'confirm_subscription', identifier })
      }
    }
    confirm(first)
    first.frame({ type: 'disconnect', reason: 'remote', reconnect: true })
    first.emit('close')
    expect(FakeWebSocket.instances).toHaveLength(1)

    await vi.advanceTimersByTimeAsync(1000)
    expect(api.createCableToken).toHaveBeenCalledTimes(2)
    expect(FakeWebSocket.instances).toHaveLength(2)
    const second = FakeWebSocket.instances[1]
    expect(second.url).toContain('token=second-token')
    confirm(second)
    expect(second.sent.map((value) => JSON.parse(value))).toEqual([
      { command: 'subscribe', identifier: userIdentifier },
      { command: 'subscribe', identifier: presenceIdentifier },
    ])
    for (const status of statuses) expect(status.mock.calls).toEqual([['connected'], ['disconnected'], ['connected']])
  })

  it('honors a terminal disconnect even if other listeners join', async () => {
    vi.useFakeTimers()
    const status = vi.fn()
    await subscribeToUserMessages(vi.fn(), status)
    const [socket] = FakeWebSocket.instances
    socket.frame({ type: 'disconnect', reason: 'unauthorized', reconnect: false })
    socket.emit('close')
    expect(socket.readyState).toBe(3)
    expect(status).toHaveBeenCalledWith('disconnected')
    await subscribeToStaffPresence(vi.fn())
    await vi.advanceTimersByTimeAsync(30_000)
    expect(api.createCableToken).toHaveBeenCalledTimes(1)
  })

  it.each(['welcome', 'ping'])('reconnects on a missing %s', async (missing) => {
    vi.useFakeTimers()
    await subscribeToUserMessages(vi.fn())
    const [socket] = FakeWebSocket.instances
    if (missing === 'ping') {
      socket.frame({ type: 'welcome' })
      await vi.advanceTimersByTimeAsync(8000)
      socket.frame({ type: 'ping' })
      await vi.advanceTimersByTimeAsync(8000)
      expect(socket.readyState).toBe(FakeWebSocket.OPEN)
      await vi.advanceTimersByTimeAsync(2000)
    } else {
      await vi.advanceTimersByTimeAsync(10_000)
    }
    expect(socket.readyState).toBe(3)
    await vi.advanceTimersByTimeAsync(1000)
    expect(FakeWebSocket.instances).toHaveLength(2)
  })

  it('discards an in-flight token and old listeners when the session resets', async () => {
    let resolveToken!: (result: ReturnType<typeof tokenResponse>) => void
    vi.mocked(api.createCableToken).mockReturnValueOnce(new Promise((resolve) => { resolveToken = resolve }))
    const old = await subscribeToUserMessages(vi.fn())
    resetRealtimeConnection()
    const current = await subscribeToUserMessages(vi.fn())
    const [socket] = FakeWebSocket.instances

    resolveToken(tokenResponse('stale'))
    await Promise.resolve()
    old()
    expect(FakeWebSocket.instances).toHaveLength(1)
    expect(socket.readyState).toBe(FakeWebSocket.OPEN)
    current()
  })

  it('backs off after token failures and resets the delay after confirmation', async () => {
    vi.useFakeTimers()
    const mint = vi.mocked(api.createCableToken)
    for (let attempt = 0; attempt < 5; attempt++) mint.mockResolvedValueOnce({ data: null, error: 'Unavailable' })
    await subscribeToUserMessages(vi.fn())
    for (const [index, delay] of [1000, 2500, 5000, 10000, 10000].entries()) {
      await vi.advanceTimersByTimeAsync(delay - 1)
      expect(mint).toHaveBeenCalledTimes(index + 1)
      await vi.advanceTimersByTimeAsync(1)
      expect(mint).toHaveBeenCalledTimes(index + 2)
    }
    const [socket] = FakeWebSocket.instances
    socket.frame({ type: 'welcome' })
    socket.frame({ type: 'confirm_subscription', identifier: userIdentifier })
    socket.emit('close')
    await vi.advanceTimersByTimeAsync(1000)
    expect(mint).toHaveBeenCalledTimes(7)
  })

  it('unsubscribes only issued subscriptions, even before confirmation after a token failure', async () => {
    vi.useFakeTimers()
    vi.mocked(api.createCableToken).mockResolvedValueOnce({ data: null, error: 'Unavailable' })
    const leaveBeforeWelcome = await subscribeToStaffPresence(vi.fn())
    const leaveBeforeConfirmation = await subscribeToUserMessages(vi.fn())
    await vi.advanceTimersByTimeAsync(1000)
    const [socket] = FakeWebSocket.instances
    leaveBeforeWelcome()
    expect(socket.sent).toEqual([])
    socket.frame({ type: 'welcome' })
    const presence = await subscribeToStaffPresence(vi.fn())
    const status = vi.fn()
    const sibling = await subscribeToUserMessages(vi.fn(), status)
    expect(status).not.toHaveBeenCalled()
    sibling()
    leaveBeforeConfirmation()
    const replacement = await subscribeToUserMessages(vi.fn(), status)
    expect(socket.sent.map((value) => JSON.parse(value))).toEqual([
      { command: 'subscribe', identifier: userIdentifier },
      { command: 'subscribe', identifier: presenceIdentifier },
      { command: 'unsubscribe', identifier: userIdentifier },
      { command: 'subscribe', identifier: userIdentifier },
    ])
    expect(replacement.perform('typing')).toBe(false)
    socket.frame({ type: 'confirm_subscription', identifier: userIdentifier })
    expect(replacement.perform('typing')).toBe(true)
    presence()
    replacement()
  })

  it.each(['rejected', 'revoked'])('isolates a %s presence subscription from messages', async (reason) => {
    const messageListener = vi.fn()
    const presenceListener = vi.fn()
    const presenceStatus = vi.fn()
    const messages = await subscribeToUserMessages(messageListener)
    const presence = await subscribeToStaffPresence(presenceListener, presenceStatus)
    const [socket] = FakeWebSocket.instances
    socket.frame({ type: 'welcome' })
    socket.frame({ type: 'confirm_subscription', identifier: userIdentifier })
    if (reason === 'rejected') {
      socket.frame({ type: 'reject_subscription', identifier: presenceIdentifier })
    } else {
      socket.frame({ type: 'confirm_subscription', identifier: presenceIdentifier })
      socket.frame({ identifier: presenceIdentifier, message: { event: 'presence.access_revoked' } })
    }
    expect(presenceStatus).toHaveBeenLastCalledWith('error')
    expect(presence.perform('action')).toBe(false)
    socket.frame({ identifier: presenceIdentifier, message: { event: 'presence.updated', user_id: 3, last_seen_at: '2026-11-30' } })
    expect(presenceListener).not.toHaveBeenCalled()

    presence()
    expect(socket.sent.map((value) => JSON.parse(value)).filter(({ command }) => command === 'unsubscribe')).toEqual(
      reason === 'revoked' ? [{ command: 'unsubscribe', identifier: presenceIdentifier }] : [],
    )
    socket.frame({ identifier: userIdentifier, message: { event: 'created' } })
    expect(messageListener).toHaveBeenCalledWith({ event: 'created' })
    expect(messages.perform('typing')).toBe(true)
    expect(socket.readyState).toBe(FakeWebSocket.OPEN)
    expect(api.createCableToken).toHaveBeenCalledOnce()
  })

  it('isolates throwing callbacks and reconnects after a token failure and socket close', async () => {
    vi.useFakeTimers()
    const report = vi.spyOn(console, 'error').mockImplementation(() => undefined)
    const fail = () => { throw new Error('Listener failure') }
    vi.mocked(api.createCableToken).mockResolvedValueOnce({ data: null, error: 'Unavailable' })
    await subscribeToUserMessages(fail, fail)
    const message = vi.fn()
    const status = vi.fn()
    await subscribeToUserMessages(message, status)
    await vi.advanceTimersByTimeAsync(1000)
    const [socket] = FakeWebSocket.instances
    socket.frame({ type: 'welcome' })
    socket.frame({ type: 'confirm_subscription', identifier: userIdentifier })
    socket.frame({ identifier: userIdentifier, message: { event: 'created' } })
    expect(message).toHaveBeenCalledWith({ event: 'created' })
    socket.emit('close')
    expect(status.mock.calls).toEqual([['error'], ['connected'], ['disconnected']])
    await vi.advanceTimersByTimeAsync(1000)
    expect(FakeWebSocket.instances).toHaveLength(2)
    expect(report).toHaveBeenCalledTimes(4)
  })

  it('reconnects with the subscriptions still active after listener churn', async () => {
    vi.useFakeTimers()
    const leave = await subscribeToUserMessages(vi.fn())
    await subscribeToStaffPresence(vi.fn())
    const [first] = FakeWebSocket.instances
    first.emit('close')
    leave()
    const receive = vi.fn()
    const rejoin = await subscribeToStaffPresence(receive)
    await vi.advanceTimersByTimeAsync(1000)
    const second = FakeWebSocket.instances[1]
    second.frame({ type: 'welcome' })
    expect(second.sent.map((value) => JSON.parse(value))).toEqual([{ command: 'subscribe', identifier: presenceIdentifier }])
    const event = { event: 'presence.updated', user_id: 3, last_seen_at: '2026-11-30' }
    second.frame({ identifier: presenceIdentifier, message: event })
    expect(receive).toHaveBeenCalledWith(event)
    rejoin()
    expect(second.readyState).toBe(FakeWebSocket.OPEN)
  })

  it('cancels pending reconnects and ignores old-school frames after reset', async () => {
    vi.useFakeTimers()
    const oldReceive = vi.fn()
    const old = await subscribeToUserMessages(oldReceive)
    const [first] = FakeWebSocket.instances
    first.frame({ type: 'welcome' })
    first.emit('close')
    expect(vi.getTimerCount()).toBe(1)
    resetRealtimeConnection()
    expect(vi.getTimerCount()).toBe(0)

    const currentReceive = vi.fn()
    await subscribeToUserMessages(currentReceive)
    const second = FakeWebSocket.instances[1]
    const event = { identifier: userIdentifier, message: { event: 'created' } }
    first.frame(event)
    second.frame({ type: 'welcome' })
    second.frame(event)
    old()
    await vi.advanceTimersByTimeAsync(1000)
    expect(api.createCableToken).toHaveBeenCalledTimes(2)
    expect(oldReceive).not.toHaveBeenCalled()
    expect(currentReceive).toHaveBeenCalledWith(event.message)
    expect(second.readyState).toBe(FakeWebSocket.OPEN)
  })

  it('polls /api/v1/maintenance during maintenance and reconnects as soon as maintenance turns off', async () => {
    vi.useFakeTimers()
    const status = vi.fn()
    vi.mocked(api.createCableToken).mockRestore()
    const fetchMock = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(new Response(JSON.stringify({ error: 'maintenance', retry_after: 30 }), {
        status: 503, headers: { 'Retry-After': '45' },
      }))
      .mockResolvedValueOnce(Response.json({ active: true, message: 'Maint', ends_at: null, retry_after: 45 }))
      .mockResolvedValueOnce(Response.json({ active: false, message: null, ends_at: null, retry_after: null }))
      .mockResolvedValueOnce(Response.json({ token: 'post-maint-token', expires_in: 90 }))
    vi.stubGlobal('fetch', fetchMock)
    const posts = () => fetchMock.mock.calls.filter(([url, options]) => String(url).endsWith('/cable_token') && options?.method === 'POST')
    const polls = () => fetchMock.mock.calls.filter(([url]) => String(url).endsWith('/maintenance'))

    const leave = await subscribeToUserMessages(vi.fn(), status)
    await vi.advanceTimersByTimeAsync(0)
    expect(status).toHaveBeenCalledWith('disconnected')
    expect(posts()).toHaveLength(1)

    // Leaving and reopening the last channel used to bypass the retry delay.
    leave()
    await subscribeToStaffPresence(vi.fn())
    await vi.advanceTimersByTimeAsync(44_999)
    expect(posts()).toHaveLength(1)
    expect(polls()).toHaveLength(0)

    await vi.advanceTimersByTimeAsync(1)
    expect(polls()).toHaveLength(1)
    expect(posts()).toHaveLength(1)

    await vi.advanceTimersByTimeAsync(45_000)
    expect(polls()).toHaveLength(2)
    expect(posts()).toHaveLength(2)
    expect(FakeWebSocket.instances).toHaveLength(1)
    expect(FakeWebSocket.instances[0].url).toContain('token=post-maint-token')
  })

  it('keeps only the new wait timer when a superseded maintenance poll finishes', async () => {
    vi.useFakeTimers()
    type MaintenanceResponse = Awaited<ReturnType<typeof api.getMaintenanceStatus>>
    let resolveOldPoll!: (response: MaintenanceResponse) => void
    const poll = vi.spyOn(api, 'getMaintenanceStatus')
      .mockReturnValueOnce(new Promise((resolve) => { resolveOldPoll = resolve }))
      .mockResolvedValue({
        data: { active: true, message: null, ends_at: null, retry_after: 60 },
        error: null,
      })
    const mint = vi.mocked(api.createCableToken).mockImplementationOnce(async () => {
      setMaintenanceState({ active: true, retryAfter: 60 })
      return { data: null, error: 'Maintenance', errorCode: 'maintenance', status: 503, retryAfter: 60 }
    })

    setMaintenanceState({ active: true, retryAfter: 30 })
    await subscribeToUserMessages(vi.fn())
    await vi.advanceTimersByTimeAsync(30_000)
    expect(poll).toHaveBeenCalledTimes(1)
    expect(mint).not.toHaveBeenCalled()

    clearMaintenanceState()
    await vi.advanceTimersByTimeAsync(5_000)
    expect(mint).toHaveBeenCalledTimes(1)
    expect(vi.getTimerCount()).toBe(1)

    resolveOldPoll({
      data: { active: false, message: null, ends_at: null, retry_after: null },
      error: null,
    })
    await vi.advanceTimersByTimeAsync(0)
    expect(vi.getTimerCount()).toBe(1)

    await vi.advanceTimersByTimeAsync(54_999)
    expect(poll).toHaveBeenCalledTimes(1)
    await vi.advanceTimersByTimeAsync(1)
    expect(poll).toHaveBeenCalledTimes(2)
    expect(vi.getTimerCount()).toBe(1)
    expect(mint).toHaveBeenCalledTimes(1)
  })

  it('reconnects immediately when maintenance state clears externally', async () => {
    vi.useFakeTimers()
    vi.mocked(api.createCableToken)
      .mockImplementationOnce(async () => {
        setMaintenanceState({ active: true, message: 'Maint', endsAt: null, retryAfter: 300 })
        return { data: null, error: 'Maintenance', errorCode: 'maintenance', status: 503, retryAfter: 300 }
      })
      .mockResolvedValueOnce(tokenResponse('external-clear-token'))
    vi.spyOn(api, 'getMaintenanceStatus').mockResolvedValue({
      data: { active: true, message: 'Maint', ends_at: null, retry_after: 300 },
      error: null,
    })

    await subscribeToUserMessages(vi.fn())
    expect(api.createCableToken).toHaveBeenCalledTimes(1)

    clearMaintenanceState()
    await Promise.resolve()
    await Promise.resolve()

    expect(api.createCableToken).toHaveBeenCalledTimes(2)
    expect(FakeWebSocket.instances).toHaveLength(1)
    expect(FakeWebSocket.instances[0].url).toContain('token=external-clear-token')
  })
})
