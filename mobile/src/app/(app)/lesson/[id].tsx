import { themedAlert as Alert } from '@/lib/alerts';
import { PausedLearningCard } from '@/components/paused-learning-card';
import { BackButton } from '@/components/back-button';
import { webLessonUrl } from '@/lib/hafa-starter-links';
import { isAuthoringAdmin, sharedLibraryReadOnlyNotice } from '@/lib/authoring-permissions';
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { Button } from '@/components/ui/button';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { useIsRestoring, useQuery, useQueryClient } from '@tanstack/react-query';
import { useNetworkState } from 'expo-network';
import { useFocusEffect, useLocalSearchParams, useRouter } from 'expo-router';
import { AlertCircle, ArrowRight, BookOpen, ChevronLeft, Eye, Lock, Pencil, Settings2 } from 'lucide-react-native';
import { useCallback, useEffect, useRef, useState } from 'react';
import { RefreshControl, ScrollView, StyleSheet, Text, View } from 'react-native';
import Animated, { useAnimatedStyle, useSharedValue } from 'react-native-reanimated';
import { SafeAreaView } from 'react-native-safe-area-context';

import { LessonContentBlockCard } from '@/components/lesson-content-block';
import { RubricPanel } from '@/components/rubric-panel';
import { LessonObjectives } from '@/components/lesson-objectives';
import { ContextualHelp } from '@/components/contextual-help';
import { ProgressBar, StatusBadge } from '@/components/learning-ui';
import { ErrorState, LoadingState } from '@/components/screen-states';
import { LessonSettingsModal } from '@/components/staff-curriculum-management';
import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { KeepInputAboveKeyboard, useKeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';
import { demoLessonFor } from '@/lib/demo-learning';
import { demoStaffCurriculum } from '@/lib/demo-staff';
import { formatCourseDate, formatSubmissionDeadline } from '@/lib/course-time';
import { learningKeys } from '@/lib/learning';
import { blockReviewMode } from '@/lib/review-copy';
import { lessonLearnerProgress, lessonPageProgress, notYetOpen } from '@/lib/learning-status';
import { captureProductEvent } from '@/lib/analytics';
import { useCsgAuth } from '@/providers/auth-provider';
import { focusScrollTarget } from '@/lib/focus-scroll-target';
import { useCohort } from '@/providers/cohort-provider';
import { useSession } from '@/providers/session-provider';

export default function LessonScreen() {
  const styles = useStyles();
  const { colors: c } = useTheme();
  const params = useLocalSearchParams<{ id: string; cohort_id?: string; block_id?: string; help_request?: string }>();
  const id = Number(params.id);
  const routedCohortId = params.cohort_id && /^[1-9]\d*$/.test(params.cohort_id) ? Number(params.cohort_id) : null;
  const blockId = params.block_id && /^[1-9]\d*$/.test(params.block_id) ? Number(params.block_id) : null;
  const helpRequestId = params.help_request && /^[1-9]\d*$/.test(params.help_request) ? Number(params.help_request) : undefined;
  const scrollRef = useRef<ScrollView>(null);
  // Submission fields keep above the keyboard with this; the code box (CodeField) follows its own caret.
  const keyboardSpace = useKeepInputAboveKeyboard(scrollRef);
  // RN declares innerViewRef non-nullable, although refs are empty before mount.
  const innerRef = useRef<View>(null!);
  const targetBlockRef = useRef<View>(null);
  const focusedBlock = useRef<string | null>(null);
  const router = useRouter();
  const queryClient = useQueryClient();
  const isRestoring = useIsRestoring();
  const auth = useCsgAuth();
  const network = useNetworkState();
  const { api, user } = useSession();
  const { cohorts, selectedCohortId, loading: cohortLoading, stale: cohortStale, error: cohortError } = useCohort();
  const contextCohortId = routedCohortId ?? (user?.is_staff ? null : selectedCohortId);
  const unavailableCohort = Boolean(contextCohortId && !cohortLoading && !cohorts?.some((cohort) => cohort.id === contextCohortId));
  const canAuthor = isAuthoringAdmin(user);
  const isStaff = Boolean(user?.is_staff);
  const [settingsOpen, setSettingsOpen] = useState(false);
  // The hero shows the lesson title; the header repeats it only once the hero scrolls away.
  // Keyed by lesson id: lesson-to-lesson navigation reuses this screen and starts with the hero in view.
  const [heroLayout, setHeroLayout] = useState<{ lessonId: number; bottom: number } | null>(null);
  const [pastHeroFor, setPastHeroFor] = useState<number | null>(null);
  const readingRatio = useSharedValue(0);
  const readingFillStyle = useAnimatedStyle(() => ({
    width: `${Math.round(readingRatio.value * 100)}%`,
  }));
  useEffect(() => {
    readingRatio.set(0);
  }, [id, readingRatio]);
  const heroHeight = heroLayout?.lessonId === id ? heroLayout.bottom : 0;
  const pastHero = pastHeroFor === id;
  const validId = Number.isInteger(id) && id > 0;
  const cohortId = routedCohortId ?? (isStaff ? null : selectedCohortId);
  const userId = user?.id || 0;
  const lessonQueryEnabled = Boolean(user && validId && !unavailableCohort && (!routedCohortId || !cohortLoading) && (isStaff || (!cohortLoading && cohortId != null)));
  const offline = network.isConnected === false || network.isInternetReachable === false;
  // Cache writes (including late video heartbeats) cannot validate lesson access.
  const validationKey = JSON.stringify(learningKeys.lesson(userId, id, cohortId));
  const [validationFailures, setValidationFailures] = useState<Record<string, boolean>>({});
  // When the last successful api.lesson call for each key started. Saved copies and cache
  // writes made before it resolves are older or unmarked, so they can't turn on the hint helper.
  const [serverFetchStarts, setServerFetchStarts] = useState<Record<string, number>>({});
  // Lesson-to-lesson navigation reuses this screen: a revisited lesson waits for its own
  // focus refetch instead of trusting the mark from the earlier visit.
  const [visitKey, setVisitKey] = useState(validationKey);
  if (visitKey !== validationKey) {
    setVisitKey(validationKey);
    setServerFetchStarts({});
  }
  const query = useQuery({
    queryKey: learningKeys.lesson(userId, id, cohortId),
    queryFn: async ({ signal }) => {
      const startedAt = Date.now();
      try {
        const result = auth.demo ? { lesson: demoLessonFor(id) } : await api.lesson(id, signal, cohortId);
        if (!signal.aborted) {
          setValidationFailures(current => ({ ...current, [validationKey]: false }));
          if (!auth.demo) setServerFetchStarts(current => ({ ...current, [validationKey]: startedAt }));
        }
        return result;
      } catch (error) {
        if (!signal.aborted) setValidationFailures(current => ({ ...current, [validationKey]: true }));
        throw error;
      }
    },
    enabled: lessonQueryEnabled,
    // Refresh pre-capability snapshots on mount even if the screen is not focused yet.
    refetchOnMount: (query) => !isStaff && query.state.data && !query.state.data.lesson.capabilities ? 'always' : true,
  });
  useFocusEffect(useCallback(() => {
    if (!lessonQueryEnabled || isStaff || auth.demo || offline || isRestoring) return;
    // Deadlines and capabilities can change inside the cache's freshness window.
    void queryClient.refetchQueries(
      { queryKey: learningKeys.lesson(userId, id, cohortId), exact: true, type: 'active' },
      { cancelRefetch: false },
    );
  }, [auth.demo, cohortId, id, isRestoring, isStaff, lessonQueryEnabled, offline, queryClient, userId]));
  const lesson = query.data?.lesson;
  const lessonValidationFailed = query.isError || validationFailures[validationKey] === true;
  const writesPaused = lessonValidationFailed || cohortLoading || cohortStale || Boolean(cohortError) || offline;
  const serverFetchStart = serverFetchStarts[validationKey];
  // React Query stamps a fetch result with the time it lands, so data at or after the start came from api.lesson.
  const lessonFromServer = !lessonValidationFailed && serverFetchStart !== undefined && query.dataUpdatedAt >= serverFetchStart;
  const curriculumQuery = useQuery({ queryKey: learningKeys.curriculum(user?.id || 0, lesson?.curriculum_id || 0), queryFn: ({ signal }) => auth.demo ? Promise.resolve({ curriculum: demoStaffCurriculum }) : api.curriculum(lesson!.curriculum_id!, signal), enabled: Boolean(isStaff && lesson?.curriculum_id) });
  const curriculumModule = curriculumQuery.data?.curriculum.modules.find((item) => item.id === lesson?.module_id);
  const curriculumUnavailable = curriculumQuery.isError || (!curriculumQuery.isPending && curriculumQuery.data && !curriculumModule);
  const lessonId = lesson?.id;
  const activeCohort = cohorts?.find(item => item.id === cohortId);
  const alumni = activeCohort?.cohort_type === 'alumni';
  const reading = Boolean(!isStaff && !alumni && activeCohort?.features?.student_experience_v2 && lesson?.capabilities?.can_submit === true && !lesson.capabilities.read_only && lesson?.content_blocks.length && lesson.content_blocks.every(block => block.block_type === 'text' && !block.knowledge_check));
  const [markingReading, setMarkingReading] = useState(false);
  const finishReading = async () => {
    if (!lesson || !reading || writesPaused || markingReading) return;
    setMarkingReading(true);
    try {
      if (!auth.demo) {
        for (const block of lesson.content_blocks) {
          if (block.progress?.status !== 'completed') await api.updateProgress(block.id, 'completed', cohortId);
        }
        const learnerId = user?.id || 0;
        void Promise.all([
          queryClient.invalidateQueries({ queryKey: learningKeys.dashboard(learnerId, cohortId) }),
          queryClient.invalidateQueries({ queryKey: learningKeys.courseOutline(learnerId, cohortId) }),
          queryClient.invalidateQueries({ queryKey: learningKeys.movedModule(learnerId, lesson.module_id, cohortId) }),
          queryClient.invalidateQueries({ queryKey: learningKeys.weeklyPlan(learnerId, cohortId) }),
        ]);
      }
      router.replace(lesson.next_lesson ? `/lesson/${lesson.next_lesson.id}?cohort_id=${cohortId}` : '/learn');
    } catch (error) {
      Alert.alert('Could not complete the lesson', (error as Error).message);
    } finally {
      void query.refetch();
      setMarkingReading(false);
    }
  };
  const moduleId = lesson?.module_id;
  // An id from before "Make a copy for this cohort" opened the cohort's copy:
  // continue on the copy's id (and block), so later links and saves use it.
  const movedFrom = lesson?.moved_from;
  useEffect(() => {
    if (!lessonId || !movedFrom || movedFrom.lesson_id !== id) return;
    const nextBlock = blockId != null ? movedFrom.block_ids[String(blockId)] ?? blockId : null;
    router.replace({ pathname: '/lesson/[id]', params: { id: String(lessonId), ...(routedCohortId ? { cohort_id: String(routedCohortId) } : {}), ...(nextBlock ? { block_id: String(nextBlock) } : {}), ...(helpRequestId ? { help_request: String(helpRequestId) } : {}) } });
  }, [blockId, helpRequestId, id, lessonId, movedFrom, routedCohortId, router]);
  useEffect(() => {
    if (!lessonId || !moduleId || isStaff) return;
    captureProductEvent('learning_step_started', { module_id: moduleId, lesson_id: lessonId, block_type: 'lesson' });
  }, [isStaff, lessonId, moduleId]);
  if (cohortLoading) return <SafeAreaView style={styles.safe}><LoadingState label="Checking cohort access" /></SafeAreaView>;
  if (unavailableCohort) return <SafeAreaView style={styles.safe}><BackButton /><ErrorState title="No access" message="You do not have access to the cohort named in this lesson link." retryLabel="Go to Today" retry={() => router.replace('/')} /></SafeAreaView>;
  if (!validId) return <SafeAreaView style={styles.safe}><View style={styles.backRow}><BackButton style={styles.back} /></View><ErrorState message="This lesson link is invalid." /></SafeAreaView>;
  if (!isStaff && !cohortLoading && cohortId == null) return <SafeAreaView style={styles.safe}><View style={styles.backRow}><BackButton style={styles.back} /></View><ErrorState message="Choose a cohort to open this lesson." /></SafeAreaView>;
  if (query.isPending && !lesson) return <SafeAreaView style={styles.safe}><LoadingState variant="skeleton" label="Opening lesson" /></SafeAreaView>;
  if (!lesson) return <SafeAreaView style={styles.safe}><View style={styles.backRow}><BackButton style={styles.back} /></View>{notYetOpen(query.error) ? <ErrorState title="Not open yet" message="This lesson opens later in your course. Learn shows what is open now." retryLabel="Go to Learn" retry={() => router.replace('/learn')} /> : <ErrorState title={(query.error as { status?: number } | null)?.status === 403 ? 'No access' : undefined} message={query.error ? (query.error as Error).message : 'This lesson is unavailable.'} retry={() => void query.refetch()} />}</SafeAreaView>;
  const progress = lessonLearnerProgress(lesson.content_blocks, lesson.requires_github, lesson);
  // The server's status agrees with Today and Learn (AS-10); older payloads use the block-level rule.
  const serverStatus = !isStaff && lesson.learner_status;
  const learnerStatus = serverStatus === 'awaiting_review' && lesson.review_offer != null && !progress.awaitingReview
    ? 'submitted'
    : serverStatus || progress.status;
  const headerStatus = learnerStatus === 'submitted' || learnerStatus === 'done' || learnerStatus === 'awaiting_review' || learnerStatus === 'redo' ? learnerStatus : null;
  // The bar counts handed-in steps, the number Today, Learn and web show (AS-10).
  const bar = lessonPageProgress(progress, isStaff ? {} : lesson);
  const progressLabel = (learnerStatus === 'done' ? 'Done' : learnerStatus === 'awaiting_review' || learnerStatus === 'submitted' ? 'Submitted' : learnerStatus === 'redo' ? 'Redo requested' : bar.handedIn > 0 ? 'In progress' : 'Not started')
    + (progress.awaitingReview && learnerStatus !== 'redo' ? ' · waiting for review' : '');
  const closed = Boolean(lesson.submission_window?.submissions_closed);
  const deadlineLabel = formatSubmissionDeadline(lesson.submission_window);

  const cacheStaffLesson = (next: typeof lesson) => {
    queryClient.setQueryData(learningKeys.lesson(user?.id || 0, next.id), { lesson: next });
    if (!auth.demo) {
      void queryClient.invalidateQueries({ queryKey: learningKeys.curricula(user?.id || 0) });
      if (next.curriculum_id) void queryClient.invalidateQueries({ queryKey: learningKeys.curriculum(user?.id || 0, next.curriculum_id) });
    }
  };

  const moveLesson = async (releaseDay: number) => {
    if (!canAuthor) throw new Error(sharedLibraryReadOnlyNotice);
    if (!lesson.updated_at) throw new Error('Refresh this lesson before moving it so the change can be protected.');
    const next = auth.demo ? { ...lesson, release_day: releaseDay, updated_at: new Date().toISOString() } : (await api.updateLessonSchedule(lesson.id, releaseDay, lesson.updated_at)).lesson;
    cacheStaffLesson(next);
  };

  const toggleArchived = async () => {
    if (!canAuthor) throw new Error(sharedLibraryReadOnlyNotice);
    if (!lesson.updated_at) throw new Error('Refresh this lesson before changing its status so the change can be protected.');
    const next = auth.demo ? { ...lesson, archived_at: lesson.archived_at ? null : new Date().toISOString(), updated_at: new Date().toISOString() } : lesson.archived_at ? (await api.restoreLesson(lesson.id, lesson.updated_at)).lesson : (await api.archiveLesson(lesson.id, lesson.updated_at)).lesson;
    cacheStaffLesson(next);
  };

  const refreshLesson = () => {
    void Promise.all([
      query.refetch(),
      ...(isStaff && lesson.curriculum_id ? [curriculumQuery.refetch()] : []),
    ]);
  };

  return <SafeAreaView edges={['top']} style={styles.safe}><View style={styles.header}><BackButton style={styles.back} /><View style={styles.flex}><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.headerKicker}>{isStaff ? 'CURRICULUM PREVIEW' : 'LESSON'}</Text>{(isStaff || pastHero) && <Text numberOfLines={1} maxFontSizeMultiplier={fontScaleLimits.title} style={styles.headerTitle}>{lesson.title}</Text>}</View>{canAuthor && <Pressable accessibilityRole="button" accessibilityLabel="Edit lesson" onPress={() => router.push(`/staff/lesson/${lesson.id}/edit`)} style={styles.editButton}><Pencil color={c.text.body} size={16} /><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.editText}>Edit</Text></Pressable>}{isStaff ? <Text maxFontSizeMultiplier={fontScaleLimits.utility} style={[styles.headerProgress, styles.headerPreview]}>Preview</Text> : alumni ? null : headerStatus ? <View style={styles.headerBadge} testID="lesson-header-status"><StatusBadge status={headerStatus} short /></View> : <Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.headerProgress} testID="lesson-header-status">{`${bar.percentage}%`}</Text>}</View><View style={styles.readingTrack}><Animated.View style={[styles.readingFill, readingFillStyle]} /></View><ScrollView ref={scrollRef} innerViewRef={innerRef} onScroll={(event) => { keyboardSpace.scrollProps.onScroll(event); const { contentOffset, contentSize, layoutMeasurement } = event.nativeEvent; const next = heroHeight > 0 && contentOffset.y > heroHeight; if (next !== pastHero) setPastHeroFor(next ? id : null); const scrollable = contentSize.height - layoutMeasurement.height; readingRatio.set(scrollable > 80 ? Math.max(0, Math.min(1, contentOffset.y / scrollable)) : 0); }} scrollEventThrottle={16} automaticallyAdjustKeyboardInsets keyboardDismissMode="interactive" keyboardShouldPersistTaps="handled" refreshControl={<RefreshControl refreshing={query.isRefetching || (isStaff && curriculumQuery.isRefetching)} onRefresh={refreshLesson} tintColor={c.text.body} />} contentContainerStyle={styles.content}><KeepInputAboveKeyboard value={keyboardSpace.inputProps}>
    <PausedLearningCard cohortId={cohortId} />
    {lessonValidationFailed && <View style={styles.offline}><Text style={styles.offlineText}>Showing the saved lesson. Changes need a connection.</Text></View>}
    <View onLayout={(event) => setHeroLayout({ lessonId: id, bottom: event.nativeEvent.layout.y + event.nativeEvent.layout.height })} style={styles.hero}><View style={styles.heroIcon}>{isStaff ? <Eye color={c.text.body} size={21} /> : <BookOpen color={c.text.body} size={21} />}</View><Text style={styles.type}>{lesson.lesson_type.toUpperCase()}{isStaff ? ' · READ-ONLY PREVIEW' : alumni ? '' : ` · ${lesson.required === false ? 'OPTIONAL' : 'REQUIRED'}`}</Text><Text style={styles.title}>{lesson.title}</Text>{isStaff ? <><View style={styles.staffMeta}><Text style={styles.staffMetaText}>{lesson.required ? 'Required' : 'Optional'}</Text><Text style={styles.staffMetaText}>{lesson.archived_at ? 'Archived' : 'Active'}</Text><Text style={styles.staffMetaText}>{lesson.content_blocks_count} {lesson.content_blocks_count === 1 ? 'block' : 'blocks'}</Text></View><View style={styles.previewNotice}><Eye color={c.text.body} size={15} /><Text style={styles.previewNoticeText}>You’re viewing the student experience. Completion, video progress, checks, and submissions are disabled.</Text></View>{lesson.updated_at && <Text style={styles.updated}>Last updated {formatUpdatedAt(lesson.updated_at)}</Text>}{canAuthor && (curriculumUnavailable ? <View style={styles.structureError}><AlertCircle color={c.text.body} size={17} /><View style={styles.flex}><Text style={styles.settingsTitle}>Curriculum tools unavailable</Text><Text style={styles.settingsCopy}>The lesson is safe to view. Retry to load its schedule and status controls.</Text></View><Button accessibilityRole="button" accessibilityLabel="Retry curriculum tools" onPress={() => void curriculumQuery.refetch()} style={styles.retryButton} variant="secondary" label="Retry" textStyle={styles.retryText} /></View> : <Pressable accessibilityRole="button" accessibilityLabel="Open lesson schedule and status" disabled={!curriculumModule} onPress={() => setSettingsOpen(true)} style={[styles.settingsButton, !curriculumModule && styles.disabled]}><Settings2 color={c.text.body} size={17} /><View style={styles.flex}><Text style={styles.settingsTitle}>Schedule and status</Text><Text style={styles.settingsCopy}>{curriculumModule ? `Move within ${curriculumModule.name}, archive, or restore` : 'Loading curriculum structure…'}</Text></View><ArrowRight color={c.text.muted} size={17} /></Pressable>)}</> : alumni ? null : <><View style={styles.progressCopy}><Text style={styles.progressText}>{progressLabel}</Text><Text style={styles.percent}>{bar.percentage}%</Text></View><ProgressBar value={bar.percentage} label={`${lesson.title} progress`} />{lesson.capabilities?.read_only && <View style={styles.window}><Lock color={c.status.warning.fg} size={15} /><Text style={styles.windowText}>{lesson.review_offer != null ? 'Past course · read only' : 'Past course · review only'}</Text></View>}{deadlineLabel && <View style={styles.window}><Text style={styles.windowText}>{deadlineLabel}</Text></View>}{closed && <View style={styles.window}><Lock color={c.status.warning.fg} size={15} /><Text style={styles.windowText}>{lesson.submission_window?.week_number ? `Week ${lesson.submission_window.week_number} submissions are closed` : 'Submissions are closed'}{lesson.review_offer == null && ' · review remains available'}</Text></View>}{lesson.cohort_id && <View style={styles.help}><ContextualHelp cohortId={lesson.cohort_id} openRequestId={!blockId ? helpRequestId : undefined} contextType="lesson" contextId={lesson.id} contextLabel={lesson.title} capabilities={lesson.capabilities} contextPath={webLessonUrl(lesson.id, lesson.cohort_id)} /></View>}</>}</View>
    <Button variant="secondary" size="sm" style={styles.openModuleButton} onPress={() => router.push(`/module/${lesson.module_id}${cohortId ? `?cohort_id=${cohortId}` : ""}`)}>Open module</Button>
    <LessonObjectives objectives={lesson.objectives} />
    <View style={styles.blocks}>{[...lesson.content_blocks].sort((a, b) => a.position - b.position).map((block) => <View key={`${lesson.cohort_id ?? 'staff'}:${block.id}`} ref={block.id === blockId ? targetBlockRef : undefined} testID={`lesson-block-${block.id}`} onLayout={() => {
      const key = `${id}:${cohortId}:${blockId}`;
      if (block.id === blockId && targetBlockRef.current && focusedBlock.current !== key) {
        focusScrollTarget(targetBlockRef.current, scrollRef, innerRef, () => { focusedBlock.current = key; });
      }
    }} style={[styles.blockWithHelp, block.id === blockId && { borderWidth: 2, borderColor: c.action.primary, borderRadius: 16, padding: 8 }]}>{block.id === blockId && <Text style={styles.progressText}>Linked section</Text>}<RubricPanel rubric={block.rubric} unreviewed={blockReviewMode(lesson, block.course_review_included) === 'unreviewed'} /><LessonContentBlockCard block={block} lesson={lesson} lessonWritesPaused={writesPaused} lessonFromServer={lessonFromServer} lessonLevelCompletion={reading || alumni} hideProgress={alumni} />{lesson.cohort_id && ['exercise', 'code_challenge'].includes(block.block_type) && <View style={styles.blockHelp}><ContextualHelp cohortId={lesson.cohort_id} contextType="exercise" contextId={block.id} openRequestId={block.id === blockId ? helpRequestId : undefined} contextLabel={block.title || lesson.title} capabilities={lesson.capabilities} contextPath={`${webLessonUrl(lesson.id, lesson.cohort_id)}#block-${block.id}`} /></View>}</View>)}</View>
    {!lesson.content_blocks.length && <View style={styles.empty}><BookOpen color={c.text.body} size={30} /><Text style={styles.emptyTitle}>This lesson is being prepared</Text></View>}
    {reading && learnerStatus !== 'done' && <Button label="Mark complete and continue" disabled={writesPaused || markingReading} onPress={() => void finishReading()} />}
    <View style={styles.lessonNav}>{lesson.prev_lesson ? <Pressable accessibilityRole="button" accessibilityLabel={`Previous lesson: ${lesson.prev_lesson.title}`} onPress={() => router.replace(`/lesson/${lesson.prev_lesson!.id}${cohortId ? `?cohort_id=${cohortId}` : ''}`)} style={styles.navButton}><ChevronLeft color={c.text.body} size={18} /><View style={styles.flex}><Text style={styles.navKicker}>PREVIOUS</Text><Text numberOfLines={2} style={styles.navTitle}>{lesson.prev_lesson.title}</Text></View></Pressable> : <View style={styles.navSpacer} />}{lesson.next_lesson && (!reading || writesPaused || learnerStatus === 'done') ? <Pressable accessibilityRole="button" accessibilityLabel={`Next lesson: ${lesson.next_lesson.title}`} onPress={() => router.replace(`/lesson/${lesson.next_lesson!.id}${cohortId ? `?cohort_id=${cohortId}` : ''}`)} style={[styles.navButton, styles.navRight]}><View style={styles.flex}><Text style={[styles.navKicker, styles.textRight]}>NEXT</Text><Text numberOfLines={2} style={[styles.navTitle, styles.textRight]}>{lesson.next_lesson.title}</Text></View><ArrowRight color={c.text.body} size={18} /></Pressable> : <View style={styles.navSpacer} />}</View>
  </KeepInputAboveKeyboard></ScrollView>{canAuthor && curriculumModule && <LessonSettingsModal visible={settingsOpen} lesson={lesson} module={curriculumModule} onClose={() => setSettingsOpen(false)} onMove={moveLesson} onToggleArchived={toggleArchived} />}</SafeAreaView>;
}

function formatUpdatedAt(value: string) {
  return formatCourseDate(value, { withYear: true, fallback: value });
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: c.surface.page }, header: { minHeight: 58, borderBottomWidth: StyleSheet.hairlineWidth, borderBottomColor: c.border.subtle, paddingHorizontal: 10, flexDirection: 'row', alignItems: 'center', gap: 7 }, readingTrack: { height: 2, backgroundColor: c.border.subtle, overflow: 'hidden' }, readingFill: { height: 2, backgroundColor: c.selection.indicator }, backRow: { minHeight: 58, paddingHorizontal: 10, justifyContent: 'center' }, back: { width: 44, height: 44, borderRadius: 12, alignItems: 'center', justifyContent: 'center' }, flex: { flex: 1, minWidth: 0 }, disabled: { opacity: 0.42 }, headerKicker: { color: c.text.muted, fontFamily: fonts.semibold, fontSize: 12 }, headerTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 16, marginTop: 1 }, editButton: { minHeight: 44, borderRadius: 12, backgroundColor: c.surface.sunken, paddingHorizontal: 11, flexDirection: 'row', alignItems: 'center', gap: 6 }, editText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 13 }, headerProgress: { color: c.status.success.fg, fontFamily: fonts.bold, fontSize: 13, marginRight: 10, fontVariant: ['tabular-nums'] }, headerPreview: { color: c.text.body }, headerBadge: { marginRight: 8, flexShrink: 0 }, content: { padding: 16, paddingBottom: 90 }, offline: { minHeight: 36, borderRadius: 12, backgroundColor: c.status.warning.bg, justifyContent: 'center', paddingHorizontal: 12, marginBottom: 12 }, offlineText: { color: c.status.warning.fg, fontFamily: fonts.semibold, fontSize: 13 }, hero: { borderRadius: 16, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 18 }, heroIcon: { width: 42, height: 42, borderRadius: 12, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center', marginBottom: 12 }, openModuleButton: { marginTop: 12 }, type: { color: c.text.muted, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 0.6 }, title: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 25, lineHeight: 32, letterSpacing: -0.7, marginTop: 4 }, staffMeta: { flexDirection: 'row', flexWrap: 'wrap', gap: 7, marginTop: 14 }, staffMetaText: { minHeight: 28, borderRadius: 12, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, backgroundColor: c.surface.sunken, color: c.text.body, fontFamily: fonts.bold, fontSize: 12, paddingHorizontal: 9, paddingTop: 6 }, previewNotice: { flexDirection: 'row', gap: 8, borderRadius: 12, backgroundColor: c.status.warning.bg, padding: 12, marginTop: 12 }, previewNoticeText: { flex: 1, color: c.status.warning.fg, fontFamily: fonts.medium, fontSize: 13, lineHeight: 19 }, updated: { color: c.text.muted, fontFamily: fonts.regular, fontSize: 12, marginTop: 10 }, settingsButton: { minHeight: 60, borderRadius: 12, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, backgroundColor: c.surface.sunken, padding: 12, marginTop: 14, flexDirection: 'row', alignItems: 'center', gap: 9 }, structureError: { minHeight: 66, borderRadius: 12, borderWidth: 1, borderColor: c.status.danger.border, backgroundColor: c.status.danger.bg, padding: 12, marginTop: 14, flexDirection: 'row', alignItems: 'center', gap: 9 }, settingsTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 13 }, settingsCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17, marginTop: 2 }, retryButton: { minHeight: 44, borderRadius: 12, paddingHorizontal: 13, alignItems: 'center', justifyContent: 'center' }, retryText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 13 }, progressCopy: { flexDirection: 'row', justifyContent: 'space-between', marginTop: 16, marginBottom: 6 }, progressText: { color: c.text.body, fontFamily: fonts.medium, fontSize: 13 }, percent: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 13, fontVariant: ['tabular-nums'] }, window: { flexDirection: 'row', alignItems: 'center', gap: 7, marginTop: 12 }, windowText: { flex: 1, color: c.status.warning.fg, fontFamily: fonts.semibold, fontSize: 13, lineHeight: 18 }, help: { marginTop: 14 }, blocks: { gap: 12, marginTop: 14 }, blockWithHelp: { gap: 8 }, blockHelp: { alignItems: 'flex-end' }, empty: { alignItems: 'center', paddingVertical: 60 }, emptyTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 16, marginTop: 12 }, lessonNav: { flexDirection: 'row', gap: 10, marginTop: 20 }, navButton: { flex: 1, minHeight: 72, borderRadius: 16, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 12, flexDirection: 'row', alignItems: 'center', gap: 7 }, navRight: { justifyContent: 'flex-end' }, navSpacer: { flex: 1 }, navKicker: { color: c.text.muted, fontFamily: fonts.semibold, fontSize: 12 }, navTitle: { color: c.text.strong, fontFamily: fonts.semibold, fontSize: 14, lineHeight: 19, marginTop: 2 }, textRight: { textAlign: 'right' },
}));
