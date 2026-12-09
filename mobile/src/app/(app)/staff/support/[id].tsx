import { navigateContentHref } from '@/lib/content-links';
import { BackButton } from '@/components/back-button';
import { Button } from '@/components/ui/button';
import { themedAlert as Alert } from '@/lib/alerts';
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useFocusEffect, useLocalSearchParams, useRouter } from 'expo-router';
import { BookOpen, CheckCircle2, Clock3, ExternalLink, LifeBuoy, MessageSquareText, Send, ShieldAlert, UserRound, UserRoundCheck } from 'lucide-react-native';
import { useCallback, useEffect, useRef, useState } from 'react';
import { ScrollView, StyleSheet, Text, TextInput, useWindowDimensions, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { ErrorState, LoadingState } from '@/components/screen-states';
import { VoiceDraftButton, VoiceDraftPanel } from '@/components/voice-draft-controls';
import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { useKeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';
import { useVoiceDraft } from '@/hooks/use-voice-draft';
import { demoDms } from '@/lib/demo-data';
import { demoHelpRequests } from '@/lib/demo-staff';
import { mobileNotificationPath } from '@/lib/notification-path';
import { openAuthenticatedWebPage } from '@/lib/external-links';
import { isStaffAttentionQuery, learningKeys, updateSupportQueueHelpRequest } from '@/lib/learning';
import type { SupportQueue } from '@/lib/types';
import { useCsgAuth } from '@/providers/auth-provider';
import { useSession } from '@/providers/session-provider';
import { formatCourseDateTime } from '@/lib/course-time';
import { newReplyRequestId } from '@/lib/reply-attempt';
import { humanize } from '@/lib/display-labels';

export default function StaffHelpRequestScreen() {
  const styles = useStyles();
  const { colors: c, scheme } = useTheme();
  const { id } = useLocalSearchParams<{ id: string }>();
  const requestId = Number(id);
  const router = useRouter();
  const auth = useCsgAuth();
  const { api, user } = useSession();
  const queryClient = useQueryClient();
  const [response, setResponse] = useState('');
  const [responseSelection, setResponseSelection] = useState({ start: 0, end: 0 });
  const query = useQuery({
    queryKey: learningKeys.helpRequest(user?.id || 0, requestId),
    queryFn: async ({ signal }) => {
      if (!auth.demo) return api.helpRequest(requestId, signal);
      const helpRequest = demoHelpRequests.find((item) => item.id === requestId);
      if (!helpRequest) throw new Error('Help request not found.');
      return { help_request: helpRequest };
    },
    enabled: Boolean(user?.is_staff && Number.isInteger(requestId) && requestId > 0),
    meta: { persist: false },
  });
  const request = query.data?.help_request;
  const mutation = useMutation({
    mutationFn: (input: { status: 'acknowledged' | 'resolved'; staff_response?: string }) => auth.demo
      ? Promise.resolve({ help_request: { ...request!, ...input, acknowledged_at: input.status === 'acknowledged' ? new Date().toISOString() : request!.acknowledged_at, resolved_at: input.status === 'resolved' ? new Date().toISOString() : request!.resolved_at, updated_at: new Date().toISOString() }, status_changed: true })
      : api.updateHelpRequest(requestId, input),
    onSuccess: async (result) => {
      queryClient.setQueryData(learningKeys.helpRequest(user?.id || 0, requestId), result);
      queryClient.setQueryData<{ support_queue: SupportQueue }>(learningKeys.supportQueue(user?.id || 0), (current) => current ? { support_queue: updateSupportQueueHelpRequest(current.support_queue, result.help_request) } : current);
      if (!auth.demo) await queryClient.invalidateQueries({ predicate: (query) => isStaffAttentionQuery(query.queryKey, user?.id || 0) });
    },
    onError: (error) => Alert.alert('Could not update request', (error as Error).message),
  });

  // Reply keeps the request open; Reply & resolve closes it (U-4.7).
  const attemptId = useRef<string | null>(null);
  const reply = useMutation({
    mutationFn: (input: { body: string; resolve: boolean; client_request_id: string }) => {
      if (!auth.demo) return api.replyToHelpRequest(requestId, input);
      const now = new Date().toISOString();
      const sent = { id: Date.now(), body: input.body, resolved_request: input.resolve, author: { id: user?.id || 0, full_name: user?.full_name || 'You' }, created_at: now };
      return Promise.resolve({ reply: sent, help_request: { ...request!, status: input.resolve ? 'resolved' as const : 'acknowledged' as const, staff_response: input.body, replies: [...(request!.replies ?? []), sent], acknowledged_at: request!.acknowledged_at || now, resolved_at: input.resolve ? now : null, updated_at: now } });
    },
    onSuccess: async (result, variables) => {
      voiceDraft.markSent?.(variables.body);
      attemptId.current = null;
      setResponse('');
      queryClient.setQueryData(learningKeys.helpRequest(user?.id || 0, requestId), { help_request: result.help_request });
      queryClient.setQueryData<{ support_queue: SupportQueue }>(learningKeys.supportQueue(user?.id || 0), (current) => current ? { support_queue: updateSupportQueueHelpRequest(current.support_queue, result.help_request) } : current);
      if (!auth.demo) await queryClient.invalidateQueries({ predicate: (query) => isStaffAttentionQuery(query.queryKey, user?.id || 0) });
    },
    onError: (error) => Alert.alert('Could not send the reply', (error as Error).message),
  });
  const busy = mutation.isPending || reply.isPending;
  const voiceDraft = useVoiceDraft({
    api,
    demo: auth.demo,
    surface: 'help_request',
    draft: response,
    selection: responseSelection,
    disabled: busy,
    maxDraftLength: 2_000,
    onDraftChange: setResponse,
    onSelectionChange: setResponseSelection,
  });
  const voiceActive = voiceDraft.state === 'preparing' || voiceDraft.state === 'recording' || voiceDraft.state === 'transcribing';
  const sendBlocked = !response.trim() || busy || voiceActive;
  const cancelVoiceRef = useRef(voiceDraft.cancel);
  useEffect(() => {
    cancelVoiceRef.current = voiceDraft.cancel;
  }, [voiceDraft.cancel]);
  useEffect(() => () => {
    void cancelVoiceRef.current?.();
  }, [requestId]);
  useFocusEffect(
    useCallback(() => () => {
      void cancelVoiceRef.current?.();
    }, []),
  );
  const scrollRef = useRef<ScrollView>(null);
  const keyboardSpace = useKeepInputAboveKeyboard(scrollRef);
  const largeText = useWindowDimensions().fontScale >= 1.5;
  const sendReply = (resolve: boolean) => {
    if (sendBlocked) return;
    reply.mutate({ body: response.trim(), resolve, client_request_id: attemptId.current ??= newReplyRequestId() });
  };

  async function openMessage() {
    if (!request?.student) return;
    try {
      const conversation = auth.demo
        ? demoDms.find((item) => item.cohort_id === request.cohort.id && item.users.some((member) => member.id === request.student!.id))
        : (await api.createCohortDm(request.cohort.id, [request.student.id])).direct_conversation;
      if (!conversation) throw new Error('No cohort conversation is available for this student.');
      router.push({ pathname: '/conversation/[kind]/[id]', params: { kind: 'dm', id: String(conversation.id), source_type: 'help_request', source_id: String(request.id), source_label: request.context_label, source_cohort_id: String(request.cohort.id), source_student_id: String(request.student.id) } });
    } catch (error) {
      Alert.alert('Could not open direct message', (error as Error).message);
    }
  }

  if (!user?.is_staff) return <SafeAreaView style={styles.safe}><BackButton /><ErrorState title="No access" message="Student help requests are available to instructors and admins." retryLabel="Go to Today" retry={() => router.replace('/')} /></SafeAreaView>;
  if (!Number.isInteger(requestId) || requestId <= 0) return <SafeAreaView style={styles.safe}><BackButton /><ErrorState message="This help-request link is invalid." retryLabel="Go to Support" retry={() => router.replace('/staff/support')} /></SafeAreaView>;
  if (query.isPending && !request) return <SafeAreaView style={styles.safe}><BackButton /><LoadingState label="Loading help request" /></SafeAreaView>;
  if (!request) return <SafeAreaView style={styles.safe}><BackButton /><ErrorState title={(query.error as { status?: number } | null)?.status === 403 ? 'No access' : undefined} message={query.error ? (query.error as Error).message : 'Help request not found.'} retry={() => void query.refetch()} /></SafeAreaView>;
  const active = request.status === 'open' || request.status === 'acknowledged';

  return <SafeAreaView edges={['top']} style={styles.safe}>
    <View style={styles.header}><BackButton style={styles.iconButton} /><View style={styles.flex}><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.kicker}>HELP REQUEST</Text><Text numberOfLines={1} maxFontSizeMultiplier={fontScaleLimits.title} style={styles.headerTitle}>{request.student?.full_name || 'Help request'}</Text></View><LifeBuoy color={c.text.body} size={20} /></View>
    <ScrollView ref={scrollRef} automaticallyAdjustKeyboardInsets keyboardShouldPersistTaps="handled" {...keyboardSpace.scrollProps} contentContainerStyle={styles.content}>
      <View style={styles.pills}>{request.urgency === 'urgent' && <Pill label="URGENT" tone="danger" />}<Pill label={request.status.toUpperCase()} tone="ruby" /><Pill label={request.category.toUpperCase()} tone="quiet" /></View>
      <Text style={styles.title}>{request.context_label}</Text><View style={styles.meta}><BookOpen color={c.text.body} size={15} /><Text style={styles.metaText}>{request.cohort.name} · {humanize(request.context_type)}</Text></View><View style={styles.meta}><Clock3 color={c.text.body} size={15} /><Text style={styles.metaText}>Asked {formatDate(request.created_at)}</Text></View>

      {request.student && <View testID="support-relationship-row" style={[styles.relationshipRow, largeText && styles.relationshipRowStacked]}><Pressable accessibilityRole="button" accessibilityLabel={`Open ${request.student.full_name}'s student health`} onPress={() => router.push({ pathname: '/staff/student/[id]', params: { id: String(request.student!.id), cohort_id: String(request.cohort.id) } })} style={[styles.relationshipButton, !largeText && styles.relationshipButtonRow]}><UserRound color={c.text.body} size={17} /><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.relationshipText}>Student health</Text></Pressable><Pressable accessibilityRole="button" accessibilityLabel={`Message ${request.student.full_name} in ${request.cohort.name}`} onPress={() => void openMessage()} style={[styles.relationshipButton, !largeText && styles.relationshipButtonRow]}><MessageSquareText color={c.text.body} size={17} /><Text numberOfLines={largeText ? undefined : 2} maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.relationshipText}>Message in {request.cohort.name}</Text></Pressable></View>}

      <View style={[styles.questionCard, request.urgency === 'urgent' && styles.urgentCard]}>{request.urgency === 'urgent' && <ShieldAlert color={c.status.danger.fg} size={19} />}<Text style={styles.label}>STUDENT MESSAGE</Text><Text style={styles.question}>{request.message}</Text></View>
      {request.replies?.length
        ? request.replies.map((item) => <View key={item.id} style={styles.responseCard}>{item.resolved_request && <CheckCircle2 color={c.status.success.fg} size={19} />}<Text style={styles.label}>{`${item.author.full_name.toUpperCase()} · ${formatDate(item.created_at)}`}</Text><Text style={styles.response}>{item.body}</Text></View>)
        : request.staff_response && <View style={styles.responseCard}><CheckCircle2 color={c.status.success.fg} size={19} /><Text style={styles.label}>STAFF RESPONSE</Text><Text style={styles.response}>{request.staff_response}</Text></View>}

      <View style={styles.linkStack}><Pressable accessibilityRole="button" onPress={() => {
        const recording = request.context_type === 'recording' ? (request.context_source === 'legacy' ? `legacy-${request.cohort.id}-${request.context_id + 1}` : String(request.context_id)) : null;
        const path = mobileNotificationPath(recording ? `/recordings?cohort_id=${request.cohort.id}&recording=${recording}` : request.context_path);
        if (path !== '/updates') navigateContentHref(path);
        else void openAuthenticatedWebPage(api, request.context_path).catch((error) => Alert.alert('Could not open it', (error as Error).message));
      }} style={styles.linkButton}><BookOpen color={c.text.body} size={17} /><Text style={styles.linkText}>{request.context_type === 'recording' ? 'Open recording' : 'Open lesson'}</Text><ExternalLink color={c.text.muted} size={16} /></Pressable><Pressable accessibilityRole="button" onPress={() => void openAuthenticatedWebPage(api, `/admin/help-requests/${request.id}`).catch((error) => Alert.alert('Could not open the help request', (error as Error).message))} style={styles.linkButton}><LifeBuoy color={c.text.body} size={17} /><Text style={styles.linkText}>Open full help request</Text><ExternalLink color={c.text.muted} size={16} /></Pressable></View>

      {active && <View style={styles.actionCard}>{request.status === 'open' && <Pressable accessibilityRole="button" disabled={busy} onPress={() => mutation.mutate({ status: 'acknowledged' })} style={styles.secondaryButton}><UserRoundCheck color={c.text.strong} size={17} /><Text style={styles.secondaryText}>Acknowledge</Text></Pressable>}<Text style={styles.label}>REPLY VISIBLE TO THE STUDENT</Text><TextInput {...keyboardSpace.inputProps} keyboardAppearance={scheme} maxFontSizeMultiplier={fontScaleLimits.content} accessibilityLabel="Reply to the student" value={response} selection={responseSelection} onSelectionChange={(event) => setResponseSelection(event.nativeEvent.selection)} onChangeText={setResponse} maxLength={2000} multiline placeholder="Give a clear next step, explanation, or question back." placeholderTextColor={c.text.body} style={styles.input} />{voiceDraft.enabled && <View style={styles.voiceRow}><VoiceDraftButton enabled={voiceDraft.enabled} state={voiceDraft.state} disabled={busy} onPress={() => void voiceDraft.start()} /><Text style={styles.voiceHint}>Dictate a response, then review it before sending.</Text></View>}<VoiceDraftPanel enabled={voiceDraft.enabled} state={voiceDraft.state} durationMillis={voiceDraft.durationMillis} maxDurationSeconds={voiceDraft.maxDurationSeconds} metering={voiceDraft.metering} error={voiceDraft.error} notice={voiceDraft.notice} hasReview={Boolean(voiceDraft.review)} hasRecording={voiceDraft.hasRecording} onStop={() => void voiceDraft.stop()} onCancel={() => void voiceDraft.cancel()} onRetry={voiceDraft.retry} onRecordAgain={() => void voiceDraft.recordAgain()} onRestore={voiceDraft.restore} onDismiss={voiceDraft.dismissReview} /><Pressable accessibilityRole="button" disabled={sendBlocked} onPress={() => sendReply(false)} style={[styles.secondaryButton, sendBlocked && styles.disabled]}><Send color={c.text.strong} size={17} /><Text style={styles.secondaryText}>{reply.isPending && !reply.variables?.resolve ? 'Sending…' : 'Send reply'}</Text></Pressable><Button variant="primary" accessibilityRole="button" disabled={sendBlocked} onPress={() => sendReply(true)} style={[styles.primaryButton, sendBlocked && styles.disabled]}><CheckCircle2 color={c.text.onAction} size={17} /><Text style={styles.primaryText}>{reply.isPending && reply.variables?.resolve ? 'Sending…' : 'Reply & resolve'}</Text></Button><Text style={styles.metaText}>Send reply keeps the request open.</Text></View>}
    </ScrollView>
  </SafeAreaView>;
}

function Pill({ label, tone }: { label: string; tone: 'ruby' | 'danger' | 'quiet' }) {
  const styles = useStyles();
  const { colors: c } = useTheme(); const toneColors = tone === 'danger' ? c.status.danger : tone === 'ruby' ? c.status.pending : { fg: c.text.body, bg: c.surface.sunken, border: c.border.subtle }; return <Text style={[styles.pill, { color: toneColors.fg, backgroundColor: toneColors.bg, borderColor: toneColors.border, borderWidth: 1 }]}>{label}</Text>; }
function formatDate(value: string) { return formatCourseDateTime(value, { fallback: value }); }

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: c.surface.page }, header: { minHeight: 70, borderBottomWidth: StyleSheet.hairlineWidth, borderBottomColor: c.border.subtle, paddingHorizontal: 12, flexDirection: 'row', alignItems: 'center', gap: 10 }, iconButton: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' }, flex: { flex: 1, minWidth: 0 }, kicker: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1.1 }, headerTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 16, marginTop: 2 }, content: { padding: 20, paddingBottom: 80, gap: 14 }, pills: { flexDirection: 'row', flexWrap: 'wrap', gap: 6 }, pill: { fontFamily: fonts.bold, fontSize: 12, borderRadius: 9, overflow: 'hidden', backgroundColor: c.surface.sunken, paddingHorizontal: 8, paddingVertical: 5 }, title: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 26, lineHeight: 33, marginTop: 4 }, meta: { flexDirection: 'row', alignItems: 'center', gap: 7 }, metaText: { color: c.text.body, fontFamily: fonts.medium, fontSize: 12 }, relationshipRow: { flexDirection: 'row', gap: 8, marginTop: 5 }, relationshipRowStacked: { flexDirection: 'column', alignItems: 'stretch' }, relationshipButton: { minHeight: 52, borderRadius: 15, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, paddingHorizontal: 12, paddingVertical: 10, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 7 }, relationshipButtonRow: { flex: 1 }, relationshipText: { flexShrink: 1, color: c.text.strong, fontFamily: fonts.bold, fontSize: 12, textAlign: 'center' }, questionCard: { borderRadius: 20, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 16, gap: 9 }, urgentCard: { borderColor: c.status.danger.border, backgroundColor: c.status.danger.bg }, responseCard: { borderRadius: 20, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, padding: 16, gap: 9 }, label: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1 }, question: { color: c.text.body, fontFamily: fonts.regular, fontSize: 14, lineHeight: 22 }, response: { color: c.text.body, fontFamily: fonts.regular, fontSize: 14, lineHeight: 22 }, linkStack: { gap: 8 }, linkButton: { minHeight: 52, borderRadius: 15, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, paddingHorizontal: 13, flexDirection: 'row', alignItems: 'center', gap: 9 }, linkText: { flex: 1, color: c.text.strong, fontFamily: fonts.bold, fontSize: 12 }, actionCard: { borderRadius: 20, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 16, gap: 12 }, input: { minHeight: 140, borderRadius: 16, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.sunken, color: c.text.strong, fontFamily: fonts.regular, fontSize: 13, lineHeight: 21, padding: 13, textAlignVertical: 'top' }, voiceRow: { flexDirection: 'row', alignItems: 'center', gap: 10 }, voiceHint: { flex: 1, color: c.text.muted, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17 }, secondaryButton: { minHeight: 48, borderRadius: 14, borderWidth: 1, borderColor: c.border.subtle, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8 }, secondaryText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 12 }, primaryButton: { minHeight: 50, borderRadius: 15, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8 }, primaryText: { color: c.text.onAction, fontFamily: fonts.bold, fontSize: 13 }, disabled: { opacity: 0.45 },
}));
