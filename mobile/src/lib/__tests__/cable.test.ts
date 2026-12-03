import { waitFor } from '@testing-library/react-native';

import { ApiError, CsgApi } from '../api';
import { parseCableEnvelope, subscribeToMessages, subscribeToStaffPresence, subscribeToUserMessages } from '../cable';
import {
  clearMaintenanceState,
  getMaintenanceState,
  resetMaintenanceStateForTests,
  setMaintenanceExempt,
  setMaintenanceState,
  subscribeMaintenance,
} from '../maintenance-mode';

class MockWebSocket {
  static OPEN = 1;
  static instances: MockWebSocket[] = [];

  readyState = 0;
  sent: string[] = [];
  onopen: ((event: Event) => void) | null = null;
  onmessage: ((event: MessageEvent) => void) | null = null;
  onerror: ((event: Event) => void) | null = null;
  onclose: ((event: CloseEvent) => void) | null = null;

  constructor() { MockWebSocket.instances.push(this); }

  send(payload: string) { this.sent.push(payload); }
  close() { this.readyState = 3; }
  open() {
    this.readyState = MockWebSocket.OPEN;
    this.onopen?.({} as Event);
  }
  receive(payload: unknown) {
    this.onmessage?.({ data: JSON.stringify(payload) } as MessageEvent);
  }
}

function cableApi() {
  return {
    cableToken: jest.fn().mockResolvedValue({ token: 'test-cable-token', expires_in: 60 }),
  } as unknown as CsgApi;
}

describe('parseCableEnvelope', () => {
  it('returns Action Cable message events', () => {
    const event = { event: 'created', channel_id: 4, direct_conversation_id: null, message: { id: 9 } };
    expect(parseCableEnvelope(JSON.stringify({ identifier: '{}', message: event }))).toEqual(event);
  });

  it('validates ephemeral typing events', () => {
    const event = {
      event: 'typing', channel_id: 4, direct_conversation_id: null, thread_root_id: null, active: true,
      user: { id: 9, full_name: 'Ada', avatar_url: null },
    };
    expect(parseCableEnvelope(JSON.stringify({ identifier: '{}', message: event }))).toEqual(event);
    expect(parseCableEnvelope(JSON.stringify({ identifier: '{}', message: { ...event, active: 'true' } }))).toBeNull();
    expect(parseCableEnvelope(JSON.stringify({ identifier: '{}', message: { ...event, user: { id: 9, full_name: 'Ada' } } }))).toBeNull();
    expect(parseCableEnvelope(JSON.stringify({ identifier: '{}', message: { ...event, user: { id: 9, full_name: 'Ada', avatar_url: 4 } } }))).toBeNull();
  });

  it('ignores control frames and malformed payloads', () => {
    expect(parseCableEnvelope(JSON.stringify({ type: 'ping', message: 123 }))).toBeNull();
    expect(parseCableEnvelope('not-json')).toBeNull();
  });
});

describe('native Action Cable subscription', () => {
  const originalWebSocket = global.WebSocket;
  const originalFetch = global.fetch;

  beforeEach(() => {
    MockWebSocket.instances = [];
    global.WebSocket = MockWebSocket as unknown as typeof WebSocket;
  });

  afterEach(() => {
    global.WebSocket = originalWebSocket;
    global.fetch = originalFetch;
    resetMaintenanceStateForTests();
    jest.useRealTimers();
  });

  it.each([
    ['messages', subscribeToUserMessages],
    ['staff presence', subscribeToStaffPresence],
  ] as const)('waits across Retry-After windows and resumes %s when maintenance clears', async (_name, subscribe) => {
    jest.useFakeTimers({ now: new Date('2026-12-02T12:00:00Z') });
    const fetchMock = jest.fn<ReturnType<typeof fetch>, Parameters<typeof fetch>>()
      .mockResolvedValueOnce({
        ok: false,
        status: 503,
        headers: { get: (name: string) => name === 'Retry-After' ? new Date(Date.now() + 45_000).toUTCString() : null },
        json: async () => ({ error: 'maintenance', retry_after: 30 }),
      } as Response)
      .mockResolvedValueOnce({
        ok: true,
        status: 200,
        headers: { get: () => null },
        json: async () => ({ token: 'post-maintenance-token', expires_in: 90 }),
      } as unknown as Response);
    global.fetch = fetchMock;
    const api = new CsgApi(async () => 'session-token');
    const stop = subscribe(api, jest.fn());
    await jest.advanceTimersByTimeAsync(0);
    expect(getMaintenanceState()).toMatchObject({ active: true, retryAfter: 45 });
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(fetchMock).toHaveBeenCalledWith(expect.stringMatching(/\/cable_token$/), expect.objectContaining({ method: 'POST' }));

    // Switching screens or adding the other channel cannot start another POST.
    stop();
    const subscribeOther = subscribe === subscribeToUserMessages ? subscribeToStaffPresence : subscribeToUserMessages;
    const stopWaiting = subscribe(api, jest.fn());
    const stopOther = subscribeOther(api, jest.fn());
    await jest.advanceTimersByTimeAsync(90_000);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(MockWebSocket.instances).toHaveLength(0);
    stopOther();

    clearMaintenanceState();
    await jest.advanceTimersByTimeAsync(0);
    expect(fetchMock).toHaveBeenCalledTimes(2);
    expect(MockWebSocket.instances).toHaveLength(1);
    stopWaiting();
  });

  it('wakes a waiting socket on an exemption grant during active maintenance', async () => {
    jest.useFakeTimers();
    setMaintenanceState({ active: true });
    const api = cableApi();
    const onStatus = jest.fn();
    const stop = subscribeToUserMessages(api, jest.fn(), onStatus);
    const onMaintenanceChange = jest.fn();
    const unsubscribe = subscribeMaintenance(onMaintenanceChange);

    try {
      expect(onStatus.mock.calls).toEqual([['paused']]);
      setMaintenanceState({ active: true, retryAfter: 60 });
      expect(api.cableToken).not.toHaveBeenCalled();
      expect(onMaintenanceChange).toHaveBeenCalledTimes(1);

      setMaintenanceExempt(false);
      expect(onMaintenanceChange).toHaveBeenCalledTimes(1);
      expect(api.cableToken).not.toHaveBeenCalled();

      setMaintenanceExempt(true);
      setMaintenanceExempt(true);
      expect(onMaintenanceChange).toHaveBeenCalledTimes(2);
      expect(api.cableToken).toHaveBeenCalledTimes(1);
      expect(onStatus.mock.calls).toEqual([['paused'], ['connecting']]);
      await jest.advanceTimersByTimeAsync(0);
      expect(MockWebSocket.instances).toHaveLength(1);
      expect(getMaintenanceState().active).toBe(true);
    } finally {
      unsubscribe();
      stop();
    }
  });

  it('keeps waiting after a server rejection when an exemption was already set', async () => {
    jest.useFakeTimers();
    const api = cableApi();
    jest.mocked(api.cableToken).mockImplementationOnce(async () => {
      setMaintenanceState({ active: true });
      throw new ApiError('Maintenance', 503, 'maintenance');
    });
    setMaintenanceExempt(true);
    const onStatus = jest.fn();
    const stop = subscribeToUserMessages(api, jest.fn(), onStatus);

    try {
      await jest.advanceTimersByTimeAsync(0);
      expect(onStatus.mock.calls).toEqual([['connecting'], ['paused']]);
      setMaintenanceState({ active: true, retryAfter: 60 });
      expect(api.cableToken).toHaveBeenCalledTimes(1);

      clearMaintenanceState();
      await jest.advanceTimersByTimeAsync(0);
      expect(api.cableToken).toHaveBeenCalledTimes(2);
      expect(MockWebSocket.instances).toHaveLength(1);
    } finally {
      stop();
    }
  });

  it('performs actions only on an open, active socket with the Action Cable payload', async () => {
    const subscription = subscribeToUserMessages(cableApi(), jest.fn());
    await waitFor(() => expect(MockWebSocket.instances).toHaveLength(1));
    const socket = MockWebSocket.instances[0];

    expect(subscription.perform('typing', { target_type: 'channel', target_id: 4, active: true })).toBe(false);
    expect(socket.sent).toEqual([]);

    socket.open();
    socket.sent = [];
    expect(subscription.perform('typing', { target_type: 'channel', target_id: 4, active: true })).toBe(true);
    expect(socket.sent.map((payload) => JSON.parse(payload))).toEqual([{
      command: 'message',
      identifier: JSON.stringify({ channel: 'UserMessagesChannel' }),
      data: JSON.stringify({ action: 'typing', target_type: 'channel', target_id: 4, active: true }),
    }]);

    subscription();
    const sentAfterCleanup = socket.sent.length;
    expect(subscription.perform('typing', { active: false })).toBe(false);
    expect(socket.sent).toHaveLength(sentAfterCleanup);
  });

  it('routes typing and durable message events to separate callbacks', async () => {
    const onMessage = jest.fn();
    const onTyping = jest.fn();
    const subscription = subscribeToMessages(cableApi(), 'channel', 4, onMessage, jest.fn(), onTyping);
    await waitFor(() => expect(MockWebSocket.instances).toHaveLength(1));
    const socket = MockWebSocket.instances[0];
    socket.open();

    const typing = {
      event: 'typing', channel_id: 4, direct_conversation_id: null, thread_root_id: null, active: true,
      user: { id: 9, full_name: 'Ada', avatar_url: null },
    };
    const created = { event: 'created', channel_id: 4, direct_conversation_id: null, message: { id: 10 } };
    socket.receive({ identifier: '{}', message: typing });
    socket.receive({ identifier: '{}', message: created });

    expect(onTyping).toHaveBeenCalledWith(typing);
    expect(onMessage).toHaveBeenCalledWith(created);
    subscription();
  });

  it('receives Rails presence updates, ignores unknown events, and cleans up only presence on revocation', async () => {
    const api = cableApi();
    const onPresence = jest.fn();
    const onMessage = jest.fn();
    const stopPresence = subscribeToStaffPresence(api, onPresence);
    const stopMessages = subscribeToUserMessages(api, onMessage);
    await waitFor(() => expect(MockWebSocket.instances).toHaveLength(2));
    const [presence, messages] = MockWebSocket.instances;
    presence.open();
    messages.open();
    const identifier = JSON.stringify({ channel: 'PresenceChannel' });
    expect(presence.sent.map((payload) => JSON.parse(payload))).toEqual([{ command: 'subscribe', identifier }]);
    presence.receive({ type: 'confirm_subscription', identifier });
    presence.receive({ identifier, message: { event: 'presence.future_event' } });
    expect(onPresence).not.toHaveBeenCalled();
    const update = { event: 'presence.updated', user_id: 4, last_seen_at: '2026-11-30T00:00:00Z' };
    presence.receive({ identifier, message: update });
    expect(onPresence).toHaveBeenCalledWith(update);

    presence.receive({ identifier, message: { event: 'presence.access_revoked' } });
    expect(JSON.parse(presence.sent[1])).toEqual({ command: 'unsubscribe', identifier });
    expect(presence.readyState).toBe(3);
    expect(presence.onclose).toBeNull();
    presence.receive({ identifier, message: update });
    expect(onPresence).toHaveBeenCalledTimes(1);

    const created = { event: 'created', channel_id: 3, message: { id: 7 } };
    messages.receive({ identifier: JSON.stringify({ channel: 'UserMessagesChannel' }), message: created });
    expect(onMessage).toHaveBeenCalledWith(created);
    expect(messages.readyState).toBe(MockWebSocket.OPEN);
    stopPresence();
    stopMessages();
  });
});
