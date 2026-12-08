import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { Button } from '@/components/ui/button';
import { themedAlert as Alert } from '@/lib/alerts';
import { haptic } from '@/lib/haptics';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { useQuery } from '@tanstack/react-query';
import { useLocalSearchParams, useRouter } from 'expo-router';
import { Mail, Search, Users } from 'lucide-react-native';
import { useRef, useState } from 'react';
import { Keyboard, RefreshControl, ScrollView, StyleSheet, Text, TextInput, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { EmptyState, ErrorState, LoadingState } from '@/components/screen-states';
import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { useKeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';
import { resolveSchoolScope } from '@/lib/school-context';
import { useCsgAuth } from '@/providers/auth-provider';
import { useSession } from '@/providers/session-provider';

type Filter = 'all' | 'app' | 'invited' | 'member' | 'followup';
const filters: { key: Filter; label: string }[] = [
  { key: 'all', label: 'All' }, { key: 'app', label: 'App sign-in pending' },
  { key: 'invited', label: 'GitHub invited' }, { key: 'member', label: 'GitHub joined' },
  { key: 'followup', label: 'GitHub follow-up' },
];

export default function StaffAccessScreen() {
  const styles = useStyles();
  const { colors: c, scheme } = useTheme();
  const router = useRouter();
  const { cohort_id } = useLocalSearchParams<{ cohort_id?: string }>();
  const auth = useCsgAuth();
  const { api, user } = useSession();
  const [cohortId, setCohortId] = useState<number | null>(cohort_id ? Number(cohort_id) : null);
  const [filter, setFilter] = useState<Filter>('all');
  const [search, setSearch] = useState('');
  const [resendingUserId, setResendingUserId] = useState<number | null>(null);
  const resendingRef = useRef(false);
  const scrollRef = useRef<ScrollView>(null);
  const keyboardSpace = useKeepInputAboveKeyboard(scrollRef);
  const schoolScope = resolveSchoolScope();
  const cohortsQuery = useQuery({ queryKey: ['staff-access-cohorts', schoolScope, user?.id], queryFn: ({ signal }) => api.cohorts(signal), enabled: Boolean(user?.is_staff && !auth.demo) });
  const cohorts = cohortsQuery.data?.cohorts || [];
  const selectedCohortId = cohortId ?? cohorts[0]?.id ?? null;
  const accessQuery = useQuery({ queryKey: ['staff-access', schoolScope, user?.id, selectedCohortId], queryFn: ({ signal }) => api.cohortAccess(selectedCohortId!, signal), enabled: Boolean(selectedCohortId && !auth.demo) });
  const organization = accessQuery.data?.cohort.github_organization_name;
  const githubQuery = useQuery({ queryKey: ['staff-github-access', schoolScope, user?.id, selectedCohortId, organization], queryFn: async ({ signal }) => {
    try { return await api.cohortGithubAccess(selectedCohortId!, signal); }
    catch (error) { if (!signal.aborted) setFilter('all'); throw error; }
  }, enabled: Boolean(selectedCohortId && organization && !auth.demo), staleTime: 60_000 });
  const students = accessQuery.data?.cohort.students || [];
  const statuses = organization && !githubQuery.isError ? githubQuery.data?.statuses : undefined;
  const activeFilter = statuses || filter === 'app' ? filter : 'all';
  const visible = students.filter((student) => {
    const github = statuses?.[String(student.user_id)];
    const matches = activeFilter === 'all' || (activeFilter === 'app' && !student.last_sign_in_at) ||
      (activeFilter === 'invited' && github === 'invited') || (activeFilter === 'member' && github === 'member') ||
      (activeFilter === 'followup' && (github === 'not_invited' || github === 'username_missing'));
    return matches && `${student.full_name} ${student.email} ${student.github_username || ''}`.toLowerCase().includes(search.trim().toLowerCase());
  });

  if (!user?.is_staff) return <SafeAreaView style={styles.safe}><EmptyState title="Staff access only" copy="This roster is for instructors and admins." /></SafeAreaView>;
  if (auth.demo) return <SafeAreaView style={styles.safe}><EmptyState title="Live access status" copy="Invitation and GitHub membership status is available when you sign in to a live staff account." /></SafeAreaView>;
  if (cohortsQuery.isPending) return <SafeAreaView style={styles.safe}><LoadingState label="Loading cohorts" /></SafeAreaView>;
  if (cohortsQuery.error) return <SafeAreaView style={styles.safe}><ErrorState message={(cohortsQuery.error as Error).message} retry={() => void cohortsQuery.refetch()} /></SafeAreaView>;
  if (!cohorts.length) return <SafeAreaView style={styles.safe}><EmptyState title="No cohorts yet" copy="Add a cohort before checking student access." /></SafeAreaView>;

  const githubLabel = (id: number) => {
    if (!accessQuery.data?.cohort.github_organization_name) return null;
    switch (statuses?.[String(id)]) {
      case 'member': return ['Joined GitHub org', c.status.success.fg] as const;
      case 'invited': return ['GitHub invite pending', c.status.warning.fg] as const;
      case 'not_invited': return ['No current GitHub invite', c.text.body] as const;
      case 'username_missing': return ['GitHub username needed', c.text.body] as const;
      default: return ['GitHub status unavailable', c.text.body] as const;
    }
  };

  const handleResendInvite = async (userId: number, name: string) => {
    if (!user?.is_admin || resendingRef.current) return;
    resendingRef.current = true;
    setResendingUserId(userId);
    try {
      const result = await api.resendInvite(userId);
      haptic('success');
      Alert.alert('Invite queued', result.message || `Queued a fresh invite for ${name}.`);
      void accessQuery.refetch();
    } catch (error) {
      haptic('error');
      Alert.alert('Could not resend invite', (error as Error).message);
    } finally {
      resendingRef.current = false;
      setResendingUserId(null);
    }
  };

  return <SafeAreaView edges={['bottom']} style={styles.safe}>
    <ScrollView ref={scrollRef} style={styles.scroll} automaticallyAdjustKeyboardInsets keyboardDismissMode="on-drag" keyboardShouldPersistTaps="handled" {...keyboardSpace.scrollProps} refreshControl={<RefreshControl refreshing={accessQuery.isRefetching || githubQuery.isRefetching} onRefresh={() => { void accessQuery.refetch(); if (accessQuery.data?.cohort.github_organization_name) void githubQuery.refetch(); }} tintColor={c.text.body} />} contentContainerStyle={styles.content}>
      <Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.eyebrow}>PEOPLE & ACCESS</Text><Text accessibilityRole="header" maxFontSizeMultiplier={fontScaleLimits.display} style={styles.title}>Who has joined?</Text><Text maxFontSizeMultiplier={fontScaleLimits.content} style={styles.copy}>App sign-in and GitHub organization access are tracked separately. Enrollment does not mean an invite was accepted.</Text>
      <View style={styles.cohortBox}><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.label}>COHORT</Text><ScrollView horizontal style={styles.strip} contentContainerStyle={styles.chips} showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled">{cohorts.map((cohort) => <Pressable key={cohort.id} accessibilityRole="button" accessibilityState={{ selected: cohort.id === selectedCohortId }} onPress={() => { Keyboard.dismiss(); setCohortId(cohort.id); setFilter('all'); setSearch(''); }} style={[styles.chip, cohort.id === selectedCohortId && styles.selectedChip]}><Text numberOfLines={1} style={[styles.chipText, cohort.id === selectedCohortId && styles.selectedText]}>{cohort.name}</Text></Pressable>)}</ScrollView></View>
      <View style={styles.search}><Search color={c.text.body} size={18} /><TextInput {...keyboardSpace.inputProps} keyboardAppearance={scheme} accessibilityLabel="Search students" value={search} onChangeText={setSearch} placeholder="Search students" placeholderTextColor={c.text.body} returnKeyType="done" onSubmitEditing={Keyboard.dismiss} style={styles.input} /></View>
      <ScrollView horizontal style={styles.strip} contentContainerStyle={styles.chips} showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled">{filters.map((option) => <Pressable key={option.key} accessibilityRole="button" accessibilityState={{ selected: activeFilter === option.key, disabled: option.key !== 'all' && option.key !== 'app' && !statuses }} disabled={option.key !== 'all' && option.key !== 'app' && !statuses} onPress={() => { Keyboard.dismiss(); setFilter(option.key); }} style={[styles.filter, activeFilter === option.key && styles.selectedFilter, option.key !== 'all' && option.key !== 'app' && !statuses && styles.disabledFilter]}><Text style={[styles.filterText, activeFilter === option.key && styles.selectedText]}>{option.label}</Text></Pressable>)}</ScrollView>
      {accessQuery.isPending ? <LoadingState label="Loading students" /> : accessQuery.error ? <ErrorState message={(accessQuery.error as Error).message} retry={() => void accessQuery.refetch()} /> : <>
        {!organization && <Text style={styles.notice}>No GitHub organization is configured for this cohort.</Text>}
        {organization && githubQuery.error && <Text style={styles.notice}>GitHub status could not be checked. Pull down to retry.</Text>}
        {statuses && githubQuery.data && <Text style={styles.checked}>GitHub checked {new Date(githubQuery.data.checked_at).toLocaleString()}</Text>}
        <View style={styles.summary}><View style={styles.summaryCard}><Text style={styles.summaryNumber}>{students.filter((student) => student.last_sign_in_at).length}</Text><Text style={styles.summaryLabel}>App sign-ins</Text></View><View style={styles.summaryCard}><Text style={styles.summaryNumber}>{statuses ? students.filter((student) => statuses[String(student.user_id)] === 'member').length : '—'}</Text><Text style={styles.summaryLabel}>GitHub joined</Text></View><View style={styles.summaryCard}><Text style={styles.summaryNumber}>{statuses ? students.filter((student) => statuses[String(student.user_id)] === 'invited').length : '—'}</Text><Text style={styles.summaryLabel}>Invites pending</Text></View></View>
        <Text style={styles.count}>{visible.length} of {students.length} enrolled</Text>
        {visible.map((student) => {
          const github = githubLabel(student.user_id);
          const membershipLabel = student.joined_at ? 'Joined cohort' : 'Added, not yet opened';
          const appLabel = student.last_sign_in_at ? 'Signed in to app' : student.invite_pending ? `App invite ${student.invite_delivery_status === 'failed' ? 'failed' : student.invite_delivery_status === 'not_sent' ? 'not sent' : student.invite_delivery_status === 'queued' ? 'queued' : 'sent'}` : 'App account ready · no sign-in';
          const canResend = Boolean(user?.is_admin) && !student.last_sign_in_at && (student.invite_pending || student.invite_delivery_status === 'failed' || student.invite_delivery_status === 'not_sent');
          return (
            <View key={student.user_id} style={styles.personCard}>
              <Pressable accessibilityRole="button" accessibilityLabel={`Open ${student.full_name}. ${membershipLabel}. ${appLabel}${github ? `. ${github[0]}` : ''}`} onPress={() => router.push({ pathname: '/staff/student/[id]', params: { id: String(student.user_id), cohort_id: String(selectedCohortId) } })} style={styles.person}>
                <View style={styles.avatar}><Users color={c.text.body} size={18} /></View>
                <View style={styles.personCopy}>
                  <Text style={styles.name}>{student.full_name || student.email}</Text>
                  <Text style={styles.email}>{student.email}</Text>
                  <Text style={[styles.status, { color: student.joined_at ? c.status.success.fg : c.status.warning.fg }]}>{membershipLabel}</Text>
                  <Text style={[styles.status, { color: student.last_sign_in_at ? c.status.success.fg : c.status.warning.fg }]}>{appLabel}</Text>
                  {github && <Text style={[styles.status, { color: github[1] }]}>{github[0]}</Text>}
                </View>
              </Pressable>
              {canResend && (
                <View style={styles.resendRow}>
                  <Button
                    size="sm"
                    variant="secondary"
                    loading={resendingUserId === student.user_id}
                    disabled={resendingUserId !== null}
                    accessibilityLabel={`Resend invite to ${student.full_name || student.email}`}
                    onPress={() => void handleResendInvite(student.user_id, student.full_name || student.email)}
                  >
                    <Mail color={c.text.strong} size={15} />
                    <Text>Resend invite</Text>
                  </Button>
                </View>
              )}
            </View>
          );
        })}
        {!visible.length && <EmptyState title="No matching students" copy="Try another name or access filter." />}
      </>}
    </ScrollView>
  </SafeAreaView>;
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: c.surface.page }, scroll: { flex: 1 }, content: { padding: 20, paddingBottom: 50, gap: 14 },
  eyebrow: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1.5 }, title: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 27 }, copy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 13, lineHeight: 20 },
  cohortBox: { gap: 8 }, label: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1 }, strip: { flexGrow: 0, maxHeight: 52 }, chips: { alignItems: 'center', gap: 8, paddingRight: 20 },
  chip: { minHeight: 44, maxWidth: 210, justifyContent: 'center', borderRadius: 12, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, paddingHorizontal: 13 }, selectedChip: { borderColor: c.selection.indicator, backgroundColor: c.selection.bg }, chipText: { color: c.text.body, fontFamily: fonts.semibold, fontSize: 13 }, selectedText: { color: c.text.strong },
  search: { minHeight: 48, borderRadius: 14, backgroundColor: c.surface.raised, borderWidth: 1, borderColor: c.border.subtle, paddingHorizontal: 14, flexDirection: 'row', alignItems: 'center', gap: 10 }, input: { flex: 1, color: c.text.strong, fontFamily: fonts.regular, fontSize: 14 },
  filter: { minHeight: 44, justifyContent: 'center', borderRadius: 12, borderWidth: 1, borderColor: c.border.subtle, paddingHorizontal: 12 }, selectedFilter: { backgroundColor: c.selection.bg, borderColor: c.selection.indicator }, filterText: { color: c.text.body, fontFamily: fonts.semibold, fontSize: 12 },
  disabledFilter: { opacity: 0.45 },
  notice: { color: c.status.warning.fg, fontFamily: fonts.regular, fontSize: 12 }, checked: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12 }, count: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 },
  summary: { flexDirection: 'row', gap: 8 }, summaryCard: { flex: 1, minHeight: 76, borderRadius: 14, backgroundColor: c.surface.raised, borderWidth: 1, borderColor: c.border.subtle, padding: 10, justifyContent: 'space-between' }, summaryNumber: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 22 }, summaryLabel: { color: c.text.body, fontFamily: fonts.semibold, fontSize: 12 },
  personCard: { borderRadius: 16, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, overflow: 'hidden' },
  person: { flexDirection: 'row', gap: 12, minHeight: 96, padding: 14 }, avatar: { width: 40, height: 40, borderRadius: 13, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center' }, personCopy: { flex: 1 }, name: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15 }, email: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, marginTop: 2 }, status: { fontFamily: fonts.semibold, fontSize: 12, marginTop: 5 },
  resendRow: { borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: c.border.subtle, paddingHorizontal: 14, paddingVertical: 10, alignItems: 'flex-start' },
}));
