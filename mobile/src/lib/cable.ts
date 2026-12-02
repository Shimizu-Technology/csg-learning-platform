import type { MessageEvent, MessageTypingEvent, RealtimeMessageEvent } from './types';
import { ApiError, type CsgApi, websocketOrigin, websocketUrl } from './api';
import { getMaintenanceState, isMaintenanceWritePaused, subscribeMaintenance } from './maintenance-mode';

export type ConnectionStatus = 'connecting' | 'connected' | 'offline' | 'paused';

interface CableEnvelope { type?: string; identifier?: string; message?: RealtimeMessageEvent }
export type CableSubscription = (() => void) & {
  perform: (action: string, data?: Record<string, unknown>) => boolean;
};
type NativeWebSocketConstructor = new (
  url: string,
  protocols?: string | string[],
  options?: { headers?: Record<string, string> },
) => WebSocket;

function createMaintenanceWait(reconnect: () => void) {
  let unsubscribe: (() => void) | undefined;
  const cancel = () => {
    unsubscribe?.();
    unsubscribe = undefined;
  };

  return {
    pauseIfNeeded(error?: unknown) {
      const rejected = error instanceof ApiError && error.status === 503 && error.code === 'maintenance';
      let wasWritePaused = isMaintenanceWritePaused();
      if (rejected ? !getMaintenanceState().active : !wasWritePaused) return false;
      // The session provider polls once for the whole app while writes are paused.
      unsubscribe ??= subscribeMaintenance(() => {
        const writePaused = isMaintenanceWritePaused();
        const exemptionGranted = wasWritePaused && !writePaused;
        wasWritePaused = writePaused;
        // A server rejection takes precedence over an exemption already held by the client.
        if (getMaintenanceState().active && !exemptionGranted) return;
        cancel();
        reconnect();
      });
      return true;
    },
    cancel,
  };
}

export function parseCableEnvelope(raw: string): RealtimeMessageEvent | null {
  try {
    const parsed = JSON.parse(raw) as CableEnvelope;
    const event = parsed.message;
    if (!event) return null;
    if (event.event === 'typing') {
      return (typeof event.channel_id === 'number' || event.channel_id === null)
        && (typeof event.direct_conversation_id === 'number' || event.direct_conversation_id === null)
        && (typeof event.thread_root_id === 'number' || event.thread_root_id === null)
        && typeof event.active === 'boolean'
        && typeof event.user?.id === 'number'
        && typeof event.user.full_name === 'string'
        && (typeof event.user.avatar_url === 'string' || event.user.avatar_url === null)
        ? event
        : null;
    }
    return ['created', 'updated', 'deleted'].includes(event.event) && event.message ? event : null;
  } catch { return null; }
}

export function subscribeToUserMessages(
  api: CsgApi,
  onEvent: (event: RealtimeMessageEvent) => void,
  onStatus: (status: ConnectionStatus) => void = () => undefined,
) {
  let socket: WebSocket | null = null;
  let cancelled = false;
  let reconnectTimer: ReturnType<typeof setTimeout> | null = null;
  let attempts = 0;
  const identifier = JSON.stringify({ channel: 'UserMessagesChannel' });

  const connect = async () => {
    if (cancelled) return;
    if (maintenance.pauseIfNeeded()) {
      onStatus('paused');
      return;
    }
    onStatus('connecting');
    try {
      const { token } = await api.cableToken();
      if (cancelled) return;
      const NativeWebSocket = WebSocket as unknown as NativeWebSocketConstructor;
      socket = new NativeWebSocket(websocketUrl(token), undefined, { headers: { Origin: websocketOrigin() } });
      socket.onopen = () => socket?.send(JSON.stringify({ command: 'subscribe', identifier }));
      socket.onmessage = ({ data }) => {
        let envelope: CableEnvelope;
        try { envelope = JSON.parse(String(data)) as CableEnvelope; } catch { return; }
        if (envelope.type === 'confirm_subscription') { attempts = 0; onStatus('connected'); return; }
        const event = parseCableEnvelope(String(data));
        if (event) onEvent(event);
      };
      socket.onerror = () => socket?.close();
      socket.onclose = () => {
        if (cancelled) return;
        onStatus('offline');
        attempts += 1;
        reconnectTimer = setTimeout(connect, Math.min(1_000 * 2 ** attempts, 30_000));
      };
    } catch (error) {
      if (cancelled) return;
      if (maintenance.pauseIfNeeded(error)) {
        onStatus('paused');
        return;
      }
      onStatus('offline');
      attempts += 1;
      reconnectTimer = setTimeout(connect, Math.min(1_000 * 2 ** attempts, 30_000));
    }
  };
  const maintenance = createMaintenanceWait(() => {
    attempts = 0;
    void connect();
  });
  void connect();

  const subscription = (() => {
    cancelled = true;
    if (reconnectTimer) clearTimeout(reconnectTimer);
    maintenance.cancel();
    if (socket?.readyState === WebSocket.OPEN) socket.send(JSON.stringify({ command: 'unsubscribe', identifier }));
    socket?.close();
  }) as CableSubscription;
  subscription.perform = (action, data = {}) => {
    if (cancelled || socket?.readyState !== WebSocket.OPEN) return false;
    socket.send(JSON.stringify({ command: 'message', identifier, data: JSON.stringify({ action, ...data }) }));
    return true;
  };
  return subscription;
}

export type PresenceEvent = {
  event: 'presence.updated';
  user_id: number;
  last_seen_at: string;
};

export function subscribeToStaffPresence(
  api: CsgApi,
  onEvent: (event: PresenceEvent) => void,
) {
  let socket: WebSocket | null = null;
  let cancelled = false;
  let reconnectTimer: ReturnType<typeof setTimeout> | null = null;
  let attempts = 0;
  const identifier = JSON.stringify({ channel: 'PresenceChannel' });

  const connect = async () => {
    if (cancelled || maintenance.pauseIfNeeded()) return;
    try {
      const { token } = await api.cableToken();
      if (cancelled) return;
      const NativeWebSocket = WebSocket as unknown as NativeWebSocketConstructor;
      const currentSocket = new NativeWebSocket(websocketUrl(token), undefined, { headers: { Origin: websocketOrigin() } });
      socket = currentSocket;
      currentSocket.onopen = () => {
        if (cancelled || socket !== currentSocket) return;
        currentSocket.send(JSON.stringify({ command: 'subscribe', identifier }));
      };
      currentSocket.onmessage = ({ data }) => {
        if (cancelled || socket !== currentSocket) return;
        try {
          const envelope = JSON.parse(String(data)) as { type?: string; identifier?: string; message?: { event?: string; user_id?: number; last_seen_at?: string } };
          if (envelope.identifier !== identifier) return;
          if (envelope.type === 'confirm_subscription') { attempts = 0; return; }
          const msg = envelope.message;
          if (msg?.event === 'presence.access_revoked') { stop(); return; }
          if (msg?.event === 'presence.updated' && typeof msg.user_id === 'number' && typeof msg.last_seen_at === 'string') {
            onEvent({ event: 'presence.updated', user_id: msg.user_id, last_seen_at: msg.last_seen_at });
          }
        } catch {
          // Ignore malformed envelopes.
        }
      };
      currentSocket.onerror = () => {
        if (cancelled || socket !== currentSocket) return;
        currentSocket.close();
      };
      currentSocket.onclose = () => {
        if (cancelled || socket !== currentSocket) return;
        attempts += 1;
        reconnectTimer = setTimeout(connect, Math.min(1_000 * 2 ** attempts, 30_000));
      };
    } catch (error) {
      if (cancelled || maintenance.pauseIfNeeded(error)) return;
      attempts += 1;
      reconnectTimer = setTimeout(connect, Math.min(1_000 * 2 ** attempts, 30_000));
    }
  };
  const maintenance = createMaintenanceWait(() => {
    attempts = 0;
    void connect();
  });
  const stop = () => {
    cancelled = true;
    if (reconnectTimer) clearTimeout(reconnectTimer);
    maintenance.cancel();
    const activeSocket = socket;
    socket = null;
    if (activeSocket) {
      activeSocket.onopen = null;
      activeSocket.onmessage = null;
      activeSocket.onerror = null;
      activeSocket.onclose = null;
      if (activeSocket.readyState === WebSocket.OPEN) {
        activeSocket.send(JSON.stringify({ command: 'unsubscribe', identifier }));
      }
      activeSocket.close();
    }
  };
  void connect();
  return stop;
}

export function subscribeToMessages(
  api: CsgApi,
  kind: 'channel' | 'dm',
  id: number,
  onEvent: (event: MessageEvent) => void,
  onStatus: (status: ConnectionStatus) => void,
  onTyping: (event: MessageTypingEvent) => void = () => undefined,
) {
  return subscribeToUserMessages(api, (event) => {
    const matches = kind === 'channel' ? event.channel_id === id : event.direct_conversation_id === id;
    if (!matches) return;
    if (event.event === 'typing') onTyping(event);
    else onEvent(event);
  }, onStatus);
}
