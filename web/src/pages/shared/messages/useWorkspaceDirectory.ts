import { useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState, useTransition, type FormEvent } from 'react';
import type { useCohortContext } from '../../../contexts/CohortContext';
import { api } from '../../../lib/api';
import { initialScopedWorkspaceId, resolveTargetWorkspaceSync, shouldKeepMessageTarget, workspaceIdForCohort } from '../../../lib/cohortScope';
import { ConversationSummaryFreshness } from '../../../lib/conversationSummaryFreshness';
import { recentConversations } from '../../../lib/messagingPresentation';
import { conversationAttentionCount, subscribeUnreadRefresh } from '../../../lib/unread';
import type { MessageView as ChannelMessage, ChannelMessageEvent, ChannelSummary, DirectConversationSummary, User, DirectoryUserSummary as UserSummary, WorkspaceDetail, WorkspaceSummary } from '../../../types/api';
import { initialMessageTarget, latestMessageFrom } from './helpers';
import { buildMentionPatterns } from './mentions';
import type { ConversationState } from './useConversationState';
import type { MessagesRoute } from './useMessagesRoute';
import { useDirectRecipients } from './useDirectRecipients';

type Toast = { success: (message: string) => void; error: (message: string) => void }
type Cohorts = Pick<ReturnType<typeof useCohortContext>, 'loading' | 'selectedCohortId' | 'setSelectedCohort'>
type DirectoryConversation = Pick<ConversationState, 'selectedTarget' | 'setSelectedTarget' | 'setMessages' | 'selectTarget' | 'clearConversation'>

/**
 * Workspaces, channels, direct messages and people: the lists, their unread
 * summaries, which workspace is open (kept in step with the selected cohort),
 * and the dialogs that create channels, workspaces, members and DMs.
 */
export function useWorkspaceDirectory(
  user: User | null,
  toast: Toast,
  { loading: cohortsLoading, selectedCohortId: contextCohortId, setSelectedCohort }: Cohorts,
  { channelId, dmId, navigate, allWorkspacesRequested, bareInboxEntry, locationState, locationSearch, requestedWorkspaceId, requestedCohortId, requestedStudentId }: Pick<MessagesRoute, 'channelId' | 'dmId' | 'navigate' | 'allWorkspacesRequested' | 'bareInboxEntry' | 'locationState' | 'locationSearch' | 'requestedWorkspaceId' | 'requestedCohortId' | 'requestedStudentId'>,
  { selectedTarget, setSelectedTarget, setMessages, selectTarget, clearConversation }: DirectoryConversation,
) {
  const selectedCohortId = requestedCohortId ?? contextCohortId
  const scopedCohortId = allWorkspacesRequested ? undefined : requestedCohortId
  const isStaff = Boolean(user?.is_staff)
  const isAdmin = Boolean(user?.is_admin)
  const summaryFreshness = useRef(new ConversationSummaryFreshness()).current
  const [channels, setChannels] = useState<ChannelSummary[]>([])
  const [directConversations, setDirectConversations] = useState<DirectConversationSummary[]>([])
  const [workspaces, setWorkspaces] = useState<WorkspaceSummary[]>([])
  const [workspaceDetail, setWorkspaceDetail] = useState<WorkspaceDetail | null>(null)
  const [allUsers, setAllUsers] = useState<UserSummary[]>([])
  const [selectedWorkspaceId, setSelectedWorkspaceId] = useState<number | null>(null)
  const listRequestRef = useRef(0)
  const selectInitialTargetRef = useRef(false)
  const [loading, setLoading] = useState(true)
  const [creatingChannel, setCreatingChannel] = useState(false)
  const [creatingWorkspace, setCreatingWorkspace] = useState(false)
  const [showChannelForm, setShowChannelForm] = useState(false)
  const [showDmFormState, setShowDmFormState] = useState(false)
  const [dmWorkspaceId, setDmWorkspaceId] = useState<number | null>(null)
  const [showWorkspaceForm, setShowWorkspaceForm] = useState(false)
  const [showWorkspaceSwitcher, setShowWorkspaceSwitcher] = useState(false)
  const [showWorkspaceMembersState, setShowWorkspaceMembersState] = useState(false)
  const [membersWorkspaceId, setMembersWorkspaceId] = useState<number | null>(null)
  const [managedWorkspaceDetail, setManagedWorkspaceDetail] = useState<WorkspaceDetail | null>(null)
  const [membersWorkspaceStatus, setMembersWorkspaceStatus] = useState<'idle' | 'loading' | 'ready' | 'error'>('idle')
  const [membersWorkspaceRetryKey, setMembersWorkspaceRetryKey] = useState(0)
  const [workspaceError, setWorkspaceError] = useState('')
  const [channelError, setChannelError] = useState('')
  const [memberToAddId, setMemberToAddId] = useState('')
  const [isNavigationPending, startNavigationTransition] = useTransition()
  const [workspaceForm, setWorkspaceForm] = useState({
    name: '',
    description: '',
  })
  const [channelForm, setChannelForm] = useState({
    workspace_id: '',
    name: '',
    description: '',
    visibility: 'cohort',
  })
  const lastAppliedCohortWorkspaceRef = useRef<string | null | undefined>(undefined)
  const pendingWorkspaceTargetIdRef = useRef<number | null>(null)
  const preserveRoutedWorkspaceRef = useRef(Boolean(requestedWorkspaceId || channelId || dmId))

  const selectedChannel = useMemo(
    () => selectedTarget?.type === 'channel' ? channels.find((channel) => channel.id === selectedTarget.id) || null : null,
    [channels, selectedTarget],
  )

  const selectedDm = useMemo(
    () => selectedTarget?.type === 'dm' ? directConversations.find((conversation) => conversation.id === selectedTarget.id) || null : null,
    [directConversations, selectedTarget],
  )

  const selectedDmStudent = useMemo(() => {
    if (!isStaff || !selectedDm?.cohort_id) return null
    const students = selectedDm.users.filter((member) => member.id !== user?.id && !member.is_staff)
    return students.length === 1 ? students[0] : null
  }, [isStaff, selectedDm, user?.id])

  const selected = selectedChannel || selectedDm
  const selectedLabel = selectedChannel ? `#${selectedChannel.name}` : selectedDm?.title || 'Messages'
  const selectedMuted = Boolean(selected?.muted)

  const showingAllWorkspaces = allWorkspacesRequested && workspaces.length > 1
  const listedWorkspaceId = showingAllWorkspaces ? null : selectedWorkspaceId

  const visibleChannels = useMemo(
    () => listedWorkspaceId ? channels.filter((channel) => channel.workspace_id === listedWorkspaceId) : channels,
    [channels, listedWorkspaceId],
  )

  const visibleDms = useMemo(
    () => listedWorkspaceId ? directConversations.filter((conversation) => conversation.workspace_id === listedWorkspaceId) : directConversations,
    [directConversations, listedWorkspaceId],
  )
  const recent = useMemo(() => recentConversations(visibleChannels, visibleDms), [visibleChannels, visibleDms])

  const selectedWorkspace = workspaces.find((workspace) => workspace.id === selectedWorkspaceId)
  const canManageChannels = isStaff && (isAdmin || selectedWorkspace?.workspace_type === 'cohort')
  const manageableWorkspaces = useMemo(
    () => isAdmin ? workspaces.filter((workspace) => workspace.can_manage && workspace.workspace_type === 'community') : [],
    [isAdmin, workspaces],
  )
  const activeDmWorkspaceId = showingAllWorkspaces ? dmWorkspaceId : selectedWorkspaceId
  const dmWorkspace = workspaces.find((workspace) => workspace.id === activeDmWorkspaceId) || null
  const activeMembersWorkspaceId = showingAllWorkspaces ? membersWorkspaceId : (membersWorkspaceId ?? selectedWorkspaceId)
  const activeMembersDetail = activeMembersWorkspaceId === null
    ? null
    : workspaceDetail?.id === activeMembersWorkspaceId
      ? workspaceDetail
      : managedWorkspaceDetail?.id === activeMembersWorkspaceId
        ? managedWorkspaceDetail
        : null
  const workspaceCards = useMemo(() => workspaces.map((workspace) => {
    const workspaceChannels = channels.filter((channel) => channel.workspace_id === workspace.id)
    const workspaceDms = directConversations.filter((conversation) => conversation.workspace_id === workspace.id)
    const unreadChannelCount = workspaceChannels.reduce((sum, channel) => sum + conversationAttentionCount(channel), 0)
    const unreadDmCount = workspaceDms.reduce((sum, conversation) => sum + conversationAttentionCount(conversation), 0)
    const unreadCount = [
      unreadChannelCount,
      unreadDmCount,
    ].reduce((sum, count) => sum + count, 0)

    return {
      workspace,
      channelCount: workspaceChannels.length,
      dmCount: workspaceDms.length,
      unreadChannelCount,
      unreadDmCount,
      unreadCount,
    }
  }), [channels, directConversations, workspaces])
  const { totalWorkspaceUnreadCount, sortedWorkspaceCards } = useMemo(() => {
    const totalUnread = workspaceCards.reduce((sum, item) => sum + item.unreadCount, 0)
    const sorted = [...workspaceCards].sort((left, right) => {
      const leftActive = !showingAllWorkspaces && left.workspace.id === selectedWorkspaceId
      const rightActive = !showingAllWorkspaces && right.workspace.id === selectedWorkspaceId
      if (leftActive !== rightActive) return leftActive ? -1 : 1
      if (left.unreadCount !== right.unreadCount) return right.unreadCount - left.unreadCount
      return left.workspace.name.localeCompare(right.workspace.name)
    })

    return {
      totalWorkspaceUnreadCount: totalUnread,
      sortedWorkspaceCards: sorted,
    }
  }, [selectedWorkspaceId, showingAllWorkspaces, workspaceCards])
  const memberCandidates = useMemo(() => {
    const memberIds = new Set((activeMembersDetail?.members || []).map((member) => member.id))
    return allUsers.filter((candidate) => !memberIds.has(candidate.id))
  }, [allUsers, activeMembersDetail?.members])
  const directMentionableUsers = useMemo(
    () => (selectedDm?.users ?? []).filter((mentionableUser) => mentionableUser.id !== user?.id),
    [selectedDm?.users, user?.id],
  )
  const mentionableUsers = useMemo(
    () => selectedTarget?.type === 'channel' ? (workspaceDetail?.members ?? []) : directMentionableUsers,
    [directMentionableUsers, selectedTarget?.type, workspaceDetail?.members],
  )
  const mentionPatterns = useMemo(() => {
    const people = [...mentionableUsers.filter((person) => person.id !== user?.id), ...(user ? [user] : [])]
    return buildMentionPatterns([], selectedTarget?.type === 'channel')
      .concat(people.filter((person) => person.full_name.trim()).map((person) => ({
        label: `@${person.full_name.trim()}`,
        normalized: `@${person.full_name.trim()}`.toLowerCase(),
        kind: 'user' as const,
        userId: person.id,
        me: person.id === user?.id,
      })))
      .sort((a, b) => b.label.length - a.label.length)
  }, [mentionableUsers, selectedTarget?.type, user])

  const loadLists = async () => {
    const request = ++listRequestRef.current
    const started = summaryFreshness.startRequest()
    const [workspaceRes, channelRes, dmRes] = await Promise.all([api.getWorkspaces(), api.getChannels(), (requestedStudentId ? api.getDirectConversations({ cohort_id: requestedCohortId, student_id: requestedStudentId }) : api.getDirectConversations())])
    const loadedWorkspaces = workspaceRes.data?.workspaces || []
    const loadedChannels = channelRes.data?.channels || []
    const loadedDirectConversations = dmRes.data?.direct_conversations || []
    const lists = { workspaces: loadedWorkspaces, channels: loadedChannels, directConversations: loadedDirectConversations }
    if (request !== listRequestRef.current) return lists

    if (workspaceRes.data) setWorkspaces(loadedWorkspaces)
    if (channelRes.data) setChannels((current) => summaryFreshness.reconcileList('channel', current, channelRes.data!.channels, started))
    if (dmRes.data) setDirectConversations((current) => summaryFreshness.reconcileList('dm', current, dmRes.data!.direct_conversations, started))

    summaryFreshness.completeRequest(started)

    const routedWorkspaceId = channelId
      ? loadedChannels.find((channel) => channel.id === Number(channelId))?.workspace_id
      : dmId
        ? loadedDirectConversations.find((conversation) => conversation.id === Number(dmId))?.workspace_id
        : null
    // Across every workspace, open the newest unread conversation, wherever it is.
    const allTarget = allWorkspacesRequested && loadedWorkspaces.length > 1
      ? initialMessageTarget(loadedChannels, loadedDirectConversations)
      : null
    const allTargetWorkspaceId = allTarget?.type === 'channel'
      ? loadedChannels.find((channel) => channel.id === allTarget.id)?.workspace_id
      : allTarget ? loadedDirectConversations.find((conversation) => conversation.id === allTarget.id)?.workspace_id : null
    const initialWorkspaceId = initialScopedWorkspaceId({
      workspaces: loadedWorkspaces,
      routedWorkspaceId: routedWorkspaceId ?? allTargetWorkspaceId,
      requestedWorkspaceId,
      cohortWorkspaceId: workspaceIdForCohort(loadedWorkspaces, requestedCohortId ?? selectedCohortId),
    })
    const initialTarget = allTarget ?? initialMessageTarget(
      requestedStudentId ? [] : loadedChannels.filter((channel) => channel.workspace_id === initialWorkspaceId),
      loadedDirectConversations.filter((conversation) => conversation.workspace_id === initialWorkspaceId),
    )

    const selectInitial = selectInitialTargetRef.current
    selectInitialTargetRef.current = false
    setSelectedTarget((current) => selectInitial ? initialTarget : current || initialTarget)
    setSelectedWorkspaceId((current) => selectInitial ? initialWorkspaceId : current || initialWorkspaceId)
    setLoading(false)
    return lists
  }

  const userId = user?.id
  useEffect(() => {
    if (!userId) return
    let active = true
    let generation = 0
    const refresh = async () => {
      const request = ++generation
      const started = summaryFreshness.startRequest()
      const [channelRes, dmRes] = await Promise.all([api.getChannels(), (requestedStudentId ? api.getDirectConversations({ cohort_id: requestedCohortId, student_id: requestedStudentId }) : api.getDirectConversations())])
      if (!active || request !== generation) return
      if (channelRes.data) setChannels((current) => summaryFreshness.reconcileList('channel', current, channelRes.data!.channels, started))
      if (dmRes.data) setDirectConversations((current) => summaryFreshness.reconcileList('dm', current, dmRes.data!.direct_conversations, started))
      summaryFreshness.completeRequest(started)
    }
    const unsubscribe = subscribeUnreadRefresh(() => { void refresh() })
    return () => { active = false; unsubscribe() }
  }, [userId, summaryFreshness, requestedCohortId, requestedStudentId])

  useEffect(() => {
    if (!requestedWorkspaceId || !workspaces.some((workspace) => workspace.id === requestedWorkspaceId) || channelId || dmId) return
    setSelectedWorkspaceId(requestedWorkspaceId)
    setSelectedTarget(null)
    setMessages([])
  }, [requestedWorkspaceId, workspaces, channelId, dmId, setSelectedTarget, setMessages])

  const loadSelectedWorkspaceDetail = useEffectEvent(async (workspaceId: number, isCurrent: () => boolean) => {
    const workspaceRes = await api.getWorkspace(workspaceId)
    if (!isCurrent() || !workspaceRes.data) return

    setWorkspaceDetail(workspaceRes.data.workspace)

    if (isAdmin && workspaceRes.data.workspace.can_manage) {
      const usersRes = await api.getUsers()
      if (isCurrent() && usersRes.data) {
        setAllUsers(usersRes.data.users.map((item) => ({
          id: item.id,
          full_name: item.full_name,
          email: item.email,
          role: item.role,
          avatar_url: item.avatar_url,
          is_admin: item.is_admin,
          is_staff: item.is_staff,
        })))
      }
    } else {
      setAllUsers([])
    }
  })

  const loadInitialLists = useEffectEvent(() => { loadLists() })
  useLayoutEffect(() => {
    selectInitialTargetRef.current = bareInboxEntry !== null
    if (selectInitialTargetRef.current) {
      preserveRoutedWorkspaceRef.current = false
      pendingWorkspaceTargetIdRef.current = null
    }
    loadInitialLists()
    return () => { listRequestRef.current += 1 }
  }, [allWorkspacesRequested, bareInboxEntry, requestedWorkspaceId, scopedCohortId, requestedStudentId])

  useEffect(() => {
    if (!channelForm.workspace_id && workspaces.length > 0) {
      setChannelForm((prev) => ({ ...prev, workspace_id: String(workspaces[0].id) }))
    }
  }, [channelForm.workspace_id, workspaces])

  // Everyone picked for a new direct message (one person starts a 1:1, several a group), for the chosen workspace.
  const recipients = useDirectRecipients(activeDmWorkspaceId)
  const availableUsers = recipients.users
  const dmUserIds = recipients.selectedIds
  const setDmUserIds = recipients.setSelectedIds

  const setShowDmForm = (open: boolean) => {
    setShowDmFormState(open)
    setDmWorkspaceId(open && !showingAllWorkspaces ? selectedWorkspaceId : null)
    if (!open) setDmUserIds([])
  }

  const openWorkspaceMembers = (workspaceId: number | null) => {
    setWorkspaceError('')
    setMemberToAddId('')
    setMembersWorkspaceId(workspaceId)
    setShowWorkspaceMembersState(true)
  }

  const setShowWorkspaceMembers = (open: boolean) => {
    if (!open) {
      setShowWorkspaceMembersState(false)
      setMembersWorkspaceId(null)
      setMemberToAddId('')
      setWorkspaceError('')
      return
    }
    const initialId = showingAllWorkspaces
      ? (manageableWorkspaces.length === 1 ? manageableWorkspaces[0].id : null)
      : selectedWorkspaceId
    openWorkspaceMembers(initialId)
  }

  const retryMembersWorkspace = () => setMembersWorkspaceRetryKey((count) => count + 1)

  useEffect(() => {
    if (!showWorkspaceMembersState || !activeMembersWorkspaceId || workspaceDetail?.id === activeMembersWorkspaceId) {
      setMembersWorkspaceStatus(activeMembersWorkspaceId ? 'ready' : 'idle')
      return
    }

    let current = true
    setMembersWorkspaceStatus('loading')
    void (async () => {
      const workspaceRes = await api.getWorkspace(activeMembersWorkspaceId).catch(() => null)
      if (!current) return
      if (!workspaceRes?.data) {
        setMembersWorkspaceStatus('error')
        return
      }
      setManagedWorkspaceDetail(workspaceRes.data.workspace)
      if (isAdmin && workspaceRes.data.workspace.can_manage) {
        const usersRes = await api.getUsers().catch(() => null)
        if (current && usersRes?.data) {
          setAllUsers(usersRes.data.users.map((item) => ({
            id: item.id,
            full_name: item.full_name,
            email: item.email,
            role: item.role,
            avatar_url: item.avatar_url,
            is_admin: item.is_admin,
            is_staff: item.is_staff,
          })))
        }
      }
      if (current) setMembersWorkspaceStatus('ready')
    })()
    return () => { current = false }
  }, [activeMembersWorkspaceId, isAdmin, membersWorkspaceRetryKey, showWorkspaceMembersState, workspaceDetail?.id])

  useEffect(() => {
    if (!selectedWorkspaceId) {
      setWorkspaceDetail(null)
      return
    }

    let current = true
    void loadSelectedWorkspaceDetail(selectedWorkspaceId, () => current)
    return () => { current = false }
  }, [selectedWorkspaceId])

  useEffect(() => {
    if (!selectedTarget || (requestedWorkspaceId && !channelId && !dmId)) return
    const workspaceId = selectedChannel?.workspace_id || selectedDm?.workspace_id
    if (!workspaceId) return
    const sync = resolveTargetWorkspaceSync({
      targetWorkspaceId: workspaceId,
      selectedWorkspaceId,
      pendingCohortWorkspaceId: pendingWorkspaceTargetIdRef.current,
    })
    if (sync === 'wait') return
    if (sync === 'complete') pendingWorkspaceTargetIdRef.current = null
    setSelectedWorkspaceId(workspaceId)
    const workspace = workspaces.find((item) => item.id === workspaceId)
    if ((sync === 'promote' || sync === 'complete') && workspace?.cohort_id && workspace.cohort_id !== selectedCohortId) {
      setSelectedCohort(workspace.cohort_id, {
        state: allWorkspacesRequested ? { ...locationState, messagesInboxScope: 'all' } : locationState,
      })
    }
  }, [selectedTarget, selectedChannel, selectedDm, selectedWorkspaceId, selectedCohortId, setSelectedCohort, workspaces, allWorkspacesRequested, locationState, requestedWorkspaceId, channelId, dmId])

  // Opening or clearing the conversation navigates; it isn't a dependency of this sync.
  const openWorkspaceTarget = useEffectEvent((workspaceId: number, target: ReturnType<typeof initialMessageTarget>) => {
    if (target) {
      pendingWorkspaceTargetIdRef.current = workspaceId
      selectTarget(target, { workspaceOnly: true })
      return
    }
    pendingWorkspaceTargetIdRef.current = null
    navigate(`/messages?workspace_id=${workspaceId}`)
    clearConversation()
  })
  useEffect(() => {
    if (cohortsLoading || workspaces.length === 0) return
    const routedWorkspace = workspaces.find((workspace) => workspace.id === selectedWorkspaceId)
    if (preserveRoutedWorkspaceRef.current && routedWorkspace) {
      if (routedWorkspace.cohort_id && routedWorkspace.cohort_id !== selectedCohortId) {
        setSelectedCohort(routedWorkspace.cohort_id)
        return
      }
      const cohortWorkspaceId = workspaceIdForCohort(workspaces, selectedCohortId)
      lastAppliedCohortWorkspaceRef.current = selectedCohortId && cohortWorkspaceId
        ? `${selectedCohortId}:${cohortWorkspaceId}`
        : null
      preserveRoutedWorkspaceRef.current = false
      return
    }
    const workspaceId = workspaceIdForCohort(workspaces, selectedCohortId)
    if (allWorkspacesRequested || (requestedWorkspaceId && !channelId && !dmId)) {
      lastAppliedCohortWorkspaceRef.current = workspaceId ? `${selectedCohortId}:${workspaceId}` : null
      return
    }
    if (!workspaceId || !workspaces.some((workspace) => workspace.id === workspaceId)) return
    const selectionKey = `${selectedCohortId}:${workspaceId}`
    if (lastAppliedCohortWorkspaceRef.current === selectionKey) return
    lastAppliedCohortWorkspaceRef.current = selectionKey
    setSelectedWorkspaceId(workspaceId)
    setChannelForm((current) => ({ ...current, workspace_id: String(workspaceId) }))
    const selectedTargetWorkspaceId = selectedChannel?.workspace_id || selectedDm?.workspace_id
    if (shouldKeepMessageTarget(selectedTargetWorkspaceId, workspaceId)) {
      pendingWorkspaceTargetIdRef.current = null
      return
    }
    openWorkspaceTarget(workspaceId, initialMessageTarget(
      channels.filter((channel) => channel.workspace_id === workspaceId),
      directConversations.filter((conversation) => conversation.workspace_id === workspaceId),
    ))
  }, [channels, cohortsLoading, directConversations, selectedChannel, selectedCohortId, selectedDm, selectedWorkspaceId, setSelectedCohort, allWorkspacesRequested, requestedWorkspaceId, channelId, dmId, workspaces])

  const updateLatestForTarget = (message: ChannelMessage, markRead = false) => {
    const unreadDelta = message.mine || markRead ? 0 : 1
    if (message.channel_id) {
      setChannels((prev) => prev.map((channel) => channel.id === message.channel_id ? {
        ...channel,
        unread_count: markRead ? 0 : channel.unread_count + unreadDelta,
        last_read_at: markRead ? message.created_at : channel.last_read_at,
        last_read_message_id: markRead ? message.id : channel.last_read_message_id,
        latest_message: latestMessageFrom(message),
      } : channel))
    }
    if (message.direct_conversation_id) {
      setDirectConversations((prev) => prev.map((conversation) => conversation.id === message.direct_conversation_id ? {
        ...conversation,
        unread_count: markRead ? 0 : conversation.unread_count + unreadDelta,
        last_read_at: markRead ? message.created_at : conversation.last_read_at,
        last_read_message_id: markRead ? message.id : conversation.last_read_message_id,
        latest_message: latestMessageFrom(message),
      } : conversation))
    }
  }

  const updateTargetSummaryFromEvent = (event: ChannelMessageEvent, message: ChannelMessage, markRead = false) => {
    const incomingDm = event.direct_conversation
    if (requestedStudentId && incomingDm && (!incomingDm.users.some(member => member.id === requestedStudentId) || (requestedCohortId && incomingDm.cohort_id !== requestedCohortId))) return
    if (event.channel_id || event.channel) summaryFreshness.recordRealtime('channel', event.channel?.id || event.channel_id!)
    if (event.direct_conversation_id || event.direct_conversation) summaryFreshness.recordRealtime('dm', event.direct_conversation?.id || event.direct_conversation_id!)
    if (event.channel) {
      setChannels((prev) => {
        const next = markRead ? { ...event.channel!, unread_count: 0, last_read_at: message.created_at, last_read_message_id: message.id } : event.channel!
        return prev.some((channel) => channel.id === next.id)
          ? prev.map((channel) => channel.id === next.id ? next : channel)
          : [...prev, next].sort((left, right) => left.position - right.position || left.name.localeCompare(right.name))
      })
      return
    }

    if (event.direct_conversation) {
      setDirectConversations((prev) => {
        const next = markRead ? { ...event.direct_conversation!, unread_count: 0, last_read_at: message.created_at, last_read_message_id: message.id } : event.direct_conversation!
        return prev.some((conversation) => conversation.id === next.id)
          ? prev.map((conversation) => conversation.id === next.id ? next : conversation)
          : [next, ...prev]
      })
      return
    }

    if (event.event !== 'deleted') {
      updateLatestForTarget(message, markRead)
    }
  }

  const markWorkspaceRead = async (workspaceId: number) => {
    const workspaceChannels = channels.filter((channel) => channel.workspace_id === workspaceId && channel.unread_count > 0)
    const workspaceDms = directConversations.filter((conversation) => conversation.workspace_id === workspaceId && conversation.unread_count > 0)
    if (workspaceChannels.length === 0 && workspaceDms.length === 0) return

    const started = summaryFreshness.startRequest()
    const [channelResults, dmResults] = await Promise.all([
      Promise.all(workspaceChannels.map((channel) => api.markChannelRead(channel.id))),
      Promise.all(workspaceDms.map((conversation) => api.markDirectConversationRead(conversation.id))),
    ])
    const readChannels = new Map(channelResults.flatMap((result) => result.data?.channel ? [[result.data.channel.id, result.data.channel] as const] : []))
    const readDms = new Map(dmResults.flatMap((result) => result.data?.direct_conversation ? [[result.data.direct_conversation.id, result.data.direct_conversation] as const] : []))
    setChannels((prev) => prev.map((channel) => readChannels.has(channel.id) ? summaryFreshness.reconcile('channel', channel, readChannels.get(channel.id)!, started) : channel))
    setDirectConversations((prev) => prev.map((conversation) => readDms.has(conversation.id) ? summaryFreshness.reconcile('dm', conversation, readDms.get(conversation.id)!, started) : conversation))
    summaryFreshness.completeRequest(started)
    if ([...channelResults, ...dmResults].some((result) => result.error)) toast.error('Some conversations could not be marked read.')
    else toast.success('Marked as read')
  }

  const showAllWorkspaces = () => {
    preserveRoutedWorkspaceRef.current = false
    pendingWorkspaceTargetIdRef.current = null
    const nextSearch = new URLSearchParams(locationSearch)
    nextSearch.delete('workspace_id')
    nextSearch.delete('cohort_id')
    nextSearch.delete('student_id')
    const basePath = dmId ? `/messages/dm/${dmId}` : channelId ? `/messages/${channelId}` : '/messages'
    const query = nextSearch.toString()
    navigate(query ? `${basePath}?${query}` : basePath, {
      replace: true,
      state: { ...locationState, messagesInboxScope: 'all' },
    })
  }

  const selectWorkspace = (id: number, lists = { workspaces, channels, directConversations }) => {
    preserveRoutedWorkspaceRef.current = false
    const workspace = lists.workspaces.find((item) => item.id === id)
    const workspaceTarget = initialMessageTarget(
      lists.channels.filter((channel) => channel.workspace_id === id),
      lists.directConversations.filter((conversation) => conversation.workspace_id === id),
    )
    // Keep the old conversation from restoring its workspace while the new route opens.
    pendingWorkspaceTargetIdRef.current = workspaceTarget ? id : null
    startNavigationTransition(() => {
      setSelectedWorkspaceId(id)
      setChannelForm((prev) => ({ ...prev, workspace_id: String(id) }))
      if (!workspaceTarget) clearConversation()
    })
    if (workspaceTarget) selectTarget(workspaceTarget, { workspaceOnly: true })
    else navigate(`/messages?workspace_id=${id}${workspace?.cohort_id ? `&cohort_id=${workspace.cohort_id}` : ''}`)
  }

  const handleCreateChannel = async (event: FormEvent) => {
    event.preventDefault()
    if (!channelForm.workspace_id || !channelForm.name.trim()) return
    if (!isStaff || (!isAdmin && !workspaces.some((workspace) => workspace.id === Number(channelForm.workspace_id) && workspace.workspace_type === 'cohort'))) return

    setCreatingChannel(true)
    setChannelError('')
    const res = await api.createChannel({
      workspace_id: Number(channelForm.workspace_id),
      name: channelForm.name.trim(),
      description: channelForm.description.trim() || undefined,
      visibility: channelForm.visibility,
    })

    if (res.error) {
      setChannelError(res.error)
      toast.error(res.error)
    } else if (res.data) {
      setChannelForm((prev) => ({ ...prev, name: '', description: '' }))
      setShowChannelForm(false)
      await loadLists()
      selectTarget({ type: 'channel', id: res.data.channel.id })
      toast.success(`Created group chat #${res.data.channel.name}`)
    }
    setCreatingChannel(false)
  }

  const handleCreateWorkspace = async (event: FormEvent) => {
    event.preventDefault()
    if (!workspaceForm.name.trim()) return

    setCreatingWorkspace(true)
    setWorkspaceError('')
    const res = await api.createWorkspace({
      name: workspaceForm.name.trim(),
      description: workspaceForm.description.trim() || undefined,
    })

    if (res.error) {
      setWorkspaceError(res.error)
      toast.error(res.error)
    } else if (res.data) {
      setWorkspaceForm({ name: '', description: '' })
      setShowWorkspaceForm(false)
      const lists = await loadLists()
      setWorkspaceDetail(res.data.workspace)
      selectWorkspace(res.data.workspace.id, lists)
      openWorkspaceMembers(res.data.workspace.id)
      toast.success(`Created community "${res.data.workspace.name}"`)
    }
    setCreatingWorkspace(false)
  }

  const handleAddWorkspaceMember = async (event: FormEvent) => {
    event.preventDefault()
    if (!activeMembersDetail || !memberToAddId) return

    setWorkspaceError('')
    const res = await api.addWorkspaceMembers(activeMembersDetail.id, [Number(memberToAddId)])
    if (res.error) {
      setWorkspaceError(res.error)
      toast.error(res.error)
      return
    }

    if (res.data) {
      if (workspaceDetail?.id === res.data.workspace.id) setWorkspaceDetail(res.data.workspace)
      if (managedWorkspaceDetail?.id === res.data.workspace.id || membersWorkspaceId === res.data.workspace.id) {
        setManagedWorkspaceDetail(res.data.workspace)
      }
      setWorkspaces((prev) => prev.map((workspace) => workspace.id === res.data!.workspace.id ? {
        ...workspace,
        member_count: res.data!.workspace.member_count,
      } : workspace))
      setMemberToAddId('')
      toast.success('Member added')
    }
  }

  const handleRemoveWorkspaceMember = async (userId: number) => {
    if (!activeMembersDetail) return

    setWorkspaceError('')
    const res = await api.removeWorkspaceMember(activeMembersDetail.id, userId)
    if (res.error) {
      setWorkspaceError(res.error)
      toast.error(res.error)
      return
    }

    if (res.data) {
      if (workspaceDetail?.id === res.data.workspace.id) setWorkspaceDetail(res.data.workspace)
      if (managedWorkspaceDetail?.id === res.data.workspace.id || membersWorkspaceId === res.data.workspace.id) {
        setManagedWorkspaceDetail(res.data.workspace)
      }
      setWorkspaces((prev) => prev.map((workspace) => workspace.id === res.data!.workspace.id ? {
        ...workspace,
        member_count: res.data!.workspace.member_count,
      } : workspace))
      toast.success('Member removed')
    }
  }

  const handleCreateDm = async (event: FormEvent) => {
    event.preventDefault()
    if (!activeDmWorkspaceId || recipients.status !== 'ready' || dmUserIds.length === 0) return

    const res = await api.createDirectConversation({ workspace_id: activeDmWorkspaceId, user_ids: dmUserIds })
    if (res.data) {
      await loadLists()
      setShowDmForm(false)
      selectTarget({ type: 'dm', id: res.data.direct_conversation.id })
    } else if (res.error) {
      toast.error(res.error)
    }
  }

  const toggleMute = async () => {
    if (!selectedTarget) return

    const targetType = selectedTarget.type === 'channel' ? 'Channel' : 'DirectConversation'
    const res = await api.updateMessagePreference(targetType, selectedTarget.id, !selectedMuted)
    if (!res.data) return

    if (selectedTarget.type === 'channel') {
      setChannels((prev) => prev.map((channel) => channel.id === selectedTarget.id ? { ...channel, muted: !selectedMuted } : channel))
    } else {
      setDirectConversations((prev) => prev.map((conversation) => conversation.id === selectedTarget.id ? { ...conversation, muted: !selectedMuted } : conversation))
    }
  }

  return {
    currentUserId: user?.id,
    isStaff,
    isAdmin,
    loading,
    summaryFreshness,
    setChannels,
    setDirectConversations,
    workspaces,
    workspaceDetail,
    availableUsers,
    recipientsStatus: recipients.status,
    retryRecipients: recipients.retry,
    selectedWorkspaceId,
    showingAllWorkspaces,
    creatingChannel,
    creatingWorkspace,
    showChannelForm,
    setShowChannelForm,
    showDmForm: showDmFormState,
    setShowDmForm,
    dmWorkspaceId: activeDmWorkspaceId,
    setDmWorkspaceId,
    dmWorkspace,
    showWorkspaceForm,
    setShowWorkspaceForm,
    showWorkspaceSwitcher,
    setShowWorkspaceSwitcher,
    showWorkspaceMembers: showWorkspaceMembersState,
    setShowWorkspaceMembers,
    membersWorkspaceId: activeMembersWorkspaceId,
    setMembersWorkspaceId,
    activeMembersDetail,
    membersWorkspaceStatus,
    retryMembersWorkspace,
    manageableWorkspaces,
    workspaceError,
    setWorkspaceError,
    channelError,
    setChannelError,
    dmUserIds,
    setDmUserIds,
    memberToAddId,
    setMemberToAddId,
    isNavigationPending,
    workspaceForm,
    setWorkspaceForm,
    channelForm,
    setChannelForm,
    selectedChannel,
    selectedDm,
    selectedDmStudent,
    selected,
    selectedLabel,
    selectedMuted,
    recent,
    selectedWorkspace,
    canManageChannels,
    totalWorkspaceUnreadCount,
    sortedWorkspaceCards,
    memberCandidates,
    mentionableUsers,
    mentionPatterns,
    loadLists,
    updateLatestForTarget,
    updateTargetSummaryFromEvent,
    markWorkspaceRead,
    selectWorkspace,
    showAllWorkspaces,
    handleCreateChannel,
    handleCreateWorkspace,
    handleAddWorkspaceMember,
    handleRemoveWorkspaceMember,
    handleCreateDm,
    toggleMute,
  }
}

export type WorkspaceDirectory = ReturnType<typeof useWorkspaceDirectory>
