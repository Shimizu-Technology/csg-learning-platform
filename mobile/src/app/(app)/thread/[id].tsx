import * as DocumentPicker from 'expo-document-picker';
import * as ImagePicker from 'expo-image-picker';
import { pendingAttachment, uploadAttachment } from '@/lib/attachments';
import type { PendingAttachment } from '@/lib/types';
import { BackButton } from '@/components/back-button';
import { brand } from '../../../lib/brand'
import { Button } from '@/components/ui/button';
import { themedAlert as Alert } from '@/lib/alerts';
import { haptic } from '@/lib/haptics';
import { messagePermalink } from '@/lib/message-route';
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { useFocusEffect, useLocalSearchParams, useRouter } from 'expo-router';
import { useQueryClient } from '@tanstack/react-query';
import { ChevronDown, Lock, MoreHorizontal, Paperclip, Send, X } from 'lucide-react-native';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { AppState, FlatList, Image, Keyboard, KeyboardAvoidingView, ScrollView, Platform, StyleSheet, Text, TextInput, View } from 'react-native';
import { Modal } from '@/components/ui/modal';
import { SafeAreaView } from 'react-native-safe-area-context';

import * as Clipboard from 'expo-clipboard';
import { MessageActionsSheet } from '@/components/message-actions-sheet';
import { MessageAuthorContext } from '@/components/message-author-context';
import { MessageBubble } from '@/components/message-bubble';
import { ComposerLimitNotice } from '@/components/composer-limit-notice';
import { ImagePreview } from '@/components/image-preview';
import { useMaintenanceBannerHeight } from '@/components/maintenance-banner';
import { FormattingToggleButton, MessageFormattingToolbar } from '@/components/message-formatting-toolbar';
import { composerInputBehavior } from '@/lib/composer-input';
import { ReactionDetailsSheet } from '@/components/reaction-details-sheet';
import { ErrorState, LoadingState } from '@/components/screen-states';
import { TypingIndicator } from '@/components/typing-indicator';
import { VoiceDraftButton, VoiceDraftPanel } from '@/components/voice-draft-controls';
import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { useKeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';
import { useVoiceDraft } from '@/hooks/use-voice-draft';
import { messageBodyForSend } from '@/lib/code-paste';
import { applyMarkdownListEnter } from '@/lib/chat-helpers';
import { subscribeToMessages, type CableSubscription } from '@/lib/cable';
import { demoDms, demoMessages, demoUser } from '@/lib/demo-data';
import { insertMention, mentionSuggestions, mentionTriggerAt, resolveMentionUserIds } from '@/lib/mentions';
import { clientMessageIdForSend, draftAfterSendConfirmation, draftAfterStoredLoad, type FailedSendIntent, messageBodyChangeAllowed, messageBodyWithinLimit, MESSAGE_BODY_LIMIT } from '@/lib/message-compose';
import { claimDeletedReplyDecrement, markOptimisticFailed, mergeMessageEvent, reconcileOptimistic, sortMessages, toggleOwnReaction } from '@/lib/message-state';
import { messagingKeys, syncThreadSnapshot, type ThreadSnapshot } from '@/lib/messaging-cache';
import { clearThreadDraftAfterSend, loadStoredThreadDraft, saveThreadDraftState } from '@/lib/conversation-storage';
import type { TypingUser } from '@/lib/typing';
import type { Message, MessageWindowMeta, MessageEvent, MessageTypingEvent, UserSummary } from '@/lib/types';
import { useCsgAuth } from '@/providers/auth-provider';
import { useSession } from '@/providers/session-provider';
import { useWorkspace } from '@/providers/workspace-provider';
import { refreshUnreadCaches } from '@/lib/updates-cache';

function pendingReplyMessage(root: Message, author: Message['author'], id: number, intent: FailedSendIntent): Message {
  const now = new Date().toISOString();
  return {
    id,
    channel_id: root.channel_id,
    direct_conversation_id: root.direct_conversation_id,
    parent_message_id: root.id,
    client_message_id: intent.clientMessageId,
    body: intent.body,
    mention_user_ids: [],
    edited_at: null,
    deleted_at: null,
    pinned_at: null,
    pinned_by_id: null,
    created_at: now,
    updated_at: now,
    mine: true,
    reactions: [],
    attachments: [],
    reply_count: 0,
    author,
  };
}

function failedReplyMessage(root: Message, author: Message['author'], intent: FailedSendIntent): Message {
  return {
    ...pendingReplyMessage(root, author, -Date.now(), intent),
    client_status: 'failed',
    client_error: 'Message not sent',
  };
}

const INCOMPLETE_THREAD_LINK = 'This thread link is incomplete. Open it again from the conversation.';

export default function ThreadScreen() {
  const styles = useStyles();
  const { colors: c, scheme } = useTheme();
  const maintenanceBannerHeight = useMaintenanceBannerHeight();
  const params = useLocalSearchParams<{ id: string; kind: string; conversationId: string; workspaceId: string; messageId?: string }>();
  const rootId = Number(params.id);
  const anchorMessageId = Number(params.messageId) || undefined;
  const kind = params.kind === 'dm' ? 'dm' : 'channel';
  const conversationId = Number(params.conversationId);
  const workspaceId = Number(params.workspaceId);
  const router = useRouter();
  const auth = useCsgAuth();
  const { api, user } = useSession();
  const queryClient = useQueryClient();
  const { workspaces, selectWorkspace } = useWorkspace();
  const [authorized, setAuthorized] = useState(false);
  const [conversationCohortId, setConversationCohortId] = useState<number | null>(null);
  const [authorizedWorkspaceId, setAuthorizedWorkspaceId] = useState<number | null>(null);
  const syncedDestinationRef = useRef<string | null>(null);
  const positionedRef = useRef(false);
  const readerInteractedRef = useRef(false);
  const draggingRef = useRef(false);
  const acknowledgedRef = useRef<Message | null>(null);
  const [windowMeta, setWindowMeta] = useState<MessageWindowMeta | null>(null);
  const windowMetaRef = useRef(windowMeta);
  windowMetaRef.current = windowMeta;
  const queuedReplyIdsRef = useRef(new Set<number>());
  const deletedReplyIdsRef = useRef(new Set<number>());
  const [queuedReplyCount, setQueuedReplyCount] = useState(0);
  const loadedReplyIdsRef = useRef(new Set<number>());
  const [loadingPage, setLoadingPage] = useState(false);
  const windowRequestRef = useRef(0);
  const nearBottomRef = useRef(!anchorMessageId);
  const focusedRef = useRef(false);
  const retryRef = useRef<{ index: number; attempts: number } | null>(null);
  const [showLatest, setShowLatest] = useState(Boolean(anchorMessageId));
  const [hasNewMessages, setHasNewMessages] = useState(false);
  useFocusEffect(useCallback(() => { focusedRef.current = true; return () => { focusedRef.current = false; }; }, []));
  const userId = user?.id ?? null;
  const threadIdentity = `${userId}:${kind}:${conversationId}:${rootId}`;
  const threadIdentityRef = useRef(threadIdentity);
  const destinationKey = `${threadIdentity}:${anchorMessageId || 'latest'}`;
  const [authorizedDestinationKey, setAuthorizedDestinationKey] = useState<string | null>(null);
  const destinationReady = auth.demo || authorizedDestinationKey === destinationKey;
  const threadCacheKey = useMemo(() => messagingKeys.thread(userId ?? 0, rootId), [rootId, userId]);
  const initialSnapshot = useMemo(() => queryClient.getQueryData<ThreadSnapshot>(threadCacheKey), [queryClient, threadCacheKey]);
  const listRef = useRef<FlatList<Message>>(null);
  const inputRef = useRef<TextInput>(null);
  const [root, setRoot] = useState<Message | null>(initialSnapshot?.root ?? null);
  const [replies, setReplies] = useState<Message[]>(initialSnapshot?.replies ?? []);
  loadedReplyIdsRef.current = new Set(replies.map((reply) => reply.id));
  const [users, setUsers] = useState<UserSummary[]>(initialSnapshot?.users ?? []);
  const [attachments, setAttachments] = useState<PendingAttachment[]>([]);
  const [draft, setDraft] = useState('');
  const [selection, setSelection] = useState({ start: 0, end: 0 });
  const [loading, setLoading] = useState(!auth.demo);
  const [sending, setSending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [reactionDetails, setReactionDetails] = useState<{ messageId: number; emoji: string } | null>(null);
  const [formattingExpanded, setFormattingExpanded] = useState(false);
  const [selectedMessage, setSelectedMessage] = useState<Message | null>(null);
  const [editingAction, setEditingAction] = useState<Message | null>(null);
  const [editBody, setEditBody] = useState('');
  const editScrollRef = useRef<ScrollView>(null);
  const editKeyboardSpace = useKeepInputAboveKeyboard(editScrollRef);
  const [savingAction, setSavingAction] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);
  const [authorContext, setAuthorContext] = useState<Message['author'] | null>(null);
  const [composerToolsExpanded, setComposerToolsExpanded] = useState(false);
  const [imagePreview, setImagePreview] = useState<{ attachments: Message['attachments']; attachmentId: number } | null>(null);
  const [typingUsers, setTypingUsers] = useState<TypingUser[]>([]);
  const [channelPosting, setChannelPosting] = useState<{ canPost: boolean; reason: string | null }>({ canPost: true, reason: null });
  const canPost = kind !== 'channel' || channelPosting.canPost;
  const postDisabledReason = channelPosting.reason || 'Posting is disabled in this conversation.';
  const [realtimeSubscriptionVersion, setRealtimeSubscriptionVersion] = useState(0);
  const draftTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const pendingDraftRef = useRef<{ userId: number; rootId: number; body: string; failedSend: FailedSendIntent | null } | null>(null);
  const loadRequestRef = useRef(0);
  const tempMessageIdRef = useRef(0);
  const failedSendRef = useRef<FailedSendIntent | null>(null);
  const draftRef = useRef(draft);
  const userRef = useRef(user);
  const realtimeSubscriptionRef = useRef<CableSubscription | null>(null);
  const typingExpiryTimersRef = useRef(new Map<number, ReturnType<typeof setTimeout>>());
  const typingStopTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const outboundTypingRef = useRef<{ active: boolean; lastSentAt: number } | null>(null);
  useEffect(() => { userRef.current = user; }, [user]);
  const voiceDraft = useVoiceDraft({
    cohortId: conversationCohortId ?? workspaces.find(workspace => workspace.id === authorizedWorkspaceId)?.cohort_id,
    api,
    demo: auth.demo,
    surface: 'thread',
    draft,
    selection,
    disabled: sending || !canPost,
    maxDraftLength: MESSAGE_BODY_LIMIT,
    onDraftChange: (value) => { draftRef.current = value; setDraft(value); },
    onSelectionChange: setSelection,
  });

  const acknowledgeSentReply = useCallback((message: Message) => {
    const intent = failedSendRef.current;
    if (!userId) return false;
    const nextDraft = draftAfterSendConfirmation(draftRef.current, intent, message.client_message_id, message.author.id, userId);
    if (nextDraft === null) return false;

    failedSendRef.current = null;
    if (draftTimerRef.current) clearTimeout(draftTimerRef.current);
    pendingDraftRef.current = null;
    if (!nextDraft) {
      draftRef.current = '';
      setDraft('');
      setAttachments([]);
      void clearThreadDraftAfterSend(userId, rootId);
    } else {
      void saveThreadDraftState(userId, rootId, nextDraft, null).catch(() => undefined);
    }
    return true;
  }, [rootId, userId]);

  const flushPendingDraft = useCallback(() => {
    if (draftTimerRef.current) clearTimeout(draftTimerRef.current);
    const pending = pendingDraftRef.current;
    pendingDraftRef.current = null;
    if (pending) void saveThreadDraftState(pending.userId, pending.rootId, pending.body, pending.failedSend).catch(() => undefined);
  }, []);

  const load = useCallback(async () => {
    const requestId = ++loadRequestRef.current;
    let storedFailedSend: FailedSendIntent | null = null;
    const cached = queryClient.getQueryData<ThreadSnapshot>(threadCacheKey);
    setLoading(true);
    try {
      if (userId && !auth.demo) {
        const storedDraft = await loadStoredThreadDraft(userId, rootId);
        if (requestId !== loadRequestRef.current) return;
        const nextDraft = draftAfterStoredLoad(draftRef.current, storedDraft.body);
        if (nextDraft !== draftRef.current) {
          draftRef.current = nextDraft;
          setDraft(nextDraft);
        }
        storedFailedSend = storedDraft.failedSend;
        failedSendRef.current = storedFailedSend;
      }
      if (!Number.isInteger(workspaceId) || workspaceId <= 0) throw new Error(INCOMPLETE_THREAD_LINK);
      if (auth.demo) {
        if (cached) {
          setRoot(cached.root);
          setReplies(cached.replies);
          setUsers(cached.users);
          setError(null);
          return;
        }
        const conversationMessages = demoMessages[`${kind}:${conversationId}`] || [];
        const demoRoot = conversationMessages.find((message) => message.id === rootId) || conversationMessages[0];
        if (!demoRoot) throw new Error('This demo conversation has no message to open as a thread.');
        const demoReply: Message = {
          ...demoRoot,
          id: 9_001,
          parent_message_id: demoRoot.id,
          body: 'That makes sense. I added the question to my notes for class.',
          mine: false,
          reactions: [],
          read_receipts: undefined,
          author: demoDms[0]?.users.find((member) => member.id !== demoUser.id) || demoRoot.author,
          created_at: new Date(Date.now() - 4 * 60_000).toISOString(),
          updated_at: new Date(Date.now() - 4 * 60_000).toISOString(),
        };
        setRoot(demoRoot);
        setReplies([demoReply]);
        setUsers(demoDms[0]?.users || [demoUser]);
        setError(null);
        return;
      }
      const [result, conversation] = await Promise.all([
        api.messageThread(rootId, { around_message_id: anchorMessageId, message_limit: 80 }),
        kind === 'channel' ? api.channel(conversationId, { message_limit: 1 }) : api.directConversation(conversationId, { message_limit: 1 }),
      ]);
      if (requestId !== loadRequestRef.current) return;
      if (result.root_message.id !== rootId || (kind === 'channel' ? result.root_message.channel_id !== conversationId : result.root_message.direct_conversation_id !== conversationId)) throw new Error('This thread is no longer available.');
      if (anchorMessageId && ![result.root_message, ...result.replies].some((message) => message.id === anchorMessageId)) throw new Error('This message is no longer available.');
      const summary = 'channel' in conversation ? conversation.channel : conversation.direct_conversation;
      if ('channel' in conversation) {
        setChannelPosting({
          canPost: conversation.channel.can_post !== false,
          reason: conversation.channel.post_disabled_reason ?? null,
        });
      } else {
        setChannelPosting({ canPost: true, reason: null });
      }
      setConversationCohortId(summary?.cohort_id ?? null);
      setAuthorizedWorkspaceId(summary.workspace_id);
      setAuthorizedDestinationKey(destinationKey);
      setAuthorized(true);
      setRoot(result.root_message);
      setWindowMeta(result.meta);
      const failedClientMessageId = storedFailedSend?.clientMessageId;
      const confirmedReply = failedClientMessageId
        ? result.replies.find((reply) => reply.client_message_id === failedClientMessageId)
        : undefined;
      if (confirmedReply) acknowledgeSentReply(confirmedReply);
      const currentUser = userRef.current;
      const restoredFailure = !confirmedReply && storedFailedSend && currentUser
        ? failedReplyMessage(result.root_message, currentUser, storedFailedSend)
        : null;
      setReplies(restoredFailure ? sortMessages([...result.replies, restoredFailure]) : result.replies);
      setError(null);
      if ('direct_conversation' in conversation) {
        setUsers(conversation.direct_conversation.users);
      } else {
        void api.workspace(summary.workspace_id).then((workspace) => {
          if (requestId === loadRequestRef.current) setUsers(workspace.workspace.members);
        }).catch(() => undefined);
      }
    } catch (requestError) {
      if (requestId === loadRequestRef.current) setError((requestError as Error).message);
    } finally {
      if (requestId === loadRequestRef.current) setLoading(false);
    }
  }, [acknowledgeSentReply, anchorMessageId, api, auth.demo, conversationId, destinationKey, kind, queryClient, rootId, threadCacheKey, userId, workspaceId]);

  useEffect(() => {
    threadIdentityRef.current = threadIdentity;
    deletedReplyIdsRef.current.clear();
    setSavingAction(false);
    setActionError(null);
    setSelectedMessage(null);
    setEditingAction(null);
  }, [threadIdentity]);

  useEffect(() => {
    queuedReplyIdsRef.current.clear();
    deletedReplyIdsRef.current.clear();
    setQueuedReplyCount(0);
    positionedRef.current = false;
    readerInteractedRef.current = false;
    acknowledgedRef.current = null;
    nearBottomRef.current = !anchorMessageId;
    windowRequestRef.current += 1;
    retryRef.current = null;
    setAuthorized(false);
    setConversationCohortId(null);
    setChannelPosting({ canPost: true, reason: null });
  }, [anchorMessageId, conversationId, kind, rootId]);
  useEffect(() => {
    const destination = `${rootId}:${anchorMessageId || 'latest'}`;
    if (!destinationReady || !authorized || syncedDestinationRef.current === destination || !authorizedWorkspaceId || !workspaces.some((workspace) => workspace.id === authorizedWorkspaceId)) return;
    syncedDestinationRef.current = destination;
    void selectWorkspace(authorizedWorkspaceId);
  }, [anchorMessageId, authorized, authorizedWorkspaceId, destinationReady, rootId, selectWorkspace, workspaces]);
  useEffect(() => {
    const frame = requestAnimationFrame(() => void load());
    return () => {
      cancelAnimationFrame(frame);
      loadRequestRef.current += 1;
      flushPendingDraft();
    };
  }, [flushPendingDraft, load]);
  useEffect(() => {
    if (root?.id === rootId) syncThreadSnapshot(queryClient, threadCacheKey, root, replies, users);
  }, [queryClient, replies, root, rootId, threadCacheKey, users]);
  useEffect(() => {
    if (auth.demo || loading || error) return undefined;
    const typingTimers = typingExpiryTimersRef.current;
    setTypingUsers([]);
    const subscription = subscribeToMessages(api, kind, conversationId, (event: MessageEvent) => {
      if (kind === 'channel' && event.channel) {
        setChannelPosting({
          canPost: event.channel.can_post !== false,
          reason: event.channel.post_disabled_reason ?? null,
        });
      }
      if (event.message.id === rootId) setRoot(event.event === 'deleted' ? null : event.message);
      else if (event.message.parent_message_id === rootId) {
        const timer = typingTimers.get(event.message.author.id);
        if (timer) clearTimeout(timer);
        typingTimers.delete(event.message.author.id);
        setTypingUsers((current) => current.filter((typingUser) => typingUser.id !== event.message.author.id));
        const queued = queuedReplyIdsRef.current;
        const outsideWindow = !loadedReplyIdsRef.current.has(event.message.id) && (windowMetaRef.current?.has_newer || queued.size > 0);
        if (outsideWindow) {
          if (event.event === 'created') queued.add(event.message.id);
          if (event.event === 'deleted') queued.delete(event.message.id);
          setQueuedReplyCount(queued.size);
          if (queued.size) { nearBottomRef.current = false; setShowLatest(true); setHasNewMessages(true); }
          return;
        }
        const skipDeletedReplyDecrement = event.event === 'deleted' && !claimDeletedReplyDecrement(deletedReplyIdsRef.current, event.message.id);
        setReplies((current) => mergeMessageEvent(current, event, skipDeletedReplyDecrement));
        if (event.event === 'deleted' && !skipDeletedReplyDecrement) {
          setRoot((current) => (current && current.id === rootId ? { ...current, reply_count: Math.max(0, (current.reply_count ?? 1) - 1) } : current));
        }
        if (event.event === 'created') {
          acknowledgeSentReply(event.message);
          if (positionedRef.current && !nearBottomRef.current) { setShowLatest(true); setHasNewMessages(true); }
          else if (positionedRef.current) requestAnimationFrame(() => { if (nearBottomRef.current && !windowMetaRef.current?.has_newer && !queuedReplyIdsRef.current.size) listRef.current?.scrollToEnd({ animated: false }); });
        }
      }
    }, (nextStatus) => {
      if (nextStatus === 'connected') {
        outboundTypingRef.current = null;
        setRealtimeSubscriptionVersion((current) => current + 1);
      }
    }, (event: MessageTypingEvent) => {
      if (event.user.id === userId || event.thread_root_id !== rootId) return;
      const existingTimer = typingTimers.get(event.user.id);
      if (existingTimer) clearTimeout(existingTimer);
      typingTimers.delete(event.user.id);
      setTypingUsers((current) => event.active
        ? [...current.filter((typingUser) => typingUser.id !== event.user.id), event.user]
        : current.filter((typingUser) => typingUser.id !== event.user.id));
      if (event.active) {
        typingTimers.set(event.user.id, setTimeout(() => {
          typingTimers.delete(event.user.id);
          setTypingUsers((current) => current.filter((typingUser) => typingUser.id !== event.user.id));
        }, 5_000));
      }
    });
    realtimeSubscriptionRef.current = subscription;
    return () => {
      if (outboundTypingRef.current?.active) subscription.perform('typing', { target_type: kind, target_id: conversationId, thread_root_id: rootId, active: false });
      outboundTypingRef.current = null;
      if (typingStopTimerRef.current) clearTimeout(typingStopTimerRef.current);
      typingStopTimerRef.current = null;
      typingTimers.forEach((timer) => clearTimeout(timer));
      typingTimers.clear();
      realtimeSubscriptionRef.current = null;
      subscription();
    };
  }, [acknowledgeSentReply, api, auth.demo, conversationId, error, kind, loading, rootId, userId]);

  useEffect(() => {
    const subscription = realtimeSubscriptionRef.current;
    const active = canPost && Boolean(draft.trim());
    const previous = outboundTypingRef.current;
    const send = (nextActive: boolean) => subscription?.perform('typing', { target_type: kind, target_id: conversationId, thread_root_id: rootId, active: nextActive }) ?? false;
    if (previous?.active && !active) {
      send(false);
      outboundTypingRef.current = null;
    }
    if (typingStopTimerRef.current) clearTimeout(typingStopTimerRef.current);
    typingStopTimerRef.current = null;
    if (!subscription || !active) return;
    const now = Date.now();
    if (!previous?.active || now - previous.lastSentAt >= 2_000) {
      if (send(true)) outboundTypingRef.current = { active: true, lastSentAt: now };
    }
    typingStopTimerRef.current = setTimeout(() => {
      if (outboundTypingRef.current?.active) send(false);
      outboundTypingRef.current = null;
      typingStopTimerRef.current = null;
    }, 4_000);
  }, [canPost, conversationId, draft, kind, realtimeSubscriptionVersion, rootId]);

  useEffect(() => {
    typingExpiryTimersRef.current.forEach((timer) => clearTimeout(timer));
    typingExpiryTimersRef.current.clear();
    setTypingUsers([]);
  }, [conversationId, kind, rootId]);

  useEffect(() => {
    if (auth.demo || !userId || loading || sending) return;
    if (draftTimerRef.current) clearTimeout(draftTimerRef.current);
    const pending = { userId, rootId, body: draft, failedSend: failedSendRef.current };
    pendingDraftRef.current = pending;
    draftTimerRef.current = setTimeout(() => void saveThreadDraftState(pending.userId, pending.rootId, pending.body, pending.failedSend).then(() => { if (pendingDraftRef.current === pending) pendingDraftRef.current = null; }).catch(() => undefined), 300);
    return () => { if (draftTimerRef.current) clearTimeout(draftTimerRef.current); };
  }, [auth.demo, draft, loading, rootId, sending, userId]);

  const visible = useMemo(() => sortMessages(replies), [replies]);
  const threadItems = useMemo(() => root ? [root, ...visible] : [], [root, visible]);
  const loadPage = async (direction: 'older' | 'newer' | 'latest') => {
    if (auth.demo || loadingPage || !destinationReady) return;
    const generation = ++windowRequestRef.current;
    const destinationRequest = loadRequestRef.current;
    // Paging extends a window without changing the reader's visible position.
    nearBottomRef.current = false;
    retryRef.current = null;
    setLoadingPage(true);
    try {
      const options = direction === 'latest' ? {} : direction === 'older'
        ? { before_message_id: windowMeta?.oldest_message_id ?? undefined }
        : { after_message_id: windowMeta?.newest_message_id ?? undefined };
      const result = await api.messageThread(rootId, { ...options, message_limit: 80 });
      if (generation !== windowRequestRef.current || destinationRequest !== loadRequestRef.current) return;
      result.replies.forEach((reply) => queuedReplyIdsRef.current.delete(reply.id));
      if (direction === 'latest') {
        // Do not discard Cable arrivals newer than this REST snapshot.
        for (const id of queuedReplyIdsRef.current) {
          if (result.meta.newest_message_id !== null && id <= result.meta.newest_message_id) queuedReplyIdsRef.current.delete(id);
        }
      }
      setQueuedReplyCount(queuedReplyIdsRef.current.size);
      setReplies((current) => direction === 'latest' ? result.replies : sortMessages([...new Map([...current, ...result.replies].map((message) => [message.id, message])).values()]));
      setWindowMeta((current) => direction === 'latest' || !current ? result.meta : direction === 'older'
        ? { ...current, oldest_message_id: result.meta.oldest_message_id, has_older: result.meta.has_older }
        : { ...current, newest_message_id: result.meta.newest_message_id, has_newer: result.meta.has_newer });
      if (direction === 'latest') {
        setShowLatest(queuedReplyIdsRef.current.size > 0);
        setHasNewMessages(queuedReplyIdsRef.current.size > 0);
        positionedRef.current = true;
        readerInteractedRef.current = true;
        nearBottomRef.current = !result.meta.has_newer && !queuedReplyIdsRef.current.size;
        retryRef.current = null;
        requestAnimationFrame(() => listRef.current?.scrollToEnd({ animated: false }));
      }
    } catch (requestError) { Alert.alert('Could not load replies', (requestError as Error).message); }
    finally { if (generation === windowRequestRef.current) setLoadingPage(false); }
  };
  const jumpToLatest = () => {
    if (windowMeta?.has_newer || queuedReplyCount) { void loadPage('latest'); return; }
    readerInteractedRef.current = true;
    retryRef.current = null;
    positionedRef.current = true;
    nearBottomRef.current = true;
    setShowLatest(false);
    setHasNewMessages(false);
    listRef.current?.scrollToEnd({ animated: false });
  };
  const followLayout = useCallback(() => {
    if (!destinationReady || !nearBottomRef.current || windowMetaRef.current?.has_newer || queuedReplyIdsRef.current.size) return;
    requestAnimationFrame(() => { if (nearBottomRef.current && !windowMetaRef.current?.has_newer && !queuedReplyIdsRef.current.size) listRef.current?.scrollToEnd({ animated: false }); });
  }, [destinationReady]);
  useEffect(() => {
    const events = ['keyboardDidShow', 'keyboardDidHide', 'keyboardDidChangeFrame'] as const;
    const listeners = events.map((event) => Keyboard.addListener(event, followLayout));
    return () => listeners.forEach((listener) => listener.remove());
  }, [followLayout]);
  const positionThread = () => {
    if (!destinationReady) return;
    if (nearBottomRef.current) { positionedRef.current = true; followLayout(); return; }
    if (positionedRef.current) return;
    if (anchorMessageId) {
      const index = threadItems.findIndex((message) => message.id === anchorMessageId);
      if (index < 0) return;
      positionedRef.current = true;
      retryRef.current = { index, attempts: 0 };
      requestAnimationFrame(() => listRef.current?.scrollToIndex({ index, animated: false, viewPosition: 0.5 }));
    } else { positionedRef.current = true; followLayout(); }
  };
  const viewableHandlerRef = useRef<(items: { item: Message; isViewable: boolean }[]) => void>(() => {});
  viewableHandlerRef.current = (items) => {
    if (auth.demo || !destinationReady || !authorized || !focusedRef.current || AppState.currentState !== 'active' || reactionDetails || imagePreview || authorContext || selectedMessage || editingAction) return;
    const displayed = items.filter((item) => item.isViewable).map((item) => item.item);
    const message = anchorMessageId && !readerInteractedRef.current
      ? displayed.find((item) => item.id === anchorMessageId)
      : sortMessages(displayed.filter((item) => item.id > 0)).at(-1);
    const acknowledged = acknowledgedRef.current;
    if (message && (!acknowledged || message.created_at > acknowledged.created_at || (message.created_at === acknowledged.created_at && message.id > acknowledged.id))) {
      acknowledgedRef.current = message;
      void api.markRead(kind, conversationId, message.id).then(() => {
        refreshUnreadCaches(queryClient, userId);
      }).catch(() => { if (acknowledgedRef.current === message) acknowledgedRef.current = acknowledged; });
    }
  };
  const onViewableItemsChanged = useRef(({ viewableItems }: { viewableItems: { item: Message; isViewable: boolean }[] }) => viewableHandlerRef.current(viewableItems)).current;
  const preparedEditBody = messageBodyForSend(editBody);
  const preparedDraft = messageBodyForSend(draft);
  const draftWithinLimit = messageBodyWithinLimit(preparedDraft);
  const reactionDetailsMessage = reactionDetails
    ? reactionDetails.messageId === root?.id ? root : replies.find((message) => message.id === reactionDetails.messageId) || null
    : null;
  const mentionTrigger = mentionTriggerAt(draft, selection.start);
  const suggestions = mentionTrigger ? mentionSuggestions(users.filter(person => person.id !== user?.id), mentionTrigger.query) : [];
  const pickAttachment = async (photo: boolean) => {
    try {
      const result = photo ? await ImagePicker.launchImageLibraryAsync({ allowsMultipleSelection: true }) : await DocumentPicker.getDocumentAsync({ multiple: true, copyToCacheDirectory: true });
      if (result.canceled) return;
      const picked = result.assets.map(asset => 'name' in asset ? pendingAttachment(asset) : pendingAttachment({ uri: asset.uri, name: asset.fileName, size: asset.fileSize, mimeType: asset.mimeType }));
      setAttachments(current => [...current, ...picked].slice(0, 10));
    } catch (error) {
      Alert.alert('Could not attach file', (error as Error).message);
    }
  };

  const send = async (retryMessage?: Message) => {
    const pending = retryMessage?.client_pending_attachments ?? (retryMessage ? [] : attachments);
    const uploaded = [...(retryMessage?.client_uploads ?? [])];
    const body = retryMessage ? retryMessage.body.trim() : messageBodyForSend(draft);
    if (!canPost || !destinationReady || !root || root.id !== rootId || !user || (!body && !pending.length) || sending) return;
    if (!messageBodyWithinLimit(body)) {
      if (retryMessage) Alert.alert('Reply is too long to send', `Shorten this reply to ${MESSAGE_BODY_LIMIT.toLocaleString()} characters, then send it again.`);
      return;
    }
    const retryIntent = retryMessage?.client_message_id
      ? { body, clientMessageId: retryMessage.client_message_id }
      : null;
    const clientMessageId = clientMessageIdForSend(body, retryIntent);
    const intent = { body, clientMessageId };
    const optimisticId = retryMessage?.id || --tempMessageIdRef.current;
    const optimistic = retryMessage || {
      ...pendingReplyMessage(root, user, optimisticId, intent),
      client_pending_attachments: pending,
      attachments: pending.map((item, index) => ({ id: -(index + 1), filename: item.filename, content_type: item.content_type, byte_size: item.byte_size, image: item.image, url: item.uri })),
    };
    setSending(true);
    failedSendRef.current = intent;
    if (draftTimerRef.current) clearTimeout(draftTimerRef.current);
    pendingDraftRef.current = null;
    if (!retryMessage) {
      draftRef.current = '';
      setDraft('');
      setAttachments([]);
    }
    if (userId && !auth.demo) void saveThreadDraftState(userId, rootId, draftRef.current, intent).catch(() => undefined);
    setReplies((current) => sortMessages([
      ...current.filter((message) => message.id !== optimisticId),
      { ...optimistic, client_message_id: clientMessageId, client_status: 'sending', client_error: undefined },
    ]));
    try {
      if (auth.demo) {
        setReplies((current) => current.map((message) => message.id === optimisticId ? { ...message, client_status: undefined } : message));
        failedSendRef.current = null;
        requestAnimationFrame(() => listRef.current?.scrollToEnd({ animated: true }));
        if (!retryMessage) voiceDraft.markSent(body);
        return;
      }
      for (const attachment of pending.slice(uploaded.length)) {
        uploaded.push(await uploadAttachment(api, kind, conversationId, attachment, () => undefined));
      }
      const result = await api.sendMessage(kind, conversationId, { body, parent_message_id: rootId, client_message_id: clientMessageId, mention_user_ids: resolveMentionUserIds(body, users), attachments: uploaded, send_push: true });
      const historical = windowMetaRef.current?.has_newer || queuedReplyIdsRef.current.size > 0;
      if (historical) {
        queuedReplyIdsRef.current.add(result.message.id);
        setQueuedReplyCount(queuedReplyIdsRef.current.size);
        setShowLatest(true);
        setReplies((current) => current.filter((message) => message.id !== optimisticId));
      } else setReplies((current) => reconcileOptimistic(current, optimisticId, result.message));
      acknowledgeSentReply(result.message);
      if (!retryMessage) voiceDraft.markSent(body);
      if (!historical) requestAnimationFrame(() => listRef.current?.scrollToEnd({ animated: true }));
    } catch (requestError) {
      if (failedSendRef.current?.clientMessageId !== clientMessageId) return;
      setReplies((current) => markOptimisticFailed(current, { ...optimistic, client_uploads: uploaded }, (requestError as Error).message));
      if (userId && !auth.demo) await saveThreadDraftState(userId, rootId, draftRef.current, intent).catch(() => undefined);
      Alert.alert('Reply not sent', (requestError as Error).message, [{ text: 'Keep for retry' }]);
    }
    finally { setSending(false); }
  };

  const toggleReaction = async (message: Message, value: string) => {
    if (auth.demo) {
      const actor = user || demoUser;
      if (message.id === rootId) setRoot((current) => current ? toggleOwnReaction(current, value, actor) : current);
      else setReplies((current) => current.map((item) => item.id === message.id ? toggleOwnReaction(item, value, actor) : item));
      return;
    }
    try { const remove = Boolean(message.reactions.find((reaction) => reaction.emoji === value)?.reacted); const result = await api.react(message.id, value, remove); if (message.id === rootId) setRoot(result.message); else setReplies((current) => current.map((item) => item.id === message.id ? result.message : item)); }
    catch (requestError) { Alert.alert('Could not update reaction', (requestError as Error).message); }
  };

  const reportMessage = async (message: Message) => {
    try { if (!auth.demo) await api.reportContent({ message_id: message.id, reason: 'inappropriate_content' }); Alert.alert('Report received', `Thank you. ${brand.schoolShortName} staff will review it.`); }
    catch (requestError) { Alert.alert('Could not send report', (requestError as Error).message); }
  };

  const blockUser = async (message: Message) => {
    try { if (!auth.demo) await api.blockUser(message.author.id); Alert.alert('User blocked', `You can unblock ${message.author.full_name} from your profile.`); router.back(); }
    catch (requestError) { Alert.alert('Could not block user', (requestError as Error).message); }
  };

  const applyActionMessage = (message: Message) => {
    if (message.id === rootId) setRoot(message);
    else setReplies((current) => current.map((item) => item.id === message.id ? message : item));
  };
  const updateAction = async (action: () => Promise<{ message: Message }>) => {
    const initiatingIdentity = threadIdentity;
    setSavingAction(true); setActionError(null);
    try {
      const updated = (await action()).message;
      if (threadIdentityRef.current !== initiatingIdentity) return;
      applyActionMessage(updated);
      setEditingAction(null);
      setSelectedMessage(null);
    }
    catch (error) { if (threadIdentityRef.current === initiatingIdentity) setActionError((error as Error).message); }
    finally { if (threadIdentityRef.current === initiatingIdentity) setSavingAction(false); }
  };
  const messageActions = selectedMessage ? (() => {
    const message = selectedMessage;
    const close = () => setSelectedMessage(null);
    const actions: { label: string; onPress: () => void; destructive?: boolean }[] = [];
    if (user?.is_staff && message.author.role === 'student') actions.push({ label: 'View student', onPress: () => { close(); setAuthorContext(message.author); } });
    if (message.body && !message.blocked) actions.push({ label: 'Copy message', onPress: () => { void Clipboard.setStringAsync(message.body); close(); } });
    // The reply's web address (L-5.2): web Messages opens the thread at it, for anyone who can read the conversation.
    const link = messagePermalink(kind, conversationId, message.id);
    if (link) actions.push({ label: 'Copy link to message', onPress: () => { close(); void Clipboard.setStringAsync(link).then(() => haptic('success'), () => Alert.alert('Could not copy the link', 'Try again.')); } });
    if (user?.is_staff && message.id > 0) actions.push({ label: message.pinned_at ? 'Unpin message' : 'Pin message', onPress: () => void updateAction(() => api.pinMessage(message.id, Boolean(message.pinned_at))) });
    if (message.mine && message.id > 0) {
      if (canPost && !message.deleted_at) actions.push({ label: 'Edit message', onPress: () => { close(); setActionError(null); setEditingAction(message); setEditBody(message.body); } });
      actions.push({ label: 'Delete message', destructive: true, onPress: () => { close(); const initiatingIdentity = threadIdentity; const initiatingRootId = rootId; Alert.alert('Delete message?', 'This message will be removed for everyone.', [{ text: 'Cancel', style: 'cancel' }, { text: 'Delete', style: 'destructive', onPress: () => void (async () => { if (threadIdentityRef.current !== initiatingIdentity) return; setSavingAction(true); setActionError(null); try { if (!auth.demo) await api.deleteMessage(message.id); if (threadIdentityRef.current !== initiatingIdentity) return; if (message.id === initiatingRootId) { setRoot((current) => (current?.id === initiatingRootId ? null : current)); } else { const skipDecrement = !claimDeletedReplyDecrement(deletedReplyIdsRef.current, message.id); setReplies((current) => current.filter((item) => item.id !== message.id)); if (!skipDecrement) setRoot((current) => (current && current.id === initiatingRootId ? { ...current, reply_count: Math.max(0, (current.reply_count ?? 1) - 1) } : current)); } setSelectedMessage(null); } catch (err) { if (threadIdentityRef.current === initiatingIdentity) setActionError((err as Error).message); } finally { if (threadIdentityRef.current === initiatingIdentity) setSavingAction(false); } })() }]); } });
    }
    if (!message.mine && message.id > 0) {
      actions.push({ label: 'Report message', onPress: () => { close(); void reportMessage(message); } });
      actions.push({ label: `Report ${message.author.full_name}`, onPress: () => { close(); void api.reportContent({ reported_user_id: message.author.id, reason: 'safety_concern' }).then(() => Alert.alert('Report received', `${brand.schoolShortName} staff will review it.`)).catch((error: Error) => Alert.alert('Could not send report', error.message)); } });
      if (!message.blocked) actions.push({ label: `Block ${message.author.full_name}`, destructive: true, onPress: () => { close(); Alert.alert('Block this user?', 'Their messages will be hidden. You can unblock them from your profile.', [{ text: 'Cancel', style: 'cancel' }, { text: 'Block', style: 'destructive', onPress: () => void blockUser(message) }]); } });
    }
    return actions;
  })() : [];

  return <SafeAreaView edges={['top', 'bottom']} style={styles.safe}><KeyboardAvoidingView behavior={Platform.OS === 'ios' ? 'padding' : undefined} keyboardVerticalOffset={maintenanceBannerHeight} style={styles.safe}>
    <View style={styles.header}><BackButton style={styles.back} /><View><Text maxFontSizeMultiplier={fontScaleLimits.title} style={styles.title}>Thread</Text><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.subtitle}>{root?.reply_count ?? replies.length} {(root?.reply_count ?? replies.length) === 1 ? 'reply' : 'replies'}</Text></View></View>
    {!error && (!destinationReady || (loading && !root)) ? <LoadingState label="Loading thread" /> : error || !root ? <ErrorState message={error || 'This thread is no longer available.'} {...(error === INCOMPLETE_THREAD_LINK ? { retryLabel: 'Go to Messages', retry: () => router.replace('/messages') } : { retry: () => void load() })} /> : <>
      <FlatList ref={listRef} style={styles.messageList} data={threadItems}
        onContentSizeChange={positionThread}
        onLayout={positionThread}
        maintainVisibleContentPosition={{ minIndexForVisible: 0 }}
        ListHeaderComponent={windowMeta?.has_older ? <Button variant="secondary" disabled={loadingPage} onPress={() => void loadPage('older')}>Load earlier replies</Button> : null}
        onViewableItemsChanged={onViewableItemsChanged}
        onScrollBeginDrag={() => { readerInteractedRef.current = true; draggingRef.current = true; retryRef.current = null; nearBottomRef.current = false; }}
        onScrollEndDrag={() => { draggingRef.current = false; }}
        onMomentumScrollBegin={() => { draggingRef.current = true; }}
        onMomentumScrollEnd={() => { draggingRef.current = false; }}
        onScroll={(event) => {
          const { contentOffset, contentSize, layoutMeasurement } = event.nativeEvent;
          if (!draggingRef.current) return;
          nearBottomRef.current = contentSize.height - contentOffset.y - layoutMeasurement.height < 96 && !windowMeta?.has_newer && !queuedReplyCount;
          setShowLatest(!nearBottomRef.current);
          if (nearBottomRef.current) setHasNewMessages(false);
        }}
        onScrollToIndexFailed={({ index, averageItemLength }) => {
          const retry = retryRef.current;
          if (!retry || retry.index !== index || retry.attempts >= 5) return;
          retry.attempts += 1;
          listRef.current?.scrollToOffset({ offset: Math.max(0, index * averageItemLength), animated: false });
          setTimeout(() => { if (retryRef.current === retry) listRef.current?.scrollToIndex({ index, animated: false, viewPosition: 0.5 }); }, 120);
        }} keyExtractor={(message) => String(message.id)} keyboardDismissMode={Platform.OS === 'ios' ? 'interactive' : 'on-drag'} keyboardShouldPersistTaps="handled" contentContainerStyle={styles.list} renderItem={({ item, index }) => <View testID={`thread-message-${item.id}`} style={[item.id === rootId && styles.root, item.id === anchorMessageId && styles.targetMessage]}>{index === 1 && <View style={styles.divider}><Text style={styles.dividerText}>REPLIES</Text><View style={styles.line} /></View>}<MessageBubble workspaceId={authorizedWorkspaceId} cohortId={workspaces.find(workspace => workspace.id === authorizedWorkspaceId)?.cohort_id} message={item} showAuthor={!threadItems[index - 1] || threadItems[index - 1].author.id !== item.author.id} mentionUsers={users} onOpenAuthor={setAuthorContext} onLongPress={(message) => { if (message.id > 0) { setActionError(null); setSelectedMessage(message); } }} onToggleReaction={(message, value) => void toggleReaction(message, value)} onOpenReaction={(message, value) => setReactionDetails({ messageId: message.id, emoji: value })} onOpenImage={(attachment, images) => setImagePreview({ attachments: images, attachmentId: attachment.id })} onRetry={(message) => void send(message)} /></View>} ListFooterComponent={windowMeta?.has_newer ? <Button variant="secondary" disabled={loadingPage} onPress={() => void loadPage('newer')}>Load newer replies</Button> : !visible.length ? <Text maxFontSizeMultiplier={fontScaleLimits.content} style={styles.empty}>Start a focused conversation about this message.</Text> : null} />
    </>}
    {showLatest && <Button variant="secondary" accessibilityLabel="Jump to latest message" onPress={jumpToLatest}><ChevronDown color={c.text.strong} size={17} /><Text style={styles.subtitle}>{queuedReplyCount ? `New replies (${queuedReplyCount})` : hasNewMessages ? 'New messages' : 'Jump to latest'}</Text></Button>}
    {canPost ? <>
      <VoiceDraftPanel enabled={voiceDraft.enabled} state={voiceDraft.state} durationMillis={voiceDraft.durationMillis} maxDurationSeconds={voiceDraft.maxDurationSeconds} metering={voiceDraft.metering} error={voiceDraft.error} notice={voiceDraft.notice} hasReview={Boolean(voiceDraft.review)} hasRecording={voiceDraft.hasRecording} onStop={() => void voiceDraft.stop()} onCancel={() => void voiceDraft.cancel()} onRetry={voiceDraft.retry} onRecordAgain={() => void voiceDraft.recordAgain()} onRestore={voiceDraft.restore} onDismiss={voiceDraft.dismissReview} />
      <TypingIndicator users={typingUsers} />
      <ComposerLimitNotice value={preparedDraft} />
      {mentionTrigger && suggestions.map(person => <Button key={person.id} variant="quiet" label={person.full_name} onPress={() => {
        const next = insertMention(draft, mentionTrigger, person);
        if (!messageBodyWithinLimit(next.value)) return;
        draftRef.current = next.value;
        setDraft(next.value);
        setSelection({ start: next.cursor, end: next.cursor });
        inputRef.current?.focus();
      }} />)}
      {!!attachments.length && (
        <ScrollView horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled" contentContainerStyle={styles.attachmentTray}>
          {attachments.map((item) => (
            <View key={item.local_id} style={styles.pendingAttachment}>
              {item.image && item.uri ? (
                <Image source={{ uri: item.uri }} resizeMode="cover" accessibilityIgnoresInvertColors style={styles.pendingThumb} />
              ) : (
                <View style={styles.pendingFileBadge}><Paperclip color={c.text.body} size={15} /></View>
              )}
              <View style={styles.pendingCopy}>
                <Text numberOfLines={1} style={styles.pendingName}>{item.filename}</Text>
                <Text style={styles.pendingStatus}>Ready to send</Text>
              </View>
              <Pressable accessibilityRole="button" accessibilityLabel={`Remove ${item.filename}`} disabled={sending} onPress={() => setAttachments(current => current.filter(attachment => attachment.local_id !== item.local_id))} style={styles.removeAttachment}><X color={c.text.body} size={14} /></Pressable>
            </View>
          ))}
        </ScrollView>
      )}
      <MessageFormattingToolbar value={draft} selection={selection} mentionUsers={users} visible={formattingExpanded} disabled={sending} onChange={(value) => { draftRef.current = value; setDraft(value); }} onSelectionChange={setSelection} onComposerFocus={() => inputRef.current?.focus()} onLimitExceeded={() => Alert.alert('Draft is too long', `This formatting would exceed the ${MESSAGE_BODY_LIMIT.toLocaleString()}-character limit.`)} />
      <View style={styles.composer}>

        {composerToolsExpanded && <View style={styles.composerActions}><FormattingToggleButton expanded={formattingExpanded} disabled={sending} onPress={() => setFormattingExpanded((current) => !current)} /><VoiceDraftButton enabled={voiceDraft.enabled} state={voiceDraft.state} disabled={sending} onPress={() => void voiceDraft.start()} /></View>}
            <View style={styles.composerActions}><Pressable accessibilityRole="button" accessibilityLabel="Composer options" accessibilityState={{ expanded: composerToolsExpanded }} onPress={() => setComposerToolsExpanded(!composerToolsExpanded)} style={styles.composerOptions}><MoreHorizontal color={c.text.body} size={20} /></Pressable><Pressable accessibilityRole="button" accessibilityLabel="Attach" disabled={sending} style={styles.composerOptions} onPress={() => Alert.alert('Add an attachment', undefined, [
              { text: 'Photo library', onPress: () => void pickAttachment(true) }, { text: 'Choose a file', onPress: () => void pickAttachment(false) }, { text: 'Cancel', style: 'cancel' },
            ])}><Paperclip color={c.text.body} size={19} /></Pressable><TextInput keyboardAppearance={scheme} ref={inputRef} maxFontSizeMultiplier={fontScaleLimits.content} accessibilityLabel="Reply to thread" value={draft} selection={selection} onSelectionChange={(event) => setSelection(event.nativeEvent.selection)} onChangeText={(value) => { const listEdit = applyMarkdownListEnter(draftRef.current, value, selection); const nextValue = listEdit ? listEdit.value : value; if (messageBodyChangeAllowed(draftRef.current, nextValue)) { draftRef.current = nextValue; setDraft(nextValue); if (listEdit) setSelection({ start: listEdit.cursor, end: listEdit.cursor }); } }} placeholder="Reply to thread" placeholderTextColor={c.text.muted} multiline {...composerInputBehavior(draft, selection)} style={styles.input} /><Button variant="primary" accessibilityRole="button" accessibilityLabel="Send reply" disabled={!destinationReady || (!draft.trim() && !attachments.length) || !draftWithinLimit || sending} onPress={() => void send()} style={[styles.send, ((!draft.trim() && !attachments.length) || !draftWithinLimit || sending) && styles.disabled]}><Send color={c.text.onAction} size={19} /></Button></View>
      </View>
    </> : (
      <View accessible accessibilityRole="text" accessibilityLiveRegion="polite" testID="thread-readonly-notice" style={styles.readOnlyNotice}>
        <Lock color={c.text.body} size={16} />
        <Text maxFontSizeMultiplier={fontScaleLimits.content} style={styles.readOnlyNoticeText}>{postDisabledReason}</Text>
      </View>
    )}
    {actionError && !editingAction && <Text accessibilityRole="alert" style={styles.actionError}>{actionError}</Text>}
    <MessageActionsSheet message={selectedMessage} onClose={() => setSelectedMessage(null)} onReact={(message, value) => void toggleReaction(message, value)} canReact={canPost} actions={messageActions} busy={savingAction} error={actionError} />
    <Modal visible={Boolean(editingAction)} animationType="slide" onRequestClose={() => { if (!savingAction) setEditingAction(null); }}><SafeAreaView edges={['top', 'bottom']} style={styles.safe}><KeyboardAvoidingView behavior={Platform.OS === 'ios' ? 'padding' : undefined} style={styles.safe}><ScrollView ref={editScrollRef} contentContainerStyle={styles.actionEdit} keyboardShouldPersistTaps="handled" {...editKeyboardSpace.scrollProps}><Text accessibilityRole="header" numberOfLines={2} maxFontSizeMultiplier={fontScaleLimits.title} style={styles.title}>Edit message</Text><TextInput {...editKeyboardSpace.inputProps} keyboardAppearance={scheme} accessibilityLabel="Edit thread message" multiline value={editBody} onChangeText={setEditBody} style={styles.actionInput} />{actionError && <Text accessibilityRole="alert" style={styles.actionError}>{actionError}</Text>}<Button disabled={savingAction || !editBody.trim() || !messageBodyWithinLimit(preparedEditBody)} onPress={() => { if (editingAction) void updateAction(() => api.updateMessage(editingAction.id, preparedEditBody, resolveMentionUserIds(preparedEditBody, users, editingAction.mention_user_ids))); }}>Save edit</Button><Button variant="secondary" disabled={savingAction} onPress={() => setEditingAction(null)}>Cancel</Button></ScrollView></KeyboardAvoidingView></SafeAreaView></Modal>
    {authorContext && <MessageAuthorContext workspaceId={authorizedWorkspaceId} author={authorContext} cohortId={workspaces.find((workspace) => workspace.id === authorizedWorkspaceId)?.cohort_id} onClose={() => setAuthorContext(null)} />}
    <ReactionDetailsSheet key={reactionDetails ? `${reactionDetails.messageId}-${reactionDetails.emoji}` : 'closed-reactions'} initialEmoji={reactionDetails?.emoji || null} message={reactionDetailsMessage} onClose={() => setReactionDetails(null)} onToggle={async (message, value) => { await toggleReaction(message, value); }} />
    <ImagePreview key={imagePreview?.attachmentId ?? 'closed-preview'} attachments={imagePreview?.attachments || []} initialAttachmentId={imagePreview?.attachmentId || null} onClose={() => setImagePreview(null)} />
  </KeyboardAvoidingView></SafeAreaView>;
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  targetMessage: { backgroundColor: c.status.info.bg, borderRadius: 12 },
  actionError: { color: c.status.danger.fg, padding: 12, fontFamily: fonts.medium },
  actionEdit: { padding: 16, gap: 12 },
  actionInput: { minHeight: 120, color: c.text.strong, backgroundColor: c.surface.sunken, padding: 12, fontSize: 16, borderRadius: 12 },
  composerOptions: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },
  safe: { flex: 1, backgroundColor: c.surface.page }, header: { minHeight: 56, paddingVertical: 4, paddingHorizontal: 12, flexDirection: 'row', alignItems: 'center', gap: 8, borderBottomWidth: StyleSheet.hairlineWidth, borderBottomColor: c.border.subtle, backgroundColor: c.surface.raised }, back: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' }, title: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 17 }, subtitle: { color: c.text.muted, fontFamily: fonts.medium, fontSize: 12, marginTop: 2 }, messageList: { flex: 1, minHeight: 0 }, root: { paddingTop: 18 }, divider: { flexDirection: 'row', alignItems: 'center', gap: 10, paddingHorizontal: 2, marginVertical: 12 }, dividerText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1.2 }, line: { flex: 1, height: StyleSheet.hairlineWidth, backgroundColor: c.border.subtle }, list: { paddingHorizontal: 14, paddingBottom: 24, flexGrow: 1 }, empty: { color: c.text.body, fontFamily: fonts.regular, fontSize: 13, textAlign: 'center', paddingHorizontal: 40, paddingTop: 50 }, attachmentTray: { paddingHorizontal: 12, paddingVertical: 8, gap: 8, backgroundColor: c.surface.raised }, pendingAttachment: { width: 224, minHeight: 56, borderRadius: 14, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.sunken, paddingLeft: 6, flexDirection: 'row', alignItems: 'center', gap: 8 }, pendingThumb: { width: 44, height: 44, borderRadius: 10, backgroundColor: c.surface.raised }, pendingFileBadge: { width: 36, height: 36, borderRadius: 10, backgroundColor: c.surface.raised, alignItems: 'center', justifyContent: 'center', marginLeft: 4 }, pendingCopy: { flex: 1, minWidth: 0 }, pendingName: { color: c.text.strong, fontFamily: fonts.semibold, fontSize: 12 }, pendingStatus: { color: c.text.muted, fontFamily: fonts.medium, fontSize: 12, marginTop: 2 }, removeAttachment: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' }, composer: { paddingHorizontal: 14, paddingVertical: 9, gap: 4, backgroundColor: c.surface.raised, borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: c.border.subtle }, readOnlyNotice: { minHeight: 48, flexDirection: 'row', alignItems: 'center', gap: 10, paddingHorizontal: 16, paddingVertical: 12, borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: c.border.subtle, backgroundColor: c.surface.sunken }, readOnlyNoticeText: { flex: 1, color: c.text.body, fontFamily: fonts.medium, fontSize: 13, lineHeight: 19 }, composerActions: { minHeight: 46, flexDirection: 'row', alignItems: 'center', gap: 4 }, composerSpacer: { flex: 1 }, input: { flex: 1, minHeight: 46, maxHeight: 120, borderRadius: 17, backgroundColor: c.surface.page, borderWidth: 1, borderColor: c.border.subtle, color: c.text.strong, fontFamily: fonts.regular, fontSize: 14, paddingHorizontal: 14, paddingTop: 12, paddingBottom: 11 }, send: { width: 46, height: 46, borderRadius: 16,  alignItems: 'center', justifyContent: 'center' }, disabled: { opacity: 0.38 },
}));
