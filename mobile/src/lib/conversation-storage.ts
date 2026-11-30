import AsyncStorage from '@react-native-async-storage/async-storage';
import {
  isImplicitCsgScope,
  isLegacyFallbackAllowed,
  isScopedKeyFallbackSettled,
  legacyStorageKey,
  markScopedKeyCleared,
  markScopedKeyWritten,
  matchesUserScopedStorageKey,
  readWithLegacyFallback,
  resolveSchoolScope,
  scopedStorageKey,
  type SchoolScope,
} from './school-context';
import type { ConversationKind, Message } from './types';
import {
  activateUserStorage,
  beginUserStorageCleanup,
  userStorageCleanupIsCurrent,
  userStorageGeneration,
  userStorageGenerationIsCurrent,
} from './user-storage-lifecycle';

const authoredStorageWrites = new Map<string, Promise<void>>();
const MAX_PENDING_WRITE_DRAINS = 10;
const draftChangeListeners = new Set<() => void>();

export function subscribeDraftChanges(listener: () => void) {
  draftChangeListeners.add(listener);
  return () => { draftChangeListeners.delete(listener); };
}

function notifyDraftChange() {
  draftChangeListeners.forEach((listener) => {
    try { listener(); } catch { /* ignore subscriber error */ }
  });
}

function enqueueStorageWrite(userId: number, key: string, operation: () => Promise<void>) {
  const generation = userStorageGeneration(userId);
  const previous = authoredStorageWrites.get(key) || Promise.resolve();
  const write = previous.catch(() => undefined).then(() => {
    if (!userStorageGenerationIsCurrent(userId, generation)) return;
    return operation();
  });
  authoredStorageWrites.set(key, write);
  return write.finally(() => {
    if (authoredStorageWrites.get(key) === write) authoredStorageWrites.delete(key);
  });
}

async function readAfterPendingWrites(userId: number, key: string, legacyKey: string, school: SchoolScope) {
  const generation = userStorageGeneration(userId);
  let pending = authoredStorageWrites.get(key);
  for (let drain = 0; pending && drain < MAX_PENDING_WRITE_DRAINS; drain += 1) {
    await pending.catch(() => undefined);
    const newestPending = authoredStorageWrites.get(key);
    pending = newestPending === pending ? undefined : newestPending;
  }
  if (!userStorageGenerationIsCurrent(userId, generation)) return null;
  const value = await readWithLegacyFallback(key, legacyKey, userId, school, {
    shouldCommitCopy: () => userStorageGenerationIsCurrent(userId, generation),
    enqueueCopy: (operation) => enqueueStorageWrite(userId, key, operation),
  });
  return userStorageGenerationIsCurrent(userId, generation) ? value : null;
}

export function activateUserConversationStorage(userId: number) {
  activateUserStorage(userId);
}

export function legacyConversationDraftKey(userId: number, kind: ConversationKind, id: number) {
  return legacyStorageKey('message-draft', `${userId}.${kind}.${id}`);
}

export function conversationDraftKey(userId: number, kind: ConversationKind, id: number, school?: SchoolScope | null) {
  return scopedStorageKey('message-draft', `${userId}.${kind}.${id}`, school);
}

export function legacyFailedMessagesKey(userId: number, kind: ConversationKind, id: number) {
  return legacyStorageKey('failed-messages', `${userId}.${kind}.${id}`);
}

export function failedMessagesKey(userId: number, kind: ConversationKind, id: number, school?: SchoolScope | null) {
  return scopedStorageKey('failed-messages', `${userId}.${kind}.${id}`, school);
}

export function legacyThreadDraftKey(userId: number, rootMessageId: number) {
  return legacyStorageKey('thread-draft', `${userId}.${rootMessageId}`);
}

export function threadDraftKey(userId: number, rootMessageId: number, school?: SchoolScope | null) {
  return scopedStorageKey('thread-draft', `${userId}.${rootMessageId}`, school);
}

export interface StoredThreadDraft {
  body: string;
  failedSend: { body: string; clientMessageId: string } | null;
}

export async function loadConversationDraft(userId: number, kind: ConversationKind, id: number, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  return (await readAfterPendingWrites(userId, conversationDraftKey(userId, kind, id, scope), legacyConversationDraftKey(userId, kind, id), scope)) || '';
}

export async function loadConversationDrafts(
  userId: number,
  targets: { kind: ConversationKind; id: number }[],
  school?: SchoolScope | null,
): Promise<Map<string, string>> {
  const result = new Map<string, string>();
  if (!userId || targets.length === 0) return result;
  const scope = resolveSchoolScope(school);
  const checkLegacyFallback = !isImplicitCsgScope(scope) && isLegacyFallbackAllowed();
  const generation = userStorageGeneration(userId);
  const scopedKeyToTarget = new Map<string, string>();
  const legacyKeyToScoped = new Map<string, { scopedKey: string; targetId: string }>();
  const keys: string[] = [];
  for (const target of targets) {
    const targetId = `${target.kind}:${target.id}`;
    const key = conversationDraftKey(userId, target.kind, target.id, scope);
    if (!scopedKeyToTarget.has(key)) {
      scopedKeyToTarget.set(key, targetId);
      keys.push(key);
    }
    if (checkLegacyFallback) {
      const legacyKey = legacyConversationDraftKey(userId, target.kind, target.id);
      if (legacyKey !== key && !legacyKeyToScoped.has(legacyKey)) {
        legacyKeyToScoped.set(legacyKey, { scopedKey: key, targetId });
        keys.push(legacyKey);
      }
    }
  }
  try {
    const pairs = await AsyncStorage.multiGet(keys);
    if (!userStorageGenerationIsCurrent(userId, generation)) return new Map();
    const values = new Map(pairs);
    for (const [key, targetId] of scopedKeyToTarget) {
      const value = values.get(key);
      if (value?.trim()) result.set(targetId, value);
    }
    if (checkLegacyFallback) {
      for (const [legacyKey, { scopedKey, targetId }] of legacyKeyToScoped) {
        if (result.has(targetId)) continue;
        if (await isScopedKeyFallbackSettled(scopedKey, userId, scope)) continue;
        const value = values.get(legacyKey);
        if (value?.trim()) result.set(targetId, value);
      }
    }
  } catch {
    return new Map();
  }
  return result;
}

export function saveConversationDraft(userId: number, kind: ConversationKind, id: number, body: string, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  const key = conversationDraftKey(userId, kind, id, scope);
  const legacyKey = legacyConversationDraftKey(userId, kind, id);
  markScopedKeyWritten(key);
  return enqueueStorageWrite(userId, key, async () => {
    if (body.trim()) {
      await AsyncStorage.setItem(key, body);
    } else {
      await AsyncStorage.removeItem(key);
      await markScopedKeyCleared(key, legacyKey, userId, scope);
    }
    notifyDraftChange();
  });
}

export async function saveConversationDraftWithRetry(
  userId: number,
  kind: ConversationKind,
  id: number,
  body: string,
  shouldContinue: () => boolean = () => true,
  waitForRetry: (milliseconds: number) => Promise<void> = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds)),
  school?: SchoolScope | null,
) {
  const maxAttempts = 3;
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    try {
      await saveConversationDraft(userId, kind, id, body, school);
      return true;
    } catch {
      if (attempt === maxAttempts || !shouldContinue()) return false;
      await waitForRetry(250 * (2 ** (attempt - 1)));
      if (!shouldContinue()) return false;
    }
  }
  return false;
}

export async function clearConversationDraftAfterSend(
  userId: number,
  kind: ConversationKind,
  id: number,
  saveDraft = saveConversationDraft,
) {
  await saveDraft(userId, kind, id, '').catch(() => undefined);
}

export async function loadThreadDraft(userId: number, rootMessageId: number, school?: SchoolScope | null) {
  return (await loadStoredThreadDraft(userId, rootMessageId, school)).body;
}

export async function loadStoredThreadDraft(userId: number, rootMessageId: number, school?: SchoolScope | null): Promise<StoredThreadDraft> {
  const scope = resolveSchoolScope(school);
  const value = await readAfterPendingWrites(userId, threadDraftKey(userId, rootMessageId, scope), legacyThreadDraftKey(userId, rootMessageId), scope);
  if (!value) return { body: '', failedSend: null };
  try {
    const stored = JSON.parse(value) as { version?: unknown; body?: unknown; failedBody?: unknown; clientMessageId?: unknown };
    if (stored.version === 2 && typeof stored.body === 'string') {
      const failedSend = typeof stored.failedBody === 'string' && typeof stored.clientMessageId === 'string'
        ? { body: stored.failedBody, clientMessageId: stored.clientMessageId }
        : null;
      return { body: stored.body, failedSend };
    }
    if (stored.version === 1 && typeof stored.body === 'string') {
      const failedSend = typeof stored.clientMessageId === 'string'
        ? { body: stored.body.trim(), clientMessageId: stored.clientMessageId }
        : null;
      return { body: failedSend ? '' : stored.body, failedSend };
    }
  } catch {
    // Existing drafts were stored as plain text and remain valid.
  }
  return { body: value, failedSend: null };
}

export function saveThreadDraft(userId: number, rootMessageId: number, body: string, clientMessageId?: string | null, school?: SchoolScope | null) {
  return saveThreadDraftState(
    userId,
    rootMessageId,
    body,
    clientMessageId ? { body: body.trim(), clientMessageId } : null,
    school,
  );
}

export function saveThreadDraftState(
  userId: number,
  rootMessageId: number,
  body: string,
  failedSend: StoredThreadDraft['failedSend'],
  school?: SchoolScope | null,
) {
  const scope = resolveSchoolScope(school);
  const key = threadDraftKey(userId, rootMessageId, scope);
  const legacyKey = legacyThreadDraftKey(userId, rootMessageId);
  markScopedKeyWritten(key);
  return enqueueStorageWrite(userId, key, async () => {
    if (failedSend) await AsyncStorage.setItem(key, JSON.stringify({ version: 2, body, failedBody: failedSend.body, clientMessageId: failedSend.clientMessageId }));
    else if (body.trim()) await AsyncStorage.setItem(key, body);
    else {
      await AsyncStorage.removeItem(key);
      await markScopedKeyCleared(key, legacyKey, userId, scope);
    }
  });
}

export async function clearThreadDraftAfterSend(
  userId: number,
  rootMessageId: number,
  saveDraft = saveThreadDraft,
) {
  await saveDraft(userId, rootMessageId, '').catch(() => undefined);
}

export async function loadFailedMessages(userId: number, kind: ConversationKind, id: number, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  const key = failedMessagesKey(userId, kind, id, scope);
  const value = await readAfterPendingWrites(userId, key, legacyFailedMessagesKey(userId, kind, id), scope);
  if (!value) return [];
  try {
    const messages = JSON.parse(value) as Message[];
    return retryableMessagesForStorage(messages);
  } catch {
    await enqueueStorageWrite(userId, key, async () => {
      if (await AsyncStorage.getItem(key) === value) await AsyncStorage.removeItem(key);
    }).catch(() => undefined);
    return [];
  }
}

export function retryableMessagesForStorage(messages: Message[]) {
  return messages.flatMap((message) => {
    if (!message || typeof message !== 'object' || !message.author || !Number.isInteger(message.author.id)) return [];
    if (message.client_status === 'failed') return [message];
    if (message.client_status !== 'sending') return [];
    return [{
      ...message,
      client_status: 'failed' as const,
      client_error: message.client_error || 'Send interrupted. Try again.',
    }];
  });
}

export function saveFailedMessages(userId: number, kind: ConversationKind, id: number, messages: Message[], school?: SchoolScope | null) {
  const failed = retryableMessagesForStorage(messages);
  const scope = resolveSchoolScope(school);
  const key = failedMessagesKey(userId, kind, id, scope);
  const legacyKey = legacyFailedMessagesKey(userId, kind, id);
  markScopedKeyWritten(key);
  return enqueueStorageWrite(userId, key, async () => {
    if (failed.length) await AsyncStorage.setItem(key, JSON.stringify(failed));
    else {
      await AsyncStorage.removeItem(key);
      await markScopedKeyCleared(key, legacyKey, userId, scope);
    }
  });
}

export async function saveFailedMessagesWithRetry(
  userId: number,
  kind: ConversationKind,
  id: number,
  messages: Message[],
  shouldContinue: () => boolean = () => true,
  waitForRetry: (milliseconds: number) => Promise<void> = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds)),
  school?: SchoolScope | null,
) {
  const maxAttempts = 3;
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    try {
      await saveFailedMessages(userId, kind, id, messages, school);
      return true;
    } catch {
      if (attempt === maxAttempts || !shouldContinue()) return false;
      await waitForRetry(250 * (2 ** (attempt - 1)));
      if (!shouldContinue()) return false;
    }
  }
  return false;
}

export async function clearUserConversationStorage(
  userId: number,
  sharedCleanup = beginUserStorageCleanup(userId),
  school?: SchoolScope | null,
) {
  const matches = (key: string) =>
    matchesUserScopedStorageKey(key, 'message-draft', userId, school)
    || matchesUserScopedStorageKey(key, 'thread-draft', userId, school)
    || matchesUserScopedStorageKey(key, 'failed-messages', userId, school);
  const pendingWrites = Array.from(authoredStorageWrites.entries())
    .filter(([key]) => matches(key))
    .map(([, write]) => write.catch(() => undefined));
  await Promise.all(pendingWrites);
  const keys = (await AsyncStorage.getAllKeys()).filter(matches);
  if (!userStorageCleanupIsCurrent(sharedCleanup)) return;
  if (keys.length) await AsyncStorage.multiRemove(keys);
}
