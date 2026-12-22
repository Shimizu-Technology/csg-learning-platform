import { LearnerAttendance, useLearnerAttendanceRefresh } from '@/components/learner-attendance';
import { LearnerLocalTimeText, useLearnerLocalTime } from '@/components/learner-local-time';
import { ScheduledSessionCalendar } from '@/components/add-to-calendar';
import { BackButton } from '@/components/back-button';
import { brand } from '../../../lib/brand'
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { useLocalSearchParams, useRouter, type Href } from 'expo-router';
import { useQuery } from '@tanstack/react-query';
import { Activity, ArrowRight, Bell, BookOpen, CalendarDays, ChevronRight, ClipboardCheck, Clock3, FolderOpen, LifeBuoy, MessageSquare, Users, type LucideIcon } from 'lucide-react-native';
import { RefreshControl, ScrollView, StyleSheet, Text, View } from 'react-native';
import { useEffect, useRef } from 'react';
import { SafeAreaView } from 'react-native-safe-area-context';

import { StaffAttention } from '@/components/staff-attention';
import { CohortSwitcher } from '@/components/cohort-switcher';
import { EmptyState, ErrorState, LoadingState } from '@/components/screen-states';
import { fonts } from '@/constants/csg-theme';
import { demoDashboard } from '@/lib/demo-learning';
import { demoStaffDashboard, demoStaffDashboardForCohort } from '@/lib/demo-staff';
import type { CohortHome } from '@/lib/types';
import { resolveSchoolScope } from '@/lib/school-context';
import { useCsgAuth } from '@/providers/auth-provider';
import { useCohort } from '@/providers/cohort-provider';
import { useSession } from '@/providers/session-provider';
import { useWorkspace } from '@/providers/workspace-provider';
import { formatCourseDate, formatCourseDateTime, formatViewerDateTime } from '@/lib/course-time';

function demoHome(id: number, staff: boolean): CohortHome {
  const staffCohort = demoStaffDashboard.cohorts.find((item) => item.cohort.id === id);
  const cohort = staff ? staffCohort?.cohort : demoDashboard.cohort;
  return {
    cohort: { id, name: cohort?.name || `${brand.schoolShortName} cohort`, status: cohort?.status || 'active', cohort_type: 'bootcamp', curriculum_name: `${brand.schoolShortName} curriculum`, workspace_id: null, start_date: cohort?.start_date || new Date().toISOString(), end_date: null },
    permissions: { can_manage_roster: staff, can_manage_schedule: staff, can_manage_learning_schedule: staff, can_grade: staff, can_announce: staff },
    ...(staff ? {
      attention: demoStaffDashboardForCohort(id).attention,
      counts: { invited: 0, joined: staffCohort?.students.length || 0, active_students: staffCohort?.students.length || 0, ungraded: staffCohort?.ungraded_count || 0, redos: 0, open_help: 0 },
      students: (staffCohort?.students || []).map((student) => ({ user_id: student.user_id, enrollment_id: student.user_id, full_name: student.full_name, email: student.email, status: 'active', invited_at: cohort?.start_date || null, joined_at: cohort?.start_date || null, invite_delivery_status: 'accepted', progress_percentage: student.progress_percentage, ungraded_count: student.ungraded_count, redo_count: student.redo_count, last_seen_at: student.last_seen_at })),
    } : { own_progress_percentage: demoDashboard.overall_progress?.percentage || 0 }),
    upcoming_events: [], recent_announcements: [],
  };
}

export default function CohortHomeScreen() {
  const styles = useStyles();
  const { colors: c } = useTheme();
  const router = useRouter();
  const { id } = useLocalSearchParams<{ id: string }>();
  const cohortId = Number(id);
  const attendanceRefresh = useLearnerAttendanceRefresh(cohortId);
  const auth = useCsgAuth();
  const { api, user, school, enrollments, schoolScope: sessionSchoolScope } = useSession();
  const schoolScope = resolveSchoolScope(sessionSchoolScope);
  const { cohorts, selectedCohortId, selectCohort } = useCohort();
  const syncedRouteId = useRef<number | null>(null);
  const { workspaces, selectWorkspace } = useWorkspace();
  const query = useQuery({
    queryKey: ['cohort-home', schoolScope, user?.id, cohortId],
    queryFn: ({ signal }) => auth.demo ? Promise.resolve({ home: demoHome(cohortId, Boolean(user?.is_staff)) }) : api.cohortHome(cohortId, signal),
    enabled: Boolean(user && Number.isInteger(cohortId) && cohortId > 0),
  });
  const home = query.data?.home;
  const reviewOffer = enrollments?.find((entry) => entry.cohort.id === cohortId)?.cohort.review_offer;
  const scopedWorkspace = workspaces.find((workspace) => workspace.cohort_id === cohortId);
  useEffect(() => {
    if (!home || syncedRouteId.current === cohortId || !cohorts.some((cohort) => cohort.id === cohortId)) return;
    syncedRouteId.current = cohortId;
    if (selectedCohortId === cohortId) return;
    const frame = requestAnimationFrame(() => void selectCohort(cohortId));
    return () => cancelAnimationFrame(frame);
  }, [cohortId, cohorts, home, selectedCohortId, selectCohort]);

  const openMessages = () => {
    if (scopedWorkspace) void selectWorkspace(scopedWorkspace.id);
    router.dismissTo('/messages');
  };
  const openSchedule = () => {
    router.push({ pathname: '/cohort/[id]/schedule', params: { id: String(cohortId) } });
  };
  const openGrading = () => router.push({ pathname: '/staff/grading', params: { cohort_id: String(cohortId) } });
  const openSupport = () => router.push({ pathname: '/staff/support', params: { cohort_id: String(cohortId) } });
  const openPeople = () => router.push({ pathname: '/staff/access', params: { cohort_id: String(cohortId) } });
  const openFiles = () => router.push(`/staff/files?cohort_id=${cohortId}` as Href);

  if (!Number.isInteger(cohortId) || cohortId <= 0) return <SafeAreaView style={styles.safe}><BackButton /><EmptyState title="Cohort unavailable" copy="Choose a cohort from Today to continue." /></SafeAreaView>;
  if (query.isPending && !home) return <SafeAreaView style={styles.safe}><BackButton /><LoadingState label="Opening cohort" /></SafeAreaView>;
  if (query.error && !home) return <SafeAreaView style={styles.safe}><BackButton /><ErrorState title={(query.error as { status?: number }).status === 403 ? 'No access' : 'Cohort unavailable'} message={(query.error as Error).message} retry={() => void query.refetch()} /></SafeAreaView>;
  if (!home) return null;
  const staff = Boolean(user?.is_staff);
  const students = home.students || [];
  const attention = home.attention?.students || [];

  return <SafeAreaView edges={['top']} style={styles.safe}>
    <View style={styles.topbar}><BackButton style={styles.back} /><Text style={styles.topTitle}>Cohort</Text><View style={styles.back} /></View>
    <ScrollView refreshControl={<RefreshControl refreshing={query.isRefetching || attendanceRefresh.isFetching} onRefresh={() => void Promise.all([query.refetch(), attendanceRefresh.refetch()])} tintColor={c.text.body} />} contentContainerStyle={styles.content}>
      <CohortSwitcher showHomeLink={false} navigateOnSelect />
      <View style={styles.hero}><Text style={styles.eyebrow}>{home.cohort.cohort_type.toUpperCase()} · {home.cohort.status.toUpperCase()}</Text><Text accessibilityRole="header" style={styles.title}>{home.cohort.name}</Text><Text style={styles.subtitle}>{home.cohort.curriculum_name}</Text><Text style={styles.heroDates}>{dateRange(home.cohort.start_date, home.cohort.end_date)}</Text></View>

      {!staff && !auth.demo && enrollments?.some((entry) => entry.cohort.id === cohortId && entry.cohort.features?.attendance === true) &&
        <LearnerAttendance key={cohortId} cohortId={cohortId} />}
      {staff && home.counts ? <>
        <View style={styles.metrics}><Metric value={home.counts.active_students} label="active students" /><Metric value={home.counts.ungraded} label="to grade" urgent={home.counts.ungraded > 0} /><Metric value={home.counts.open_help} label="need help" urgent={home.counts.open_help > 0} /></View>
        <View style={styles.section}><Text style={styles.sectionLabel}>PEOPLE & ACCESS</Text><Text style={styles.sectionTitle}>Know who is here</Text><View style={styles.peopleSplit}><View><Text style={styles.largeNumber}>{home.counts.joined}</Text><Text style={styles.smallCaption}>joined cohort</Text></View><View><Text style={styles.largeNumber}>{home.counts.invited}</Text><Text style={styles.smallCaption}>added, not yet opened</Text></View><Pressable accessibilityRole="button" accessibilityLabel="Manage cohort people" onPress={openPeople} style={styles.inlineAction}><ChevronRight color={c.text.body} size={23} /></Pressable></View>
          {students.slice(0, 4).map((student) => <RosterRow key={student.enrollment_id} student={student} onPress={() => router.push({ pathname: '/staff/student/[id]', params: { id: String(student.user_id), cohort_id: String(cohortId) } })} />)}
          <Action label="See full roster and invites" icon={Users} onPress={openPeople} />
          <Action label="Class and student files" icon={FolderOpen} onPress={openFiles} />
        </View>
        <View style={styles.section}><Text style={styles.sectionLabel}>NEXT TO DO</Text><Text style={styles.sectionTitle}>Teach with context</Text><View style={styles.actionStack}><Action label={`Grade work${home.counts.ungraded ? ` · ${home.counts.ungraded}` : ''}`} icon={ClipboardCheck} onPress={openGrading} /><Action label={`Help requests${home.counts.open_help ? ` · ${home.counts.open_help}` : ''}`} icon={LifeBuoy} onPress={openSupport} /><Action label="Cohort activity" icon={Activity} onPress={() => router.push({ pathname: '/activity', params: { feed: 'cohort', cohort_id: String(cohortId), name: home.cohort.name } })} /><Action label="Class messages" icon={MessageSquare} onPress={openMessages} /><Action label="Post update" icon={Bell} onPress={() => router.push({ pathname: '/updates', params: { cohort_id: String(cohortId) } })} /></View>
          <StaffAttention students={attention} cohortId={cohortId} />
        </View>
      </> : <>
        <View style={styles.studentProgress}><Text style={styles.sectionLabel}>YOUR PROGRESS</Text><Text style={styles.studentPercent}>{Math.round(home.own_progress_percentage || 0)}%</Text><Text style={styles.supportText}>{reviewOffer == null ? 'Keep going at your own pace. Your lessons and feedback live in this cohort.' : 'Pick up where you left off in the curriculum.'}</Text></View>
        <View style={styles.actionStack}><Action label="Continue learning" icon={BookOpen} onPress={() => router.dismissTo('/learn')} /><Action label="Class messages" icon={MessageSquare} onPress={openMessages} /><Action label="Updates" icon={Bell} onPress={() => router.dismissTo('/updates')} /></View>
      </>}

      <View style={styles.section}><Text style={styles.sectionLabel}>SCHEDULE</Text><Text style={styles.sectionTitle}>Coming up</Text>{home.upcoming_events.length ? home.upcoming_events.slice(0, 3).map((event) => <View key={`${event.office_hour_id}:${event.starts_at}`} style={styles.event}><View style={styles.eventIcon}><CalendarDays color={c.text.body} size={19} /></View><View style={styles.flex}><Text style={styles.eventTitle}>{event.title}</Text><Text style={styles.eventTime}>{formatViewerDateTime(event.starts_at, { weekday: true, fallback: event.starts_at, timeZone: event.timezone })} · {event.event_kind === 'live_class' ? 'Live class' : event.event_kind === 'office_hours' ? 'Office hours' : 'Session'}</Text><ScheduledSessionCalendar session={event} schoolSlug={school?.slug} path={user?.is_staff ? `/admin/cohorts/${cohortId}` : `/cohorts/${cohortId}`} /></View></View>) : <Text style={styles.emptyText}>No upcoming sessions have been scheduled.</Text>}{staff && home.permissions.can_manage_schedule && <Action label="Schedule" icon={Clock3} onPress={openSchedule} />}</View>
      <View style={styles.section}><Text style={styles.sectionLabel}>COMMUNICATION</Text><Text style={styles.sectionTitle}>Latest updates</Text>{home.recent_announcements.length ? home.recent_announcements.slice(0, 3).map((announcement) => <Pressable key={announcement.id} accessibilityRole="button" onPress={() => router.dismissTo({ pathname: '/updates', params: { cohort_id: String(cohortId), announcement_id: String(announcement.id) } })} style={styles.announcement}><Bell color={c.text.body} size={17} /><View style={styles.flex}><Text style={styles.eventTitle}>{announcement.title}</Text><Text style={styles.eventTime}>{announcement.published_at ? dateTime(announcement.published_at) : 'Draft'}</Text></View><ChevronRight color={c.text.muted} size={18} /></Pressable>) : <Text style={styles.emptyText}>Updates for this cohort will appear here.</Text>}</View>
      {user?.role === 'admin' && home.permissions.can_manage_learning_schedule && <Action label="Learning schedule and releases" icon={BookOpen} onPress={() => router.dismissTo('/learn' as Href)} />}
    </ScrollView>
  </SafeAreaView>;
}

function RosterRow({ student, onPress }: { student: NonNullable<CohortHome['students']>[number]; onPress: () => void }) {
  const styles = useStyles();
  const { colors: c } = useTheme();
  const clock = useLearnerLocalTime(student.full_name, student.time_zone);
  return <Pressable accessibilityRole="button" accessibilityLabel={`Open ${student.full_name}`} {...(clock ? { accessibilityValue: { text: clock } } : {})} onPress={onPress} style={styles.person}>
    <View style={styles.avatar}><Text style={styles.avatarText}>{initials(student.full_name)}</Text></View>
    <View style={styles.flex}>
      <Text style={styles.personName}>{student.full_name}</Text>
      <LearnerLocalTimeText text={clock} />
      <Text style={styles.personMeta}>{student.joined_at ? 'Joined cohort' : 'Added, not yet opened'} · {Math.round(student.progress_percentage)}% complete</Text>
      {student.invite_delivery_status !== 'accepted' && <Text style={styles.personMeta}>Account {inviteLabel(student.invite_delivery_status)}</Text>}
    </View>
    <ChevronRight color={c.text.muted} size={18} />
  </Pressable>;
}

function Action({ label, icon: Icon, onPress }: { label: string; icon: LucideIcon; onPress: () => void }) {
  const styles = useStyles();
  const { colors: c } = useTheme(); return <Pressable accessibilityRole="button" accessibilityLabel={label} onPress={onPress} style={styles.action}><View style={styles.actionIcon}><Icon color={c.text.body} size={20} /></View><Text style={styles.actionText}>{label}</Text><ArrowRight color={c.text.muted} size={18} /></Pressable>; }
function Metric({ value, label, urgent = false }: { value: number; label: string; urgent?: boolean }) {
  const styles = useStyles(); return <View style={styles.metric}><Text style={[styles.metricNumber, urgent && styles.metricUrgent]}>{value}</Text><Text style={styles.metricLabel}>{label}</Text></View>; }
function initials(value: string) { return value.split(/\s+/).slice(0, 2).map((part) => part[0]).join('').toUpperCase(); }
function inviteLabel(value: string) { return ({ not_sent: 'invite not sent', queued: 'invite queued', sent: 'invite sent', failed: 'invite failed' } as Record<string, string>)[value] || value; }
function dateTime(value: string) { return formatCourseDateTime(value, { weekday: true, fallback: value }); }
function dateRange(start: string, end: string | null) { const startLabel = formatCourseDate(start, { withYear: true, fallback: start }); return end ? `${startLabel} – ${formatCourseDate(end, { withYear: true, fallback: end })}` : `Started ${startLabel}`; }

const useStyles = makeStyles(({ colors: c, radius, shadow }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: c.surface.page },
  topbar: { minHeight: 56, borderBottomWidth: StyleSheet.hairlineWidth, borderBottomColor: c.border.subtle, flexDirection: 'row', alignItems: 'center', paddingHorizontal: 10 },
  back: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },
  topTitle: { flex: 1, textAlign: 'center', color: c.text.strong, fontFamily: fonts.bold, fontSize: 16 },
  content: { padding: 16, paddingBottom: 100, gap: 14 },
  flex: { flex: 1, minWidth: 0 },
  focusNotice: { minHeight: 44, flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', backgroundColor: c.status.warning.bg, borderRadius: radius.control, paddingHorizontal: 14 },
  focusText: { color: c.status.warning.fg, fontFamily: fonts.semibold, fontSize: 13 },
  hero: { paddingTop: 6, paddingBottom: 4 },
  eyebrow: { color: c.text.muted, fontFamily: fonts.semibold, fontSize: 12 },
  title: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 28, lineHeight: 35, letterSpacing: -0.7, marginTop: 3 },
  subtitle: { color: c.text.body, fontFamily: fonts.medium, fontSize: 14, marginTop: 4 },
  heroDates: { color: c.text.muted, fontFamily: fonts.regular, fontSize: 13, marginTop: 5 },
  metrics: { flexDirection: 'row', gap: 8 },
  metric: { flex: 1, minHeight: 88, backgroundColor: c.surface.raised, borderColor: c.border.subtle, borderWidth: StyleSheet.hairlineWidth, borderRadius: radius.card, padding: 12, justifyContent: 'space-between', ...shadow.raised },
  metricNumber: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 23, fontVariant: ['tabular-nums'] },
  metricUrgent: { color: c.status.danger.fg },
  metricLabel: { color: c.text.body, fontFamily: fonts.semibold, fontSize: 12, lineHeight: 16 },
  section: { gap: 10, marginTop: 10 },
  sectionLabel: { color: c.text.muted, fontFamily: fonts.semibold, fontSize: 12 },
  sectionTitle: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 20, marginTop: -4 },
  peopleSplit: { minHeight: 82, backgroundColor: c.surface.raised, borderRadius: radius.card, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, paddingHorizontal: 16, flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', ...shadow.raised },
  largeNumber: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 22, fontVariant: ['tabular-nums'] },
  smallCaption: { color: c.text.muted, fontFamily: fonts.medium, fontSize: 12 },
  inlineAction: { width: 44, height: 44, borderRadius: radius.control, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center' },
  person: { minHeight: 64, paddingHorizontal: 12, backgroundColor: c.surface.raised, borderColor: c.border.subtle, borderWidth: StyleSheet.hairlineWidth, borderRadius: radius.card, flexDirection: 'row', alignItems: 'center', gap: 11, ...shadow.raised },
  avatar: { width: 38, height: 38, borderRadius: radius.control, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center' },
  avatarText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 13 },
  personName: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15 },
  personMeta: { color: c.text.body, fontFamily: fonts.regular, fontSize: 13, marginTop: 2 },
  actionStack: { gap: 8 },
  action: { minHeight: 58, flexDirection: 'row', alignItems: 'center', gap: 11, paddingHorizontal: 12, borderRadius: radius.card, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, backgroundColor: c.surface.raised, ...shadow.raised },
  actionIcon: { width: 38, height: 38, borderRadius: radius.control, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center' },
  actionText: { flex: 1, color: c.text.strong, fontFamily: fonts.bold, fontSize: 15 },
  supportText: { color: c.text.body, fontFamily: fonts.regular, fontSize: 14, lineHeight: 20 },
  studentProgress: { minHeight: 136, backgroundColor: c.surface.raised, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, borderRadius: radius.card, padding: 16, gap: 6, ...shadow.raised },
  studentPercent: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 36, fontVariant: ['tabular-nums'] },
  event: { minHeight: 62, flexDirection: 'row', alignItems: 'center', gap: 11, paddingHorizontal: 12, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, borderRadius: radius.card, backgroundColor: c.surface.raised, ...shadow.raised },
  eventIcon: { width: 38, height: 38, borderRadius: radius.control, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center' },
  eventTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15 },
  eventTime: { color: c.text.body, fontFamily: fonts.regular, fontSize: 13, marginTop: 2 },
  announcement: { minHeight: 60, flexDirection: 'row', alignItems: 'center', gap: 12, paddingHorizontal: 14, backgroundColor: c.surface.raised, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, borderRadius: radius.card, ...shadow.raised },
  emptyText: { color: c.text.body, fontFamily: fonts.regular, fontSize: 14, lineHeight: 20, paddingVertical: 10 },
}));
