// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api } from './api'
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
})
