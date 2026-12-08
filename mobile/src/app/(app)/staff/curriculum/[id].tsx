import { BackButton } from '@/components/back-button';
import { isAuthoringAdmin, sharedLibraryReadOnlyNotice } from '@/lib/authoring-permissions';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { useLocalSearchParams, useRouter } from 'expo-router';
import { useRef, useState } from 'react';
import { RefreshControl, ScrollView, StyleSheet, Text, useWindowDimensions, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { ErrorState, LoadingState } from '@/components/screen-states';
import { StaffCurriculumDetailView } from '@/components/staff-curriculum';
import { ExerciseEditorModal, ModuleEditorModal } from '@/components/staff-curriculum-management';
import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { KeepInputAboveKeyboard, useKeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';
import { demoStaffCurriculum } from '@/lib/demo-staff';
import { curriculumDayNames, scheduledDayIndices } from '@/lib/curriculum';
import { learningKeys } from '@/lib/learning';
import type { CurriculumModuleInput, ExerciseCreateInput, LessonDetail, StaffCurriculum, StaffCurriculumModule } from '@/lib/types';
import { useCsgAuth } from '@/providers/auth-provider';
import { useSession } from '@/providers/session-provider';

export default function StaffCurriculumScreen() {
  const styles = useStyles();
  const { colors: c } = useTheme();
  const id = Number(useLocalSearchParams<{ id: string }>().id);
  const router = useRouter();
  const queryClient = useQueryClient();
  const auth = useCsgAuth();
  const { api, user } = useSession();
  const canAuthor = isAuthoringAdmin(user);
  const [filter, setFilter] = useState('');
  const [moduleEditorOpen, setModuleEditorOpen] = useState(false);
  const [editingModule, setEditingModule] = useState<StaffCurriculumModule | null>(null);
  const [lessonTarget, setLessonTarget] = useState<{ module: StaffCurriculumModule; week: number; dayIndex?: number } | null>(null);
  const scrollRef = useRef<ScrollView>(null);
  const keyboardSpace = useKeepInputAboveKeyboard(scrollRef);
  const largeText = useWindowDimensions().fontScale >= 1.5;
  const validId = Number.isInteger(id) && id > 0;
  const query = useQuery({
    queryKey: learningKeys.curriculum(user?.id || 0, id),
    queryFn: ({ signal }) => auth.demo ? Promise.resolve({ curriculum: demoStaffCurriculum }) : api.curriculum(id, signal),
    enabled: Boolean(user?.is_staff && validId),
  });
  const curriculum = query.data?.curriculum;

  const cacheCurriculum = (next: StaffCurriculum) => queryClient.setQueryData(learningKeys.curriculum(user?.id || 0, id), { curriculum: next });

  const saveModule = async (input: CurriculumModuleInput) => {
    if (!canAuthor) throw new Error(sharedLibraryReadOnlyNotice);
    if (!curriculum) return;
    if (auth.demo) {
      const now = new Date().toISOString();
      const nextModule: StaffCurriculumModule = editingModule ? { ...editingModule, ...input, description: input.description || null, updated_at: now } : {
        id: Math.max(0, ...curriculum.modules.map((item) => item.id)) + 1,
        curriculum_id: curriculum.id,
        name: input.name,
        description: input.description || null,
        module_type: input.module_type,
        position: input.position,
        total_days: input.total_days,
        day_offset: input.day_offset,
        schedule_days: input.schedule_days,
        updated_at: now,
        scheduled_day_names: scheduledDayIndices(input.schedule_days).map((day) => curriculumDayNames[day]),
        week_count: 1,
        lessons_count: 0,
        archived_lessons_count: 0,
        submissions_count: 0,
        deletion_blocked: false,
        lessons: [],
      };
      const modules = editingModule ? curriculum.modules.map((item) => item.id === editingModule.id ? nextModule : item) : [...curriculum.modules, nextModule];
      cacheCurriculum({ ...curriculum, modules, modules_count: modules.length });
      return;
    }
    const saved = editingModule
      ? (await api.updateCurriculumModule(editingModule.id, input)).module
      : (await api.createCurriculumModule(curriculum.id, input)).module;
    const nextModule: StaffCurriculumModule = {
      ...saved,
      submissions_count: saved.submissions_count ?? editingModule?.submissions_count ?? 0,
      deletion_blocked: saved.deletion_blocked ?? editingModule?.deletion_blocked ?? false,
      archived_lessons_count: saved.archived_lessons_count ?? editingModule?.archived_lessons_count ?? 0,
      lessons: saved.lessons ?? editingModule?.lessons ?? [],
    };
    const modules = editingModule
      ? curriculum.modules.map((item) => item.id === editingModule.id ? nextModule : item)
      : [...curriculum.modules, nextModule];
    cacheCurriculum({ ...curriculum, modules, modules_count: modules.length });
    void queryClient.invalidateQueries({ queryKey: learningKeys.curriculum(user?.id || 0, id) });
    void queryClient.invalidateQueries({ queryKey: learningKeys.curricula(user?.id || 0) });
  };

  const saveExercise = async (input: ExerciseCreateInput) => {
    if (!canAuthor) throw new Error(sharedLibraryReadOnlyNotice);
    if (!lessonTarget || !curriculum) return;
    let lesson: LessonDetail;
    if (auth.demo) {
      const lessonId = Math.max(0, ...curriculum.modules.flatMap((item) => item.lessons.map((entry) => entry.id))) + 1;
      const now = new Date().toISOString();
      lesson = { id: lessonId, curriculum_id: curriculum.id, module_id: lessonTarget.module.id, title: input.title, lesson_type: 'exercise', position: lessonTarget.module.lessons.length + 1, release_day: input.release_day, required: input.required, archived_at: null, updated_at: now, requires_submission: false, submission_type: input.submission_type, content_blocks_count: 1, objectives: [], content_blocks: [{ effective_submission_type: null, s3_video_key: null, objective_ids: [], rubric: null, knowledge_check: null, has_s3_video: false, completion_required: false, id: lessonId * 10, block_type: 'exercise', position: 1, title: input.title, body: input.instructions, video_url: null, filename: null, submission_type: input.submission_type, submission_type_explicit: input.submission_type, submission_config: {}, metadata: {}, solution: null }], prev_lesson: null, next_lesson: null };
      const modules = curriculum.modules.map((item) => item.id !== lessonTarget.module.id ? item : { ...item, lessons: [...item.lessons, { id: lesson.id, title: lesson.title, lesson_type: lesson.lesson_type, position: lesson.position, release_day: lesson.release_day, required: lesson.required, archived_at: null, updated_at: now, requires_submission: false, submission_type: input.submission_type, content_blocks_count: 1 }], lessons_count: item.lessons_count + 1, week_count: Math.max(item.week_count, Math.floor(input.release_day / 7) + 1) });
      cacheCurriculum({ ...curriculum, modules });
    } else {
      lesson = (await api.createExercise(lessonTarget.module.id, input)).lesson;
      const modules = curriculum.modules.map((item) => item.id !== lessonTarget.module.id ? item : {
        ...item,
        lessons: [...item.lessons, lessonSummary(lesson)],
        lessons_count: item.lessons_count + 1,
        week_count: Math.max(item.week_count, Math.floor(input.release_day / 7) + 1),
      });
      cacheCurriculum({ ...curriculum, modules });
      void queryClient.invalidateQueries({ queryKey: learningKeys.curriculum(user?.id || 0, id) });
      void queryClient.invalidateQueries({ queryKey: learningKeys.curricula(user?.id || 0) });
    }
    queryClient.setQueryData(learningKeys.lesson(user?.id || 0, lesson.id), { lesson });
    router.push(`/staff/lesson/${lesson.id}/edit`);
  };

  // At large text the pill goes under the name: beside it, it squeezed the kicker and name to a few letters.
  const staffTools = <View style={[styles.preview, largeText && styles.previewStacked]}><Text numberOfLines={1} maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.previewText}>STAFF TOOLS</Text></View>;
  if (!user?.is_staff || !validId) return <SafeAreaView style={styles.safe}><View style={styles.backRow}><BackButton /></View><ErrorState title="Curriculum unavailable" message="This staff curriculum link is not available for this account." /></SafeAreaView>;
  if (query.isPending && !curriculum) return <SafeAreaView style={styles.safe}><LoadingState label="Opening curriculum" /></SafeAreaView>;
  if (!curriculum) return <SafeAreaView style={styles.safe}><View style={styles.backRow}><BackButton /></View><ErrorState title={(query.error as { status?: number } | null)?.status === 403 ? 'No access' : undefined} message={query.error ? (query.error as Error).message : 'This curriculum is unavailable.'} retry={() => void query.refetch()} /></SafeAreaView>;

  return <SafeAreaView edges={['top']} style={styles.safe}><View style={styles.header}><BackButton /><View style={styles.flex}><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.headerKicker}>CONTENT</Text><Text numberOfLines={1} maxFontSizeMultiplier={fontScaleLimits.title} style={styles.headerTitle}>{curriculum.name}</Text>{largeText && staffTools}</View>{!largeText && staffTools}</View><ScrollView ref={scrollRef} automaticallyAdjustKeyboardInsets keyboardShouldPersistTaps="handled" {...keyboardSpace.scrollProps} keyboardDismissMode="on-drag" refreshControl={<RefreshControl refreshing={query.isRefetching} onRefresh={() => void query.refetch()} tintColor={c.text.body} />} contentContainerStyle={styles.content}><KeepInputAboveKeyboard value={keyboardSpace.inputProps}>
    {query.isError && <View style={styles.offline}><Text style={styles.offlineText}>Showing saved curriculum. Refresh when your connection returns.</Text></View>}
    <StaffCurriculumDetailView curriculum={curriculum} filter={filter} onFilterChange={setFilter} onOpenLesson={(lessonId) => router.push(`/lesson/${lessonId}`)} canManageModules={canAuthor} onAddModule={() => { setEditingModule(null); setModuleEditorOpen(true); }} onEditModule={(module) => { setEditingModule(module); setModuleEditorOpen(true); }} onAddLesson={(module, week, dayIndex) => setLessonTarget({ module, week, dayIndex })} />
  </KeepInputAboveKeyboard></ScrollView>{canAuthor && <><ModuleEditorModal visible={moduleEditorOpen} module={editingModule} defaultPosition={curriculum.modules.length} onClose={() => setModuleEditorOpen(false)} onSave={saveModule} /><ExerciseEditorModal visible={Boolean(lessonTarget)} module={lessonTarget?.module || null} defaultWeek={lessonTarget?.week || 1} defaultDayIndex={lessonTarget?.dayIndex} onClose={() => setLessonTarget(null)} onSave={saveExercise} /></>}</SafeAreaView>;
}

function lessonSummary(lesson: LessonDetail) {
  return {
    id: lesson.id,
    title: lesson.title,
    lesson_type: lesson.lesson_type,
    position: lesson.position,
    release_day: lesson.release_day,
    required: lesson.required,
    archived_at: lesson.archived_at ?? null,
    updated_at: lesson.updated_at || new Date().toISOString(),
    requires_submission: lesson.requires_submission,
    submission_type: lesson.submission_type || 'manual_complete',
    content_blocks_count: lesson.content_blocks_count,
  };
}



const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: c.surface.page }, header: { minHeight: 68, borderBottomWidth: StyleSheet.hairlineWidth, borderBottomColor: c.border.subtle, paddingHorizontal: 10, paddingVertical: 8, flexDirection: 'row', alignItems: 'center', gap: 7 }, backRow: { minHeight: 68, paddingHorizontal: 10, justifyContent: 'center' }, back: { width: 44, height: 44, borderRadius: 14, alignItems: 'center', justifyContent: 'center' }, flex: { flex: 1, minWidth: 0 }, headerKicker: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1 }, headerTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15, marginTop: 2 }, preview: { minHeight: 30, borderRadius: 15, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, paddingHorizontal: 9, justifyContent: 'center', marginRight: 8 }, previewStacked: { alignSelf: 'flex-start', marginRight: 0, marginTop: 6 }, previewText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 0.6 }, content: { padding: 20, paddingBottom: 90, gap: 14 }, offline: { minHeight: 36, borderRadius: 12, backgroundColor: c.status.warning.bg, justifyContent: 'center', paddingHorizontal: 12 }, offlineText: { color: c.status.warning.fg, fontFamily: fonts.semibold, fontSize: 12 },
}));
