import { LiveClassCalendar } from '@/components/add-to-calendar';
import { ClosedWorkRecovery, closedRequiredWork } from '@/components/closed-work-recovery';
import { StudentTodayV2 } from '@/components/student-today-v2';
import { SearchHeaderButton } from '@/components/search-header-button';
import { brand } from '../../../lib/brand'
import { useSchoolBrand } from '@/lib/school-brand';
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { themedAlert as Alert } from '@/lib/alerts';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { useQuery } from '@tanstack/react-query';
import { useRouter, type Href } from 'expo-router';
import { ArrowRight, BadgeCheck, BookOpen, CalendarCheck, CalendarClock, ClipboardCheck, Clock3, ExternalLink, FolderOpen, Hourglass, LifeBuoy, Mail, Megaphone, MessageSquare, RefreshCw, RotateCcw, Users, type LucideIcon } from 'lucide-react-native';
import { useEffect, useState } from 'react';
import { AppState, Linking, Platform, RefreshControl, ScrollView, StyleSheet, Text, useWindowDimensions, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { Button } from '@/components/ui/button';

import { InstructorToday } from '@/components/instructor-today';
import { StaffAttention } from '@/components/staff-attention';
import { LearningCard, ProgressBar, SectionHeading } from '@/components/learning-ui';
import { ErrorState, LoadingState } from '@/components/screen-states';
import { WeeklyPlanCard } from '@/components/weekly-plan';
import { CohortSwitcher } from '@/components/cohort-switcher';
import { fontScaleLimits, fonts, tabularNums, typography } from '@/constants/csg-theme';
import { formatCourseDateTime, formatViewerDateTime } from '@/lib/course-time';
import { markdownExcerpt } from '@/lib/plain-text';
import { demoDashboard, demoWeeklyPlan } from '@/lib/demo-learning';
import { demoStaffDashboardForCohort } from '@/lib/demo-staff';
import { openAuthenticatedWebPage, openExternalPage } from '@/lib/external-links';
import { isStudentDashboard, learningKeys } from '@/lib/learning';
import { lessonStatus } from '@/lib/learning-status';
import { gradeLabel } from '@/lib/display-labels';
import type { StaffDashboard, StudentDashboard } from '@/lib/types';
import { useCsgAuth } from '@/providers/auth-provider';
import { useSession } from '@/providers/session-provider';
import { useCohort } from '@/providers/cohort-provider';

function hasPendingPurchases(dashboard?: StudentDashboard | StaffDashboard) {
  return Boolean(dashboard && isStudentDashboard(dashboard) && !dashboard.enrolled && dashboard.pending_purchases?.length);
}

export default function TodayScreen() {
  const styles = useStyles();
  const { colors: c, statusTones } = useTheme();
  useSchoolBrand();
  const router = useRouter();
  const { fontScale } = useWindowDimensions();
  const largeText = fontScale >= 1.5;
  const auth = useCsgAuth();
  const { api, user, school } = useSession();
  const { selectedCohortId, selectedCohort, refresh: refreshCohorts } = useCohort();
  const [openingWebPath, setOpeningWebPath] = useState<string | null>(null);
  const query = useQuery({
    queryKey: learningKeys.dashboard(user?.id || 0, selectedCohortId),
    queryFn: ({ signal }) => auth.demo ? Promise.resolve({ dashboard: user?.is_staff ? demoStaffDashboardForCohort(selectedCohortId) : demoDashboard }) : api.dashboard(signal, selectedCohortId),
    enabled: Boolean(user),
    // Recheck restored pending purchases even while the snapshot is still fresh.
    refetchOnMount: ({ state }) => hasPendingPurchases(state.data?.dashboard) ? 'always' : true,
  });
  const dashboard = query.data?.dashboard;
  const refreshPendingPurchases = Boolean(user && !auth.demo && hasPendingPurchases(dashboard));
  const { refetch: refetchDashboard } = query;
  useEffect(() => {
    if (!refreshPendingPurchases) return;
    let previousState = AppState.currentState;
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'active' && previousState !== 'active') void refetchDashboard({ cancelRefetch: false });
      previousState = state;
    });
    return () => subscription.remove();
  }, [refreshPendingPurchases, refetchDashboard]);

  const hasUpcomingMeeting = Boolean(dashboard && isStudentDashboard(dashboard) && dashboard.has_upcoming_private_meeting);
  const meetingsQuery = useQuery({
    queryKey: learningKeys.privateMeetings(user?.id || 0),
    queryFn: ({ signal }) => api.privateMeetings(signal),
    enabled: Boolean(user && !user.is_staff && !auth.demo && hasUpcomingMeeting),
  });
  const weeklyQuery = useQuery({
    queryKey: learningKeys.weeklyPlan(user?.id || 0, selectedCohortId),
    queryFn: ({ signal }) => auth.demo ? Promise.resolve({ weekly_plan: demoWeeklyPlan }) : api.weeklyPlan(signal, selectedCohortId),
    enabled: Boolean(user && !user.is_staff),
  });
  const weeklyPlan = weeklyQuery.data?.weekly_plan;

  const refresh = () => void Promise.all([
    refreshCohorts(), query.refetch(), user?.is_staff ? Promise.resolve() : weeklyQuery.refetch(),
    hasUpcomingMeeting && !auth.demo ? meetingsQuery.refetch() : Promise.resolve(),
  ]);

  if (query.isPending && !dashboard) return <SafeAreaView style={styles.safe}><LoadingState variant="skeleton" label="Loading today" /></SafeAreaView>;
  if (query.error && !dashboard) return <SafeAreaView style={styles.safe}><ErrorState message={(query.error as Error).message} retry={() => void query.refetch()} /></SafeAreaView>;

  if (!dashboard || !isStudentDashboard(dashboard)) {
    const cohorts = dashboard && 'cohorts' in dashboard ? dashboard.cohorts : [];
    const students = cohorts.flatMap((cohort) => cohort.students.map((student) => ({ ...student, cohort_id: cohort.cohort.id, cohort_name: cohort.cohort.name })));
    const attention = dashboard && 'attention' in dashboard ? dashboard.attention : undefined;
    const ungraded = attention?.summary.ungraded_count || 0;
    const redos = attention?.summary.redo_count || 0;
    return <SafeAreaView edges={['top']} style={styles.safe}><ScrollView refreshControl={<RefreshControl refreshing={query.isRefetching} onRefresh={refresh} tintColor={c.text.body} />} contentContainerStyle={styles.content}>
      {query.isError && <View style={styles.offline}><Text style={styles.offlineText}>Showing saved staff data. Pull to reconnect.</Text></View>}
      <View style={styles.topRow}><CohortSwitcher compact /><SearchHeaderButton inline /></View>
      {dashboard && 'today' in dashboard && dashboard.today ? <InstructorToday today={dashboard.today} redoCount={redos} /> : <>      <View style={styles.heroBlock}><Text accessibilityRole="header" maxFontSizeMultiplier={fontScaleLimits.display} style={styles.heroTitle}>Good {dayPart()}, {firstName(dashboard?.user.full_name || user?.full_name || '')}</Text><Text maxFontSizeMultiplier={fontScaleLimits.content} style={styles.heroCopy}>See who needs a response, review work, and move the class forward from your phone.</Text></View>
      <View style={[styles.metricGrid, largeText && styles.singleColumn]}><MetricCard icon={Clock3} value={ungraded} label="waiting for review" onPress={() => router.push('/(app)/(tabs)/grading?filter=ungraded')} tone="pending" large={largeText} /><MetricCard icon={RotateCcw} value={redos} label="redo requests" onPress={() => router.push('/(app)/(tabs)/grading?filter=redo')} tone="warning" large={largeText} /><MetricCard icon={Users} value={students.length} label="active students" tone="success" large={largeText} /></View>
      {attention ? <StaffAttention students={attention.students} limit={8} cohortId={selectedCohortId} /> : <ErrorState message="Attention data unavailable. Pull to refresh." retry={() => void query.refetch()} />}
</>}
      <View style={styles.section}><SectionHeading title="Quick actions" /><View style={[styles.quickGrid, largeText && styles.singleColumn]}><QuickAction icon={Users} label="Student access" large={largeText} onPress={() => router.push('/staff/access')} /><QuickAction icon={LifeBuoy} label="Support" large={largeText} onPress={() => router.push('/staff/support' as Href)} /></View><View style={[styles.quickGrid, largeText && styles.singleColumn]}><QuickAction icon={ClipboardCheck} label="Grade work" large={largeText} onPress={() => router.push('/staff/grading')} /><QuickAction icon={MessageSquare} label="Messages" large={largeText} onPress={() => router.push('/messages')} /></View><View style={[styles.quickGrid, largeText && styles.singleColumn]}><QuickAction icon={BookOpen} label="Curriculum library" large={largeText} onPress={() => router.push('/learn')} /><QuickAction icon={ExternalLink} label="Full staff tools" large={largeText} onPress={() => void openAuthenticatedWebPage(api, '/admin').catch((error) => Alert.alert('Could not open staff tools', (error as Error).message))} /></View><View style={[styles.quickGrid, largeText && styles.singleColumn]}><QuickAction icon={FolderOpen} label="Cohort files" large={largeText} onPress={() => router.push(`/staff/files${selectedCohortId ? `?cohort_id=${selectedCohortId}` : ''}` as Href)} /></View></View>
    </ScrollView></SafeAreaView>;
  }

  if (!dashboard.enrolled) {
    const pendingPurchases = dashboard.pending_purchases || [];
    const openWeb = async (path: string, fallbackUrl?: string) => {
      setOpeningWebPath(path);
      try {
        await openAuthenticatedWebPage(api, path);
      } catch (error) {
        if (fallbackUrl) {
          await openExternalPage(fallbackUrl).catch(() => Alert.alert('Could not open the web app', (error as Error).message));
        } else {
          Alert.alert('Could not open the web app', (error as Error).message);
        }
      } finally {
        setOpeningWebPath(null);
      }
    };
    // App Store Guideline 3.1.1: no web purchase prompts or catalog links on iOS. Past receipts stay read-only in Profile.
    const webPurchaseLinks = Platform.OS !== 'ios';
    const emailSupport = (subject: string) => void Linking.openURL(`mailto:${brand.supportEmail}?subject=${encodeURIComponent(subject)}`).catch(() => Alert.alert('Contact support', `Email ${brand.supportEmail} for help.`));

    return (
      <SafeAreaView edges={['top']} style={styles.safe}>
        <ScrollView refreshControl={<RefreshControl refreshing={query.isRefetching} onRefresh={refresh} tintColor={c.text.body} />} contentContainerStyle={styles.content}>
          <View style={styles.topRow}><CohortSwitcher compact /><SearchHeaderButton inline /></View>
          {pendingPurchases.length > 0 ? (
            <View style={styles.stack}>
              {pendingPurchases.map((purchase) => {
                const statusPath = `/courses?checkout=return&purchase_id=${purchase.id}&offering_id=${purchase.cohort_id}`;
                return (
                  <View key={purchase.id} style={styles.notOpen} testID={`pending-purchase-${purchase.id}`}>
                    <View style={styles.cardTop}>
                      <View style={styles.notOpenIcon}><Hourglass color={c.text.body} size={21} /></View>
                      <View style={styles.flex}>
                        <Text accessibilityRole="header" style={styles.cardTitle}>Confirming your enrollment in {purchase.course_name}</Text>
                        <Text style={styles.notOpenCopy}>{webPurchaseLinks
                          ? 'Your purchase is still being confirmed. Check its status on the web before trying another payment.'
                          : 'Your enrollment is still being confirmed. Refresh in a moment, or contact support if it doesn’t appear.'}</Text>
                      </View>
                    </View>
                    {webPurchaseLinks && (
                      <Button
                        label="Check enrollment on the web"
                        loading={openingWebPath === statusPath}
                        disabled={openingWebPath !== null}
                        onPress={() => void openWeb(statusPath, `${brand.appUrl}${statusPath}`)}
                      />
                    )}
                    <Pressable accessibilityRole="button" onPress={refresh} style={({ pressed }) => [styles.secondaryButton, pressed && styles.pressed]}>
                      <RefreshCw color={c.text.strong} size={17} />
                      <Text style={styles.secondaryButtonText}>Refresh status</Text>
                    </Pressable>
                    <Pressable accessibilityRole="button" onPress={() => emailSupport(`Enrollment help (reference #${purchase.id})`)} style={({ pressed }) => [styles.secondaryButton, pressed && styles.pressed]}>
                      <Mail color={c.text.strong} size={17} />
                      <Text style={styles.secondaryButtonText}>Contact support</Text>
                    </Pressable>
                  </View>
                );
              })}
            </View>
          ) : (
            <View style={styles.notOpen} testID="unenrolled-empty-state">
              <View style={styles.cardTop}>
                <View style={styles.notOpenIcon}><BookOpen color={c.text.body} size={21} /></View>
                <View style={styles.flex}>
                  <Text accessibilityRole="header" style={styles.cardTitle}>No course yet</Text>
                  <Text style={styles.notOpenCopy}>
                    {dashboard.catalog_enabled && webPurchaseLinks
                      ? `Browse open courses on the web or contact ${brand.schoolName} for help getting started.`
                      : `Your account isn’t enrolled in a course yet. Contact ${brand.schoolName} if you expected to see your class here.`}
                  </Text>
                </View>
              </View>
              {dashboard.catalog_enabled && webPurchaseLinks && (
                <Button
                  label="Browse courses on the web"
                  loading={openingWebPath === '/courses'}
                  disabled={openingWebPath !== null}
                  onPress={() => void openWeb('/courses', `${brand.appUrl}/courses`)}
                />
              )}
              <Pressable accessibilityRole="button" onPress={() => emailSupport(`${brand.productName} enrollment help`)} style={({ pressed }) => [styles.secondaryButton, pressed && styles.pressed]}>
                <Mail color={c.text.strong} size={17} />
                <Text style={styles.secondaryButtonText}>Contact support ({brand.supportEmail})</Text>
              </Pressable>
            </View>
          )}
        </ScrollView>
      </SafeAreaView>
    );
  }

  const paused = dashboard.enrollment_status === 'paused';
  const library = dashboard.cohort?.cohort_type === 'alumni' && !dashboard.personal_plan;
  const libraryLessons = dashboard.modules?.flatMap((mod) => mod.lessons).filter((lesson) => lesson.available) || [];
  const libraryFirst = libraryLessons.find((lesson) => lesson.id === dashboard.continue_lesson?.id) || libraryLessons.find((lesson) => !lesson.completed) || libraryLessons[0];
  const progress = dashboard.overall_progress?.percentage || 0;
  const modules = dashboard.modules || [];
  // Enrolled but nothing assigned yet: say so plainly instead of "caught up" and 100% of nothing.
  const courseNotOpen = modules.length === 0 || modules.every((mod) => mod.lessons.length === 0);
  const awaitingReviewCount = modules.reduce((sum, mod) => sum + mod.lessons.filter((lesson) => lessonStatus(lesson) === 'awaiting_review').length, 0);
  const showWeeklyPlan = !paused && !library && Boolean((!courseNotOpen || weeklyPlan?.plan_kind === 'self_paced') && weeklyPlan?.enrolled && (!selectedCohortId || weeklyPlan.cohort?.id === selectedCohortId));
  // One progress number on Today: the week's required work when the plan shows it, otherwise the course.
  const showCourseProgress = !paused && !library && !courseNotOpen && !(showWeeklyPlan && weeklyPlan?.mode !== 'library' && (weeklyPlan?.summary?.required_count || 0) > 0);
  const showWeeklyFallback = !courseNotOpen && !weeklyQuery.isPending && !showWeeklyPlan;
  const showRedoFallback = !dashboard.student_today && !paused && !library && !courseNotOpen && !weeklyQuery.isPending && (!showWeeklyPlan || !weeklyPlan?.redos?.length);
  return (
    <SafeAreaView edges={['top']} style={styles.safe}>
      <ScrollView refreshControl={<RefreshControl refreshing={query.isRefetching || weeklyQuery.isRefetching} onRefresh={refresh} tintColor={c.text.body} />} contentContainerStyle={styles.content}>
        {(query.isError || weeklyQuery.isError) && <View style={styles.offline}><Text style={styles.offlineText}>Showing saved learning data. Pull to reconnect.</Text></View>}
        <View style={styles.topRow}><CohortSwitcher compact /><SearchHeaderButton inline /></View>
        <View style={styles.heroBlock}><Text accessibilityRole="header" maxFontSizeMultiplier={fontScaleLimits.display} style={styles.heroTitle}>Good {dayPart()}, {firstName(dashboard.user.full_name)}</Text><Text maxFontSizeMultiplier={fontScaleLimits.content} style={styles.heroCopy}>{dashboard.cohort?.name || `${brand.schoolName}`} · focus on the next useful step.</Text></View>
        {dashboard.student_today && dashboard.cohort && !paused && !library && !courseNotOpen ? <StudentTodayV2 dashboard={dashboard} githubApp={Boolean(selectedCohort?.features?.github_app)} refresh={refresh} /> : paused ? <View style={styles.notOpen}><Text style={styles.cardTitle}>Your enrollment is paused{dashboard.paused_since ? ` since ${dashboard.paused_since}` : ''}. Your work is saved.</Text><Text style={styles.notOpenCopy}>You can read lessons, submissions and feedback, but you can’t hand in work while paused.</Text>{dashboard.continue_lesson && <Pressable accessibilityRole="button" accessibilityLabel={`Read ${dashboard.continue_lesson.title}`} onPress={() => router.push(`/lesson/${dashboard.continue_lesson!.id}`)} style={({ pressed }) => [styles.secondaryButton, pressed && styles.pressed]} testID="paused-next-lesson"><BookOpen color={c.text.strong} size={17} /><Text numberOfLines={1} style={[styles.secondaryButtonText, styles.flexShrink]}>Read next: {dashboard.continue_lesson.title}</Text></Pressable>}{dashboard.cohort && <Pressable accessibilityRole="button" onPress={() => router.push(`/my-work?cohort_id=${dashboard.cohort!.id}` as Href)} style={styles.secondaryButton}><Text style={styles.secondaryButtonText}>View past work</Text></Pressable>}<Pressable accessibilityRole="button" onPress={async () => {
            try {
              if (dashboard.support_instructor_id && dashboard.cohort) {
                const result = await api.createCohortDm(dashboard.cohort.id, [dashboard.support_instructor_id]);
                router.push(`/conversation/dm/${result.direct_conversation.id}`);
              } else await Linking.openURL(`mailto:${brand.supportEmail}`);
            } catch {
              Alert.alert('Could not message staff', `Try again or email ${brand.supportEmail}.`, [
                { text: 'Cancel', style: 'cancel' },
                { text: 'Email support', onPress: () => void Linking.openURL(`mailto:${brand.supportEmail}`).catch(() => Alert.alert('Email support', `Email ${brand.supportEmail} for help.`)) },
              ]);
            }
          }} style={styles.secondaryButton}><Text style={styles.secondaryButtonText}>Ask about resuming</Text></Pressable></View> : library ? <LearningCard onPress={libraryFirst ? () => router.push(`/lesson/${libraryFirst.id}`) : undefined}><Text style={styles.cardTitle}>{libraryFirst ? `${dashboard.continue_lesson?.id === libraryFirst.id || libraryLessons.some((lesson) => lesson.completed) ? 'Continue' : 'Start with'} ${libraryFirst.title}` : 'Explore your learning library'}</Text><Text style={styles.cardMeta}>Browse lessons and recordings at your own pace.</Text></LearningCard> : courseNotOpen && showWeeklyPlan && weeklyPlan?.plan_kind === 'self_paced' ? null : courseNotOpen ? <View accessibilityRole="summary" style={styles.notOpen} testID="course-not-open">
          <View style={styles.cardTop}><View style={styles.notOpenIcon}><Hourglass color={c.text.body} size={21} /></View><View style={styles.flex}><Text style={styles.cardTitle}>Your course isn’t open yet</Text><Text style={styles.notOpenCopy}>Your lessons will appear here as soon as your instructor opens them. If you expected to start already, message your instructor.</Text></View></View>
          <Pressable accessibilityRole="button" accessibilityLabel="Message your instructor" onPress={() => { void (async () => {
            if (!dashboard.support_instructor_id || !dashboard.cohort) { router.navigate('/messages'); return; }
            try {
              const result = await api.createCohortDm(dashboard.cohort.id, [dashboard.support_instructor_id]);
              router.push(`/conversation/dm/${result.direct_conversation.id}`);
            } catch (error) { Alert.alert('Could not open message', (error as Error).message); }
          })(); }} style={({ pressed }) => [styles.secondaryButton, pressed && styles.pressed]}><MessageSquare color={c.text.strong} size={17} /><Text style={styles.secondaryButtonText}>Message your instructor</Text></Pressable>
        </View> : !dashboard.continue_lesson && closedRequiredWork(dashboard).length ? <ClosedWorkRecovery dashboard={dashboard} /> : <LearningCard onPress={dashboard.continue_lesson ? () => router.push(`/lesson/${dashboard.continue_lesson!.id}`) : undefined} label={dashboard.continue_lesson ? `Continue ${dashboard.continue_lesson.title}` : undefined}>
          <View style={styles.cardTop}><View style={styles.continueIcon}>{!dashboard.continue_lesson && awaitingReviewCount > 0 ? <Clock3 color={statusTones.pending.text} size={21} /> : <BookOpen color={c.text.body} size={21} />}</View><View style={styles.flex}><Text style={styles.cardKicker}>NEXT BEST ACTION</Text><Text style={styles.cardTitle}>{dashboard.continue_lesson?.title || (awaitingReviewCount > 0 ? 'Everything open is submitted' : 'You’re caught up')}</Text><Text style={styles.cardMeta}>{dashboard.continue_lesson ? 'Continue your current lesson' : awaitingReviewCount > 0 ? `Your instructor is reviewing ${awaitingReviewCount === 1 ? 'one piece of work' : `${awaitingReviewCount} pieces of work`}.` : 'New lessons will appear here when they open.'}</Text></View>{dashboard.continue_lesson && <ArrowRight color={c.text.body} size={20} />}</View>
          {showCourseProgress && <><View style={styles.progressCopy}><Text style={styles.progressLabel}>Course progress</Text><Text style={styles.progressValue}>{Math.round(progress)}%</Text></View><ProgressBar value={progress} label="Course progress" /></>}
        </LearningCard>}

        {library && <View style={styles.section}><SectionHeading title="Recently added" /><View style={styles.stack}>{dashboard.modules?.flatMap((mod) => mod.lessons).filter((lesson) => lesson.available).sort((a, b) => Date.parse(b.added_at || '') - Date.parse(a.added_at || '')).slice(0, 5).map((lesson) => <LearningCard key={lesson.id} onPress={() => router.push(`/lesson/${lesson.id}`)}><Text style={styles.cardTitle}>{lesson.title}</Text></LearningCard>)}</View></View>}
        {(() => {
          const canBookMeetings = !paused && !library && dashboard.capabilities?.features?.private_meetings !== false && Boolean(dashboard.private_meetings_enabled);
          if (!canBookMeetings && !hasUpcomingMeeting) return null;
          const now = Date.now();
          const meetingCohort = hasUpcomingMeeting ? meetingsQuery.data?.cohorts.find((cohort) => cohort.id === dashboard.cohort?.id) : undefined;
          const booking = meetingCohort?.bookings.filter((item) => item.status === 'confirmed' && Date.parse(item.ends_at) > now)
            .sort((a, b) => Date.parse(a.starts_at) - Date.parse(b.starts_at))[0];
          const scheduledTime = booking ? formatViewerDateTime(booking.starts_at, { weekday: true, fallback: '', timeZone: meetingCohort?.timezone }) : '';
          const title = hasUpcomingMeeting ? 'Your scheduled meeting' : 'Book your weekly meeting';
          const copy = hasUpcomingMeeting ? scheduledTime || 'View, join, or cancel your upcoming one-to-one meeting.' : 'Choose a time for your weekly one-to-one meeting.';
          const hint = hasUpcomingMeeting ? 'View your scheduled meeting in the app' : 'Choose your weekly meeting in the app';
          const path = dashboard.cohort?.id ? `/meetings?cohort_id=${dashboard.cohort.id}` : '/meetings';
          return <Pressable accessibilityRole="button" accessibilityLabel={scheduledTime ? `${title}, ${scheduledTime}` : title} accessibilityHint={hint} onPress={() => router.push(path as Href)} style={({ pressed }) => [styles.meetings, pressed && styles.pressed]} testID="book-private-hour"><View style={styles.meetingsIcon}><CalendarCheck color={c.text.onAction} size={20} /></View><View style={styles.flex}><Text style={styles.cardTitle}>{title}</Text><Text style={styles.cardMeta}>{copy}</Text></View><ArrowRight color={c.text.body} size={18} /></Pressable>;
        })()}

        {!dashboard.student_today && !paused && !library && !courseNotOpen && dashboard.continue_lesson && <ClosedWorkRecovery dashboard={dashboard} />}
        {showWeeklyPlan && weeklyPlan && <WeeklyPlanCard plan={weeklyPlan} schoolSlug={school?.slug} />}

        {showRedoFallback && !!dashboard.action_items?.length && <View style={styles.section}><SectionHeading eyebrow="Needs attention" title="Feedback to act on" /><View style={styles.stack}>{dashboard.action_items.map((item) => <LearningCard key={item.submission_id} onPress={() => router.push(`/lesson/${item.lesson_id}${item.cohort_id || dashboard.cohort?.id ? `?cohort_id=${item.cohort_id || dashboard.cohort!.id}` : ''}${item.content_block_id ? `${item.cohort_id || dashboard.cohort?.id ? '&' : '?'}block_id=${item.content_block_id}` : ''}`)} label={`Open redo for ${item.lesson_title}`}><View style={styles.row}><View style={styles.redoIcon}><RotateCcw color={c.text.body} size={18} /></View><View style={styles.flex}><Text style={styles.cardTitle}>{item.lesson_title}</Text><Text style={styles.cardMeta}>{item.content_block_title}</Text>{item.feedback && <Text numberOfLines={3} style={styles.feedback}>{markdownExcerpt(item.feedback)}</Text>}</View><ArrowRight color={c.text.body} size={18} /></View></LearningCard>)}</View></View>}

        {!!dashboard.recently_graded?.length && <View style={styles.section}><SectionHeading eyebrow="Instructor feedback" title="Recently graded" /><View style={styles.stack}>{dashboard.recently_graded.map((item) => <LearningCard key={item.submission_id} onPress={() => router.push(`/lesson/${item.lesson_id}${item.cohort_id || dashboard.cohort?.id ? `?cohort_id=${item.cohort_id || dashboard.cohort!.id}` : ''}${item.content_block_id ? `${item.cohort_id || dashboard.cohort?.id ? '&' : '?'}block_id=${item.content_block_id}` : ''}`)} label={`Review feedback for ${item.lesson_title}`}><View style={styles.row}><View style={styles.gradeIcon}><BadgeCheck color={c.status.success.fg} size={19} /></View><View style={styles.flex}><View style={styles.gradeRow}><Text style={styles.cardTitle}>{item.lesson_title}</Text><Text style={styles.grade}>Reviewed · {gradeLabel(item.grade)}</Text></View><Text style={styles.cardMeta}>{item.content_block_title}</Text>{item.feedback && <Text numberOfLines={3} style={styles.feedback}>{markdownExcerpt(item.feedback)}</Text>}</View><ArrowRight color={c.text.muted} size={18} /></View></LearningCard>)}</View></View>}

        {dashboard.capabilities?.features?.announcements !== false && !!dashboard.cohort?.announcements?.length && <View style={styles.section}><SectionHeading title="Updates" actionLabel="View all" onAction={() => router.push('/updates')} /><View style={styles.stack}>{dashboard.cohort.announcements.slice(0, 2).map((announcement) => <LearningCard key={announcement.id} onPress={() => router.push(`/updates?announcement_id=${announcement.id}`)} label={`Open update: ${announcement.title}`}><View style={styles.row}><View style={styles.announcementIcon}><Megaphone color={c.text.body} size={18} /></View><View style={styles.flex}><Text style={styles.cardTitle}>{announcement.title}</Text><Text numberOfLines={3} style={styles.announcementBody}>{markdownExcerpt(announcement.body)}</Text></View>{(announcement.unread ?? !announcement.read_at) && <View testID={`announcement-unread-${announcement.id}`} style={styles.unreadDot} />}</View></LearningCard>)}</View></View>}


        {!courseNotOpen && <View style={styles.section}><SectionHeading title="Stay connected" /><View style={[styles.quickGrid, largeText && styles.singleColumn]}><QuickAction icon={MessageSquare} label="Messages" large={largeText} onPress={() => router.push('/messages')} /><QuickAction icon={Megaphone} label={dashboard.cohort?.unread_notifications_count ? `${dashboard.cohort.unread_notifications_count} ${dashboard.cohort.unread_notifications_count === 1 ? 'update' : 'updates'}` : 'Updates'} large={largeText} onPress={() => router.push('/updates')} /></View></View>}

        {dashboard.capabilities?.features?.office_hours !== false && showWeeklyFallback && !!dashboard.office_hours?.length && <View style={styles.section}><SectionHeading eyebrow="Coming up" title="Live schedule" /><LearningCard onPress={dashboard.office_hours[0].meeting_url ? () => void openExternalPage(dashboard.office_hours![0].meeting_url).catch((error) => Alert.alert('Could not open session', (error as Error).message)) : undefined} label={dashboard.office_hours[0].meeting_url ? `Join ${dashboard.office_hours[0].title || 'session'}` : undefined}><View style={styles.row}><CalendarClock color={c.text.body} size={21} /><View style={styles.flex}><Text style={styles.cardTitle}>{dashboard.office_hours[0].title || 'Live class'}</Text><Text style={styles.cardMeta}>{formatOfficeHours(dashboard.office_hours[0])}</Text></View>{dashboard.office_hours[0].meeting_url && <ArrowRight color={c.text.muted} size={18} />}</View></LearningCard><LiveClassCalendar session={dashboard.office_hours[0]} schoolSlug={school?.slug} path={dashboard.cohort?.id ? `/dashboard?cohort_id=${dashboard.cohort.id}` : '/dashboard'} /></View>}
      </ScrollView>
    </SafeAreaView>
  );
}

function QuickAction({ icon: Icon, label, onPress, large = false }: { icon: LucideIcon; label: string; onPress: () => void; large?: boolean }) {
  const styles = useStyles();
  const { colors: c } = useTheme(); return <View style={[styles.quickItem, large && styles.quickItemLarge]}><LearningCard onPress={onPress} label={label}><Icon color={c.text.body} size={21} /><Text style={styles.quickLabel}>{label}</Text></LearningCard></View>; }
function MetricCard({ icon: Icon, value, label, tone, large = false, onPress }: { onPress?: () => void; icon: LucideIcon; value: number; label: string; tone: 'pending' | 'warning' | 'success'; large?: boolean }) {
  const styles = useStyles();
  const { colors: c, statusTones } = useTheme(); const color = tone === 'warning' ? c.status.warning.fg : tone === 'success' ? c.status.success.fg : statusTones.pending.text; const Container = onPress ? Pressable : View; return <Container accessibilityRole={onPress ? 'link' : undefined} {...(onPress ? { onPress } : {})} style={[styles.metricCard, large && styles.metricCardLarge]}><Icon color={color} size={18} /><Text style={styles.metricNumber}>{value}</Text><Text style={styles.metricCardLabel}>{label}</Text></Container>; }
function firstName(value: string) { return value.trim().split(/\s+/)[0] || 'there'; }
function dayPart() { const hour = new Date().getHours(); return hour < 12 ? 'morning' : hour < 17 ? 'afternoon' : 'evening'; }
function formatOfficeHours(value: { starts_at?: string; start_time?: string; location?: string | null; event_kind?: string; timezone?: string }) { const raw = value.starts_at || value.start_time; if (!raw) return value.location || 'Schedule available in your cohort'; const legacy = (zone?: string) => formatCourseDateTime(raw, { weekday: true, fallback: raw, timeZone: zone }); return `${formatViewerDateTime(raw, { timeZone: value.timezone, fallback: raw }, legacy)}${value.location ? ` · ${value.location}` : ''}`; }

const useStyles = makeStyles(({ colors: c, radius, shadow }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: c.surface.page },
  content: { padding: 16, paddingBottom: 108, gap: 14 },
  topRow: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  heroBlock: { gap: 4, marginTop: 2 },
  offline: { minHeight: 36, borderRadius: radius.control, backgroundColor: c.status.warning.bg, justifyContent: 'center', paddingHorizontal: 12 },
  offlineText: { color: c.status.warning.fg, fontFamily: fonts.semibold, fontSize: 13 },
  heroTitle: { ...typography.display, color: c.text.strong, fontFamily: fonts.extraBold, letterSpacing: -0.9 },
  heroCopy: { ...typography.support, color: c.text.body, fontFamily: fonts.regular },
  cardTop: { flexDirection: 'row', alignItems: 'center', gap: 12 },
  continueIcon: { width: 42, height: 42, borderRadius: radius.control, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center' },
  flex: { flex: 1, minWidth: 0 },
  cardKicker: { color: c.text.muted, fontFamily: fonts.semibold, fontSize: 12 },
  cardTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15, lineHeight: 21 },
  cardMeta: { color: c.text.body, fontFamily: fonts.regular, fontSize: 13, lineHeight: 18, marginTop: 2 },
  progressCopy: { flexDirection: 'row', justifyContent: 'space-between', marginTop: 14, marginBottom: 6 },
  progressLabel: { color: c.text.body, fontFamily: fonts.semibold, fontSize: 13 },
  progressValue: { ...tabularNums, color: c.text.strong, fontFamily: fonts.bold, fontSize: 13 },
  section: { gap: 10, marginTop: 6 },
  stack: { gap: 10 },
  row: { flexDirection: 'row', alignItems: 'center', gap: 12 },
  redoIcon: { width: 38, height: 38, borderRadius: radius.control, backgroundColor: c.status.warning.bg, alignItems: 'center', justifyContent: 'center' },
  gradeIcon: { width: 38, height: 38, borderRadius: radius.control, backgroundColor: c.status.success.bg, alignItems: 'center', justifyContent: 'center' },
  gradeRow: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 8 },
  grade: { color: c.status.success.fg, fontFamily: fonts.bold, fontSize: 13 },
  feedback: { color: c.text.body, fontFamily: fonts.regular, fontSize: 13, lineHeight: 19, marginTop: 6 },
  announcementIcon: { width: 38, height: 38, borderRadius: radius.control, backgroundColor: c.status.info.bg, alignItems: 'center', justifyContent: 'center' },
  announcementBody: { color: c.text.body, fontFamily: fonts.regular, fontSize: 13, lineHeight: 19, marginTop: 3 },
  unreadDot: { width: 8, height: 8, borderRadius: 4, backgroundColor: c.action.primary },
  quickGrid: { flexDirection: 'row', gap: 10 },
  singleColumn: { flexDirection: 'column' },
  quickItem: { flex: 1 },
  quickItemLarge: { flex: 0 },
  quickLabel: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 14, marginTop: 8 },
  metricGrid: { flexDirection: 'row', gap: 8 },
  metricCard: { flex: 1, minHeight: 106, borderRadius: radius.card, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 14, justifyContent: 'space-between', ...shadow.raised },
  metricCardLarge: { flex: 0, minHeight: 144 },
  metricNumber: { ...tabularNums, color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 24, marginTop: 8 },
  metricCardLabel: { color: c.text.body, fontFamily: fonts.semibold, fontSize: 13, lineHeight: 17 },
  studentAvatar: { width: 42, height: 42, borderRadius: radius.control, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center' },
  studentInitials: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 13 },
  studentTop: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 8 },
  studentPercent: { ...tabularNums, color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 13 },
  signalRow: { flexDirection: 'row', flexWrap: 'wrap', gap: 6, marginTop: 8 },
  signal: { minHeight: 24, borderRadius: radius.chip, backgroundColor: c.surface.sunken, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, paddingHorizontal: 8, flexDirection: 'row', alignItems: 'center', gap: 4 },
  signalText: { fontFamily: fonts.bold, fontSize: 12 },
  notOpen: { borderRadius: radius.card, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 16, gap: 14, ...shadow.raised },
  notOpenIcon: { width: 42, height: 42, borderRadius: radius.control, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center' },
  notOpenCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 14, lineHeight: 21, marginTop: 4 },
  secondaryButton: { minHeight: 48, borderRadius: radius.control, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.raised, paddingHorizontal: 14, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8 },
  secondaryButtonText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 14 },
  flexShrink: { flexShrink: 1 },
  meetings: { minHeight: 74, borderRadius: radius.card, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 16, flexDirection: 'row', alignItems: 'center', gap: 12, ...shadow.raised },
  meetingsIcon: { width: 42, height: 42, borderRadius: radius.control, backgroundColor: c.action.primary, alignItems: 'center', justifyContent: 'center' },
  pressed: { opacity: 0.84, transform: [{ scale: 0.99 }] },
  center: { flex: 1, alignItems: 'center', justifyContent: 'center', padding: 40 },
  emptyTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 19, marginTop: 15 },
  emptyCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 14, lineHeight: 21, textAlign: 'center', marginTop: 7 },
}));
