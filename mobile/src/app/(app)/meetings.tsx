import { BackButton } from '@/components/back-button';
import { haptic } from '@/lib/haptics';
import { useTheme } from '@/providers/theme-provider';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { useFocusEffect, useLocalSearchParams, useRouter, type Href } from 'expo-router';
import { getNetworkStateAsync, useNetworkState } from 'expo-network';
import { useCallback, useEffect, useRef, useState } from 'react';
import { ActivityIndicator, AppState, Linking, RefreshControl, ScrollView, Text, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { MeetingButton, MeetingCohort, MeetingConfirmation, useMeetingStyles, type MeetingAction } from '@/components/private-meetings';
import { PrivateMeetingsPreview } from '@/components/private-meetings-preview';
import { StaffPrivateMeetings } from '@/components/staff-private-meetings';
import { openAuthenticatedWebPage } from '@/lib/external-links';
import { focusScrollTarget } from '@/lib/focus-scroll-target';
import { learningKeys } from '@/lib/learning';
import { useCohort } from '@/providers/cohort-provider';
import { ApiError } from '@/lib/api';
import { availableSlotsForWeek, beforeChangeCutoff, canReschedule, currentBookingForWeek, isWeekBookingClosed, meetingMessageContactId, type PrivateMeetingCohort, type PrivateMeetingsResponse } from '@/lib/private-meetings';
import { useCsgAuth } from '@/providers/auth-provider';
import { useSession } from '@/providers/session-provider';

export default function MeetingsScreen() {
  const styles = useMeetingStyles();
  const { colors: c } = useTheme();
  const { api, user, school } = useSession();
  const { demo } = useCsgAuth();
  const router = useRouter();
  const params = useLocalSearchParams<{ cohort_id?: string; booking_id?: string; week?: string }>();
  const { selectedCohortId } = useCohort();
  const cohortId = params.cohort_id && /^[1-9]\d*$/.test(params.cohort_id) ? Number(params.cohort_id) : selectedCohortId;
  const bookingId = params.booking_id && /^[1-9]\d*$/.test(params.booking_id) ? Number(params.booking_id) : null;
  const week = params.week && /^[1-9]\d*$/.test(params.week) ? Number(params.week) : null;
  const client = useQueryClient();
  const network = useNetworkState();
  const connected = network.isConnected === true && network.isInternetReachable !== false;
  const key = learningKeys.privateMeetings(user?.id || 0);
  const query = useQuery({ queryKey: key, queryFn: ({ signal }) => api.privateMeetings(signal), enabled: Boolean(user && !user.is_staff && !demo && connected), retry: false });
  const [now, setNow] = useState(() => Date.now());
  const [action, setAction] = useState<MeetingAction | null>(null);
  const [busy, setBusy] = useState(false);
  const lock = useRef(false);
  const scrollRef = useRef<ScrollView>(null);
  // RN declares innerViewRef non-nullable, although refs are empty before mount.
  const innerRef = useRef<View>(null!);
  const [notice, setNotice] = useState<string | null>(null);
  const [writeError, setWriteError] = useState<string | null>(null);
  const disabled = !connected || query.isError || query.isPending || query.isFetching || busy;
  const refetch = query.refetch;
  const refresh = useCallback(() => { setNow(Date.now()); if (connected && !lock.current) void refetch(); }, [connected, refetch]);
  useFocusEffect(useCallback(() => { refresh(); }, [refresh]));
  useEffect(() => {
    const timer = setInterval(() => setNow(Date.now()), 15_000);
    const sub = AppState.addEventListener('change', (state) => { if (state === 'active') refresh(); });
    return () => { clearInterval(timer); sub.remove(); };
  }, [refresh]);

  const openStaffMeeting = useCallback(async () => {
    const context = new URLSearchParams();
    if (cohortId) context.set('cohort_id', String(cohortId));
    if (bookingId) context.set('booking_id', String(bookingId));
    if (week) context.set('week', String(week));
    setBusy(true);
    try { await openAuthenticatedWebPage(api, `/admin/meetings${context.size ? `?${context}` : ''}`); }
    catch (error) { setWriteError((error as Error).message); }
    finally { setBusy(false); }
  }, [api, cohortId, bookingId, week]);

  async function confirm() {
    if (!action || disabled || lock.current) return;
    lock.current = true;
    if (action.kind === 'cancel') haptic('destructive');
    setBusy(true);
    setWriteError(null);
    setNotice(null);
    try {
      const state = await getNetworkStateAsync();
      if (!state.isConnected || state.isInternetReachable === false) throw new Error('You are offline. Reconnect before changing your meeting.');
      const cohort = query.data?.cohorts.find((c) => c.id === action.cohort.id);
      const booking = cohort && currentBookingForWeek(cohort.bookings, action.week);
      const time = Date.now();
      if (!cohort || (action.kind === 'cancel' && (!booking || !beforeChangeCutoff(cohort, booking, time))) || (action.kind === 'reschedule' && (!booking || !canReschedule(cohort, booking, time))) || (action.kind === 'book' && (booking || !cohort.bookable_week_numbers.includes(action.week) || isWeekBookingClosed(cohort, action.week, time))) || (action.slot && !availableSlotsForWeek(cohort, action.week, time).some((s) => s.id === action.slot!.id))) {
        throw new Error('This meeting has changed or its booking cutoff has passed. Refresh and choose another time, or message your instructor.');
      }
      const response = action.kind === 'cancel' ? await api.cancelPrivateMeeting(action.booking!.id) : action.kind === 'reschedule' ? await api.reschedulePrivateMeeting(action.booking!.id, action.slot!.id) : await api.bookPrivateMeeting(action.slot!.id);
      // Keep the acknowledged outcome readable even if the following refresh fails.
      client.setQueryData<PrivateMeetingsResponse>(key, (old) => old && ({ cohorts: old.cohorts.map((c) => c.id !== action.cohort.id ? c : { ...c, bookings: [...c.bookings.filter((b) => b.id !== response.booking.id), response.booking] }) }));
      const success = action.kind === 'cancel' ? 'Your meeting was cancelled.' : action.kind === 'reschedule' ? 'Your meeting was moved.' : 'Your meeting is booked.';
      setAction(null);
      await Promise.all([
        query.refetch(),
        client.invalidateQueries({ queryKey: learningKeys.dashboards(user?.id || 0) }),
      ]);
      setNotice(success);
      if (action.kind !== 'cancel') haptic('success');
    } catch (error) {
      setAction(null);
      const conflict = error instanceof ApiError && error.status === 409;
      const uncertain = error instanceof ApiError && (!error.status || error.status >= 500);
      if (action.kind !== 'cancel') haptic('error');
      setWriteError(conflict ? 'That time is no longer available. Choose another opening after availability refreshes.' : uncertain ? 'We could not confirm the result. Check your refreshed meetings before trying again.' : (error as Error).message || 'Could not save your meeting. Try again.');
      // No automatic write retry: a lost response might already have saved.
      await query.refetch();
    } finally { lock.current = false; setBusy(false); setNow(Date.now()); }
  }

  async function messageInstructor(cohort: PrivateMeetingCohort) {
    const contactId = meetingMessageContactId(cohort);
    if (!contactId || disabled || lock.current) return;
    lock.current = true;
    setBusy(true);
    setWriteError(null);
    try {
      const response = await api.createCohortDm(cohort.id, [contactId]);
      router.push(`/conversation/dm/${response.direct_conversation.id}` as Href);
    } catch { setWriteError('Could not open your instructor conversation. Reconnect and try again.'); }
    finally { lock.current = false; setBusy(false); }
  }

  return <SafeAreaView edges={['top', 'bottom']} style={styles.safe}>
    {(!connected || query.isError || notice || writeError) && !user?.is_staff && !demo && <ScrollView style={{ flexGrow: 0, flexShrink: 0, maxHeight: '40%' }} contentContainerStyle={{ paddingHorizontal: 20, paddingTop: 12, gap: 8 }}>
      {!connected && <Text accessibilityLiveRegion="polite" style={styles.notice}>You are offline. Saved meetings stay readable. Reconnect to book, change a meeting, or message your instructor.</Text>}
      {connected && query.isError && <View style={{ gap: 8 }}><Text accessibilityRole="alert" style={styles.error}>{query.data ? "Showing saved meetings. We could not refresh availability. Retry before booking or changing a meeting." : "Could not load your meetings. Check your connection and try again."}</Text><MeetingButton onPress={refresh} disabled={busy || query.isFetching}>Try again</MeetingButton></View>}
      {notice && <Text accessibilityLiveRegion="polite" style={styles.notice}>{notice}</Text>}
      {writeError && <Text accessibilityRole="alert" style={styles.error}>{writeError}</Text>}
    </ScrollView>}
    <ScrollView ref={scrollRef} innerViewRef={innerRef} style={{ flex: 1 }} contentContainerStyle={styles.content} refreshControl={<RefreshControl refreshing={query.isFetching} onRefresh={refresh} tintColor={c.action.primary} />}>
      <View style={styles.header}><BackButton /><Text accessibilityRole="header" style={styles.title}>Meetings</Text>{!user?.is_staff && <Text style={styles.copy}>Book your weekly meeting.</Text>}</View>
      {user?.is_staff ? <StaffPrivateMeetings cohortId={params.cohort_id && /^[1-9]\d*$/.test(params.cohort_id) ? Number(params.cohort_id) : null} targetBookingId={bookingId} targetWeek={week} connected={connected} busy={busy} onOpenWeb={() => { void openStaffMeeting(); }} writeError={writeError} /> : demo && __DEV__ ? <PrivateMeetingsPreview /> : <>
        {query.isPending && connected && <View accessibilityRole="progressbar" accessibilityLabel="Loading your meetings"><ActivityIndicator color={c.action.primary} /><Text style={styles.copy}>Loading your meetings…</Text></View>}
        {busy && !action && <Text accessibilityLiveRegion="polite" style={styles.notice}>Finishing your request…</Text>}
        {(() => {
          const allCohorts = query.data?.cohorts ?? [];
          const scopedCohorts = allCohorts.filter((cohort) => !params.cohort_id || cohort.id === cohortId);
          if (params.cohort_id && query.data && scopedCohorts.length === 0) {
            return (
              <View style={{ gap: 12 }}>
                <Text accessibilityRole="alert" style={styles.error}>This cohort doesn’t offer meetings.</Text>
                {allCohorts.length > 0 ? (
                  <>
                    <Text style={styles.copy}>One-to-one meetings aren’t enabled for this course, or your enrollment isn’t active for scheduling. You can still manage meetings for your other courses.</Text>
                    <MeetingButton onPress={() => router.replace('/meetings' as Href)}>View meetings for your other courses</MeetingButton>
                  </>
                ) : (
                  <>
                    <Text style={styles.copy}>One-to-one meetings aren’t currently enabled for this course. If you expected weekly meetings, message your instructor from Messages.</Text>
                    <MeetingButton onPress={() => router.push('/messages' as Href)}>Open Messages</MeetingButton>
                  </>
                )}
              </View>
            );
          }
          if (query.data && allCohorts.length === 0) {
            return (
              <View style={{ gap: 12 }}>
                <Text style={styles.copy}>No meetings are available for your courses. If you expected weekly meetings, message your instructor from Messages.</Text>
                <MeetingButton onPress={() => router.push('/messages' as Href)}>Open Messages</MeetingButton>
              </View>
            );
          }
          return scopedCohorts.map((cohort) => <MeetingCohort schoolSlug={school?.slug} key={`${cohort.id}:${bookingId ?? ''}:${week ?? ''}`} cohort={cohort} targetBookingId={bookingId} targetWeek={week} onTargetLayout={(node) => focusScrollTarget(node, scrollRef, innerRef)} now={now} disabled={disabled} joinDisabled={!connected} onSelect={(next) => { if (!lock.current) { setNotice(null); setWriteError(null); setAction(next); } }} onMessage={() => void messageInstructor(cohort)} onJoin={(url) => void Linking.openURL(url).catch(() => setWriteError('Could not open the meeting link. Try again or message your instructor.'))} />);
        })()}
      </>}
    </ScrollView>
    <MeetingConfirmation action={action} busy={busy} disabled={disabled} blockedReason={!connected ? "You are offline. Reconnect before confirming." : query.isError ? "Availability could not refresh. Go back and try again." : query.isFetching ? "Refreshing availability…" : undefined} onDismiss={() => setAction(null)} onConfirm={() => void confirm()} />
  </SafeAreaView>;
}
