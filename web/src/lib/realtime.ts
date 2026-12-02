import { api } from './api'
import { isVisiblePage } from './backgroundActivity'
import { getMaintenanceState, isMaintenanceWritePaused, maintenanceRetryDelayMs, refreshMaintenanceStatus, subscribeMaintenance } from './maintenance'
import type { MessageTypingEvent } from '../types/api'

const API_BASE_URL = import.meta.env.VITE_API_URL || ''

type RealtimeStatus = 'connected' | 'disconnected' | 'error'
export type RealtimeSubscription = (() => void) & {
  perform: (action: string, data?: Record<string, unknown>) => boolean
}

export type PresenceUpdateEvent = {
  event: 'presence.updated'
  user_id: number
  last_seen_at: string
}

export function isMessageTypingEvent(payload: unknown): payload is MessageTypingEvent {
  if (!payload || typeof payload !== 'object') return false
  const event = payload as Partial<MessageTypingEvent>

  return event.event === 'typing'
    && (typeof event.channel_id === 'number' || event.channel_id === null)
    && (typeof event.direct_conversation_id === 'number' || event.direct_conversation_id === null)
    && (typeof event.thread_root_id === 'number' || event.thread_root_id === null)
    && typeof event.active === 'boolean'
    && typeof event.user?.id === 'number'
    && typeof event.user.full_name === 'string'
    && (typeof event.user.avatar_url === 'string' || event.user.avatar_url === null)
}

const RECONNECT_DELAYS = [1000, 2500, 5000, 10000]

function cableUrl(token: string) {
  const base = API_BASE_URL || window.location.origin
  const url = new URL('/cable', base)
  url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:'
  url.searchParams.set('token', token)
  return url.toString()
}

export async function subscribeToChannelMessages(
  channelId: number,
  onMessage: (payload: unknown) => void,
  onStatus?: (status: RealtimeStatus) => void,
) {
  const identifier = JSON.stringify({ channel: 'ChannelMessagesChannel', channel_id: channelId })
  return subscribe(identifier, onMessage, onStatus)
}

export async function subscribeToDirectMessages(
  directConversationId: number,
  onMessage: (payload: unknown) => void,
  onStatus?: (status: RealtimeStatus) => void,
) {
  const identifier = JSON.stringify({ channel: 'DirectMessagesChannel', direct_conversation_id: directConversationId })
  return subscribe(identifier, onMessage, onStatus)
}

export async function subscribeToUserMessages(
  onMessage: (payload: unknown) => void,
  onStatus?: (status: RealtimeStatus) => void,
) {
  const identifier = JSON.stringify({ channel: 'UserMessagesChannel' })
  return subscribe(identifier, onMessage, onStatus)
}

export async function subscribeToStaffPresence(
  onMessage: (payload: PresenceUpdateEvent) => void,
  onStatus?: (status: RealtimeStatus) => void,
) {
  const identifier = JSON.stringify({ channel: 'PresenceChannel' })
  return subscribe(identifier, (payload) => {
    if (isPresenceUpdateEvent(payload)) onMessage(payload)
  }, onStatus)
}

function isPresenceUpdateEvent(payload: unknown): payload is PresenceUpdateEvent {
  if (!payload || typeof payload !== 'object') return false

  const event = payload as Partial<PresenceUpdateEvent>
  return event.event === 'presence.updated' &&
    typeof event.user_id === 'number' &&
    typeof event.last_seen_at === 'string'
}

// Action Cable sends a ping every three seconds. Allow delayed heartbeats
// while still recovering a socket that never receives welcome or stops receiving pings.
const HEARTBEAT_TIMEOUT = 10_000

type Listener = {
  onMessage: (payload: unknown) => void
  onStatus?: (status: RealtimeStatus) => void
}

type SubscriptionGroup = {
  listeners: Set<Listener>
  status?: RealtimeStatus
  rejected?: boolean
}

type CableFrame = {
  type?: string
  identifier?: string
  message?: unknown
  reconnect?: boolean
}

class CableConnection {
  private groups = new Map<string, SubscriptionGroup>()
  private socket: WebSocket | null = null
  private welcomed = false
  private stopped = false
  private maintenanceWait?: symbol
  private reconnectAttempts = 0
  private reconnectTimer?: number
  private maintenancePollTimer?: number
  private heartbeatTimer?: number
  private unsubscribeMaintenance?: () => void

  add(identifier: string, listener: Listener): RealtimeSubscription {
    let group = this.groups.get(identifier)
    const isNew = !group
    if (!group) {
      group = { listeners: new Set() }
      this.groups.set(identifier, group)
    }
    const { listeners } = group
    listeners.add(listener)
    if (isNew && this.welcomed) this.send('subscribe', identifier)
    const status = group.status ?? (this.stopped ? 'disconnected' : undefined)
    if (status) this.notifyStatus(listener, status)

    const unsubscribe = (() => {
      if (!listeners.delete(listener) || listeners.size > 0) return

      this.groups.delete(identifier)
      if (this.welcomed && !group.rejected) this.send('unsubscribe', identifier)
      if (this.groups.size === 0) resetRealtimeConnection()
    }) as RealtimeSubscription
    unsubscribe.perform = (action, data = {}) =>
      listeners.has(listener) && group.status === 'connected' &&
      this.send('message', identifier, JSON.stringify({ action, ...data }))
    return unsubscribe
  }

  async connect() {
    if (this.stopped) return
    // A new connection can be created when the last consumer leaves a page.
    // Use the shared state so replacing the connection cannot bypass the wait.
    if (isMaintenanceWritePaused()) {
      this.waitForMaintenanceEnd(getMaintenanceState().retryAfter)
      this.reportStatus('disconnected')
      return
    }

    try {
      const response = await api.createCableToken()
      if (this.stopped) return
      if (response.status === 503 && response.errorCode === 'maintenance') {
        this.waitForMaintenanceEnd(response.retryAfter)
        this.reportStatus('disconnected')
        return
      }
      const { data } = response
      if (!data?.token) throw new Error('Missing Cable token')

      const socket = new WebSocket(cableUrl(data.token))
      this.socket = socket
      this.watchHeartbeat()
      socket.addEventListener('message', (event) => {
        if (this.socket === socket) this.receive(event.data)
      })
      socket.addEventListener('error', () => {
        if (this.socket !== socket) return
        this.reportStatus('error')
        if (this.socket === socket) this.disconnect(true)
      })
      socket.addEventListener('close', () => {
        if (this.socket === socket) this.disconnect(true)
      })
    } catch {
      if (this.stopped) return
      this.scheduleReconnect()
      this.reportStatus('error')
    }
  }

  dispose() {
    this.stopped = true
    this.maintenanceWait = undefined
    window.clearTimeout(this.reconnectTimer)
    window.clearTimeout(this.maintenancePollTimer)
    this.unsubscribeMaintenance?.()
    this.unsubscribeMaintenance = undefined
    this.closeSocket()
    for (const { listeners } of this.groups.values()) listeners.clear()
    this.groups.clear()
  }

  private waitForMaintenanceEnd(retryAfter: number | null | undefined) {
    if (this.stopped || this.maintenanceWait) return
    const wait = Symbol()
    this.maintenanceWait = wait
    window.clearTimeout(this.reconnectTimer)
    this.unsubscribeMaintenance = subscribeMaintenance(() => {
      if (!getMaintenanceState().active) this.resumeFromMaintenance()
    })
    this.scheduleMaintenancePoll(wait, retryAfter)
  }

  private scheduleMaintenancePoll(wait: symbol, retryAfter: number | null | undefined) {
    // A timer can only check the read-only endpoint. A cleared state can wake
    // the connection sooner, and an active window suppresses all token writes.
    this.maintenancePollTimer = window.setTimeout(() => {
      void this.pollMaintenanceStatus(wait, retryAfter)
    }, maintenanceRetryDelayMs(retryAfter))
  }

  private async pollMaintenanceStatus(wait: symbol, retryAfter: number | null | undefined) {
    if (this.stopped || this.maintenanceWait !== wait) return
    if (typeof document !== 'undefined' && !isVisiblePage(document.visibilityState)) {
      this.scheduleMaintenancePoll(wait, retryAfter)
      return
    }

    const state = await refreshMaintenanceStatus(() => api.getMaintenanceStatus())
    if (this.stopped || this.maintenanceWait !== wait) return

    if (!state.active) {
      this.resumeFromMaintenance()
    } else {
      this.scheduleMaintenancePoll(wait, state.retryAfter ?? retryAfter)
    }
  }

  private resumeFromMaintenance() {
    if (this.stopped || !this.maintenanceWait) return
    this.maintenanceWait = undefined
    window.clearTimeout(this.maintenancePollTimer)
    this.unsubscribeMaintenance?.()
    this.unsubscribeMaintenance = undefined
    this.reconnectAttempts = 0
    void this.connect()
  }

  private send(command: string, identifier: string, data?: string) {
    if (this.socket?.readyState !== WebSocket.OPEN) return false
    this.socket.send(JSON.stringify({ command, identifier, data }))
    return true
  }

  private receive(data: string) {
    let frame: CableFrame
    try {
      frame = JSON.parse(data) as CableFrame
    } catch {
      return
    }
    if (!frame || typeof frame !== 'object') return

    if (frame.type === 'disconnect') {
      this.disconnect(frame.reconnect !== false)
      return
    }
    if (frame.type === 'welcome' && !this.welcomed) {
      this.welcomed = true
      this.watchHeartbeat()
      for (const [identifier, group] of this.groups) {
        group.status = undefined
        group.rejected = false
        this.send('subscribe', identifier)
      }
      return
    }
    if (!this.welcomed) return
    if (frame.type === 'ping') {
      this.watchHeartbeat()
      return
    }

    const group = frame.identifier && this.groups.get(frame.identifier)
    if (!group || group.rejected) return
    if (frame.type === 'confirm_subscription') {
      this.reconnectAttempts = 0
      this.reportStatus('connected', [group])
    } else if (frame.type === 'reject_subscription' ||
      (frame.message as { event?: string } | undefined)?.event === 'presence.access_revoked') {
      // Rails removes rejected subscriptions. A live presence revocation stops
      // its streams, then asks this client to remove that subscription.
      group.rejected = true
      if (frame.type !== 'reject_subscription' && frame.identifier) this.send('unsubscribe', frame.identifier)
      this.reportStatus('error', [group])
    } else if (frame.message) {
      for (const listener of group.listeners) {
        try {
          listener.onMessage(frame.message)
        } catch (error) {
          console.error('Realtime message listener failed', error)
        }
      }
    }
  }

  private reportStatus(status: RealtimeStatus, groups: Iterable<SubscriptionGroup> = this.groups.values()) {
    for (const group of groups) {
      group.status = status
      for (const listener of group.listeners) this.notifyStatus(listener, status)
    }
  }

  private notifyStatus(listener: Listener, status: RealtimeStatus) {
    try {
      listener.onStatus?.(status)
    } catch (error) {
      console.error('Realtime status listener failed', error)
    }
  }

  private watchHeartbeat() {
    window.clearTimeout(this.heartbeatTimer)
    this.heartbeatTimer = window.setTimeout(() => this.disconnect(true), HEARTBEAT_TIMEOUT)
  }

  private closeSocket() {
    window.clearTimeout(this.heartbeatTimer)
    const socket = this.socket
    this.socket = null
    this.welcomed = false
    socket?.close()
  }

  private disconnect(reconnect: boolean) {
    this.stopped = !reconnect
    this.closeSocket()
    for (const group of this.groups.values()) group.rejected = false
    this.scheduleReconnect()
    this.reportStatus('disconnected')
  }

  private scheduleReconnect() {
    if (this.stopped) return
    const delay = RECONNECT_DELAYS[Math.min(this.reconnectAttempts++, RECONNECT_DELAYS.length - 1)]
    this.reconnectTimer = window.setTimeout(() => void this.connect(), delay)
  }
}

let connection: CableConnection | null = null

export function resetRealtimeConnection() {
  const previous = connection
  connection = null
  previous?.dispose()
}

function subscribe(identifier: string, onMessage: Listener['onMessage'], onStatus?: Listener['onStatus']) {
  if (connection) return connection.add(identifier, { onMessage, onStatus })

  connection = new CableConnection()
  const subscription = connection.add(identifier, { onMessage, onStatus })
  void connection.connect()
  return subscription
}
