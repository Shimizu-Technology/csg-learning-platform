import { useSession } from '@/providers/session-provider';
import { isAuthoringAdmin } from '@/lib/authoring-permissions';
import { switchColors } from '@/constants/csg-theme';
import { Button } from '@/components/ui/button';
import { themedAlert as Alert } from '@/lib/alerts';
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { AlertCircle, Archive, CalendarDays, Check, Plus, RotateCcw, Save, X } from 'lucide-react-native';
import { useMemo, useRef, useState } from 'react';
import { KeyboardAvoidingView, Platform, ScrollView, StyleSheet, Switch, Text, TextInput, View } from 'react-native';
import { Modal } from '@/components/ui/modal';
import { SafeAreaView } from 'react-native-safe-area-context';

import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { KeepInputAboveKeyboard, useKeepInputAboveKeyboard, usePageSheetKeyboardOffset } from '@/hooks/use-keep-input-above-keyboard';
import { StaffMarkdownEditor } from '@/components/staff-markdown-editor';
import { curriculumDayNames, curriculumModuleTypes, curriculumReleaseDay, curriculumSchedulePatterns, curriculumWeekFor, scheduledDayIndices } from '@/lib/curriculum';
import { authoredContentHasVisibleContent } from '@/lib/authored-content';
import type { CurriculumModuleInput, ExerciseCreateInput, LessonDetail, StaffCurriculumModule } from '@/lib/types';

type ModuleEditorProps = {
  visible: boolean;
  module?: StaffCurriculumModule | null;
  defaultPosition: number;
  onClose: () => void;
  onSave: (input: CurriculumModuleInput) => Promise<void>;
};

function AdminModuleEditorModal({ visible, module, defaultPosition, onClose, onSave }: ModuleEditorProps) {
  const styles = useStyles();
  const { colors: c, scheme } = useTheme();
  const keyboard = useEditorSheetKeyboard();
  const [name, setName] = useState('');
  const [description, setDescription] = useState('');
  const [moduleType, setModuleType] = useState('live_class');
  const [scheduleDays, setScheduleDays] = useState('weekdays');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const reset = () => {
    setName(module?.name || '');
    setDescription(module?.description || '');
    setModuleType(module?.module_type || 'live_class');
    setScheduleDays(module?.schedule_days || 'weekdays');
    setError(null);
  };

  const addedDays = module ? scheduledDayIndices(scheduleDays).filter(day => !scheduledDayIndices(module.schedule_days).includes(day)) : [];
  const scheduleCopy = addedDays.length ? `Adds ${addedDays.map(day => curriculumDayNames[day]).join('/')} slots. Existing exercises keep their days.` : 'Existing exercises keep their days. Days with existing exercises cannot be removed.';

  const submit = async (confirmed = false) => {
    if (module && scheduleDays !== module.schedule_days && !confirmed) {
      Alert.alert('Change module schedule?', scheduleCopy, [{ text: 'Cancel', style: 'cancel' }, { text: 'Save schedule', onPress: () => void submit(true) }]);
      return;
    }
    if (!name.trim()) { setError('Give this module a clear name.'); return; }
    setSaving(true); setError(null);
    try {
      await onSave({
        name: name.trim(),
        description: description.trim(),
        module_type: moduleType,
        schedule_days: scheduleDays,
        position: module?.position ?? defaultPosition,
        total_days: module?.total_days || 0,
        day_offset: module?.day_offset || 0,
        base_updated_at: module?.updated_at,
      });
      onClose();
    } catch (requestError) {
      setError((requestError as Error).message || 'The module could not be saved.');
    } finally { setSaving(false); }
  };

  return <EditorSheet keyboard={keyboard} visible={visible} title={module ? 'Module settings' : 'New module'} subtitle={module ? 'Update how this module is organized.' : 'Choose when this part of the curriculum appears.'} onShow={reset} onClose={onClose} saving={saving} onSave={() => void submit()} saveLabel={module ? 'Save module' : 'Create module'} saveButtonText={module ? 'Save' : 'Create'}>
    {error && <EditorNotice message={error} />}
    <Field label="NAME"><TextInput {...keyboard.inputProps} keyboardAppearance={scheme} accessibilityLabel="Module name" value={name} onChangeText={setName} placeholder="e.g. Live class" placeholderTextColor={c.text.body} style={styles.input} /></Field>
    <Field label="DESCRIPTION"><TextInput {...keyboard.inputProps} keyboardAppearance={scheme} accessibilityLabel="Module description" value={description} onChangeText={setDescription} multiline textAlignVertical="top" placeholder="What belongs in this module?" placeholderTextColor={c.text.body} style={[styles.input, styles.multiline]} /></Field>
    <Field label="TYPE"><ChoiceGrid options={curriculumModuleTypes} selected={moduleType} onSelect={setModuleType} /></Field>
    <Field label="LEARNING DAYS"><ChoiceGrid options={curriculumSchedulePatterns} selected={scheduleDays} onSelect={setScheduleDays} /><Text style={styles.helper}>{module && scheduleDays !== module.schedule_days ? scheduleCopy : 'Existing lessons must already fall on the selected days. Move them first if the schedule cannot be changed.'}</Text></Field>
  </EditorSheet>;
}

type ExerciseEditorProps = {
  visible: boolean;
  module: StaffCurriculumModule | null;
  defaultWeek: number;
  defaultDayIndex?: number;
  onClose: () => void;
  onSave: (input: ExerciseCreateInput) => Promise<void>;
};

function AdminExerciseEditorModal({ visible, module, defaultWeek, defaultDayIndex, onClose, onSave }: ExerciseEditorProps) {
  const styles = useStyles();
  const { colors: c, scheme } = useTheme();
  const keyboard = useEditorSheetKeyboard();
  const [title, setTitle] = useState('');
  const [instructions, setInstructions] = useState('');
  const [week, setWeek] = useState(defaultWeek);
  const [weekdayIndex, setWeekdayIndex] = useState(0);
  const [required, setRequired] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const days = useMemo(() => scheduledDayIndices(module?.schedule_days || 'weekdays'), [module?.schedule_days]);
  const weeks = useMemo(() => Array.from({ length: Math.max(1, module?.week_count || 1, defaultWeek, (module?.week_count || 1) + 1) }, (_, index) => index + 1), [defaultWeek, module?.week_count]);

  const reset = () => {
    if (!module) return;
    setTitle(''); setInstructions(''); setWeek(defaultWeek); setWeekdayIndex(defaultDayIndex !== undefined && days.includes(defaultDayIndex) ? defaultDayIndex : days[0]); setRequired(true); setError(null);
  };

  const submit = async () => {
    if (!title.trim()) { setError('Give this lesson a clear title.'); return; }
    if (!authoredContentHasVisibleContent(instructions)) { setError('Add a starting prompt so the new lesson is useful immediately.'); return; }
    setSaving(true); setError(null);
    try {
      await onSave({ title: title.trim(), instructions, release_day: curriculumReleaseDay(week, weekdayIndex), required, submission_type: 'manual_complete' });
      onClose();
    } catch (requestError) {
      setError((requestError as Error).message || 'The lesson could not be created.');
    } finally { setSaving(false); }
  };

  return <EditorSheet keyboard={keyboard} visible={visible} title="New lesson" subtitle={module ? `Add a useful starting point to ${module.name}.` : 'Choose a module first.'} onShow={reset} onClose={onClose} saving={saving} onSave={() => void submit()} saveLabel="Create and continue" saveButtonText="Create">
    {error && <EditorNotice message={error} />}
    <View style={styles.tip}><Plus color={c.text.body} size={18} /><Text style={styles.tipText}>Start with the title, placement, and student prompt. The full editor opens next for video, submission, filename, and solution details.</Text></View>
    <Field label="TITLE"><TextInput {...keyboard.inputProps} keyboardAppearance={scheme} accessibilityLabel="New lesson title" value={title} onChangeText={setTitle} placeholder="What will students learn or build?" placeholderTextColor={c.text.body} style={styles.input} /></Field>
    <Field label="WEEK"><HorizontalChoices options={weeks.map((value) => ({ value, label: `Week ${value}` }))} selected={week} onSelect={setWeek} /></Field>
    <Field label="DAY"><HorizontalChoices options={days.map((value) => ({ value, label: curriculumDayNames[value] }))} selected={weekdayIndex} onSelect={setWeekdayIndex} /></Field>
    <View style={styles.toggle}><View style={styles.flex}><Text style={styles.toggleTitle}>{required ? 'Required lesson' : 'Optional stretch'}</Text><Text style={styles.toggleCopy}>{required ? 'Counts toward required weekly work.' : 'Available without counting toward required completion.'}</Text></View><Switch accessibilityLabel="Required lesson" value={required} onValueChange={setRequired} {...switchColors(c, required)} /></View>
    <Field label="STARTING PROMPT"><StaffMarkdownEditor accessibilityLabel="New lesson instructions" value={instructions} onChange={setInstructions} /></Field>
  </EditorSheet>;
}

type LessonSettingsProps = {
  visible: boolean;
  lesson: LessonDetail;
  module: StaffCurriculumModule;
  onClose: () => void;
  onMove: (releaseDay: number) => Promise<void>;
  onToggleArchived: () => Promise<void>;
};

function AdminLessonSettingsModal({ visible, lesson, module, onClose, onMove, onToggleArchived }: LessonSettingsProps) {
  const styles = useStyles();
  const { colors: c } = useTheme();
  const [week, setWeek] = useState(curriculumWeekFor(lesson));
  const [weekdayIndex, setWeekdayIndex] = useState(lesson.release_day % 7);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const days = useMemo(() => scheduledDayIndices(module.schedule_days), [module.schedule_days]);
  const weeks = useMemo(() => Array.from({ length: Math.max(module.week_count + 1, curriculumWeekFor(lesson), 1) }, (_, index) => index + 1), [lesson, module.week_count]);
  const nextReleaseDay = curriculumReleaseDay(week, weekdayIndex);
  const moved = nextReleaseDay !== lesson.release_day;

  const reset = () => {
    setWeek(curriculumWeekFor(lesson)); setWeekdayIndex(days.includes(lesson.release_day % 7) ? lesson.release_day % 7 : days[0]); setError(null);
  };

  const move = async () => {
    if (!moved) return;
    setSaving(true); setError(null);
    try { await onMove(nextReleaseDay); onClose(); }
    catch (requestError) { setError((requestError as Error).message || 'The lesson could not be moved.'); }
    finally { setSaving(false); }
  };

  const toggleArchived = () => Alert.alert(
    lesson.archived_at ? 'Restore this lesson?' : 'Archive this lesson?',
    lesson.archived_at ? 'Students can access it again according to its schedule.' : 'Student evidence stays intact, but the lesson disappears from active curriculum.',
    [
      { text: 'Cancel', style: 'cancel' },
      { text: lesson.archived_at ? 'Restore lesson' : 'Archive lesson', style: lesson.archived_at ? 'default' : 'destructive', onPress: () => void (async () => {
        setSaving(true); setError(null);
        try { await onToggleArchived(); onClose(); }
        catch (requestError) { setError((requestError as Error).message || 'The lesson status could not be changed.'); }
        finally { setSaving(false); }
      })() },
    ],
  );

  return <EditorSheet visible={visible} title="Lesson settings" subtitle={lesson.title} onShow={reset} onClose={onClose} saving={saving} onSave={() => void move()} saveLabel="Move lesson" saveButtonText="Move" saveDisabled={!moved}>
    {error && <EditorNotice message={error} />}
    <View style={styles.tip}><CalendarDays color={c.text.body} size={18} /><Text style={styles.tipText}>Placement controls when the lesson appears in this reusable module. Cohort dates are calculated from this schedule.</Text></View>
    <Field label="WEEK"><HorizontalChoices options={weeks.map((value) => ({ value, label: `Week ${value}` }))} selected={week} onSelect={setWeek} /></Field>
    <Field label="DAY"><HorizontalChoices options={days.map((value) => ({ value, label: curriculumDayNames[value] }))} selected={weekdayIndex} onSelect={setWeekdayIndex} /></Field>
    <View style={styles.current}><Check color={c.status.success.fg} size={17} /><Text style={styles.currentText}>{moved ? `Move to Week ${week}, ${curriculumDayNames[weekdayIndex]}` : `Currently Week ${week}, ${curriculumDayNames[weekdayIndex]}`}</Text></View>
    <View style={styles.dangerSection}><Text style={styles.dangerLabel}>VISIBILITY</Text><Text style={styles.dangerCopy}>{lesson.archived_at ? 'This lesson is archived and hidden from active student curriculum.' : 'Archiving is reversible and preserves submissions, progress, and authored content.'}</Text><Pressable accessibilityRole="button" accessibilityLabel={lesson.archived_at ? 'Restore lesson' : 'Archive lesson'} disabled={saving} onPress={toggleArchived} style={[styles.archiveButton, lesson.archived_at && styles.restoreButton]}>{lesson.archived_at ? <RotateCcw color={c.status.success.fg} size={18} /> : <Archive color={c.text.body} size={18} />}<Text style={[styles.archiveText, lesson.archived_at && styles.restoreText]}>{lesson.archived_at ? 'Restore lesson' : 'Archive lesson'}</Text></Pressable></View>
  </EditorSheet>;
}

/** The keyboard handling an EditorSheet shares with its fields. The modal creates it, so its own inputs can take inputProps. */
function useEditorSheetKeyboard() {
  const scrollRef = useRef<ScrollView>(null);
  const sheetRef = useRef<View>(null);
  return { scrollRef, sheetRef, ...useKeepInputAboveKeyboard(scrollRef, sheetRef) };
}

function EditorSheet({ keyboard, visible, title, subtitle, onShow, onClose, saving, onSave, saveLabel, saveButtonText, saveDisabled = false, children }: { keyboard?: ReturnType<typeof useEditorSheetKeyboard>; visible: boolean; title: string; subtitle: string; onShow: () => void; onClose: () => void; saving: boolean; onSave: () => void; saveLabel: string; saveButtonText: string; saveDisabled?: boolean; children: React.ReactNode }) {
  const styles = useStyles();
  const { colors: c } = useTheme();
  const { keyboardVerticalOffset, onSheetLayout } = usePageSheetKeyboardOffset();
  return <Modal visible={visible} animationType="slide" presentationStyle="pageSheet" onShow={onShow} onRequestClose={() => { if (!saving) onClose(); }}><SafeAreaView ref={keyboard?.sheetRef} onLayout={onSheetLayout} style={styles.safe}><KeyboardAvoidingView behavior={Platform.OS === 'ios' ? 'padding' : undefined} keyboardVerticalOffset={keyboardVerticalOffset} style={styles.safe}><View style={styles.header}><Pressable accessibilityRole="button" accessibilityLabel="Close editor" disabled={saving} onPress={onClose} style={styles.headerButton}><X color={c.text.body} size={21} /></Pressable><View style={styles.flex}><Text numberOfLines={1} maxFontSizeMultiplier={fontScaleLimits.title} style={styles.headerTitle}>{title}</Text><Text numberOfLines={1} maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.headerSubtitle}>{subtitle}</Text></View><Button variant="primary" accessibilityRole="button" accessibilityLabel={saveLabel} disabled={saving || saveDisabled} onPress={onSave} style={[styles.save, (saving || saveDisabled) && styles.disabled]}><Save color={c.text.strong} size={16} /><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.saveText}>{saving ? 'Saving' : saveButtonText}</Text></Button></View><ScrollView ref={keyboard?.scrollRef} keyboardDismissMode="interactive" keyboardShouldPersistTaps="handled" {...keyboard?.scrollProps} contentContainerStyle={styles.content}>{keyboard ? <KeepInputAboveKeyboard value={keyboard.inputProps}>{children}</KeepInputAboveKeyboard> : children}</ScrollView></KeyboardAvoidingView></SafeAreaView></Modal>;
}

function Field({ label, children }: { label: string; children: React.ReactNode }) {
  const styles = useStyles(); return <View style={styles.field}><Text style={styles.label}>{label}</Text>{children}</View>; }

function ChoiceGrid<T extends string>({ options, selected, onSelect }: { options: readonly { value: T; label: string }[]; selected: string; onSelect: (value: T) => void }) {
  const styles = useStyles();
  return <View style={styles.choiceGrid}>{options.map((option) => <Pressable key={option.value} accessibilityRole="radio" accessibilityState={{ checked: selected === option.value }} onPress={() => onSelect(option.value)} style={[styles.choice, selected === option.value && styles.choiceActive]}><Text style={[styles.choiceText, selected === option.value && styles.choiceTextActive]}>{option.label}</Text></Pressable>)}</View>;
}

function HorizontalChoices<T extends number>({ options, selected, onSelect }: { options: { value: T; label: string }[]; selected: number; onSelect: (value: T) => void }) {
  const styles = useStyles();
  return <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.horizontalChoices}>{options.map((option) => <Pressable key={option.value} accessibilityRole="radio" accessibilityState={{ checked: selected === option.value }} onPress={() => onSelect(option.value)} style={[styles.choice, selected === option.value && styles.choiceActive]}><Text style={[styles.choiceText, selected === option.value && styles.choiceTextActive]}>{option.label}</Text></Pressable>)}</ScrollView>;
}

function EditorNotice({ message }: { message: string }) {
  const styles = useStyles();
  const { colors: c } = useTheme(); return <View accessibilityRole="alert" style={styles.error}><AlertCircle color={c.text.body} size={18} /><Text style={styles.errorText}>{message}</Text></View>; }

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: c.surface.page }, flex: { flex: 1, minWidth: 0 }, header: { minHeight: 70, borderBottomWidth: StyleSheet.hairlineWidth, borderBottomColor: c.border.subtle, paddingHorizontal: 10, flexDirection: 'row', alignItems: 'center', gap: 8 }, headerButton: { width: 44, height: 44, borderRadius: 14, alignItems: 'center', justifyContent: 'center' }, headerTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15 }, headerSubtitle: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, marginTop: 3 }, save: { minHeight: 44, borderRadius: 14,  paddingHorizontal: 12, flexDirection: 'row', alignItems: 'center', gap: 6 }, saveText: { color: c.text.onAction, fontFamily: fonts.bold, fontSize: 12 }, disabled: { opacity: 0.42 }, content: { padding: 18, paddingBottom: 70, gap: 19 }, field: { gap: 8 }, label: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 0.8 }, input: { minHeight: 50, borderRadius: 15, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, color: c.text.strong, fontFamily: fonts.regular, fontSize: 13, paddingHorizontal: 13, paddingVertical: 12 }, multiline: { minHeight: 92, lineHeight: 20 }, helper: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17 }, choiceGrid: { flexDirection: 'row', flexWrap: 'wrap', gap: 8 }, horizontalChoices: { gap: 8 }, choice: { minHeight: 44, borderRadius: 14, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, paddingHorizontal: 14, alignItems: 'center', justifyContent: 'center' }, choiceActive: { borderColor: c.selection.indicator, backgroundColor: c.selection.bg, borderWidth: 2 }, choiceText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 }, choiceTextActive: { color: c.text.strong, fontFamily: fonts.extraBold }, tip: { borderRadius: 16, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, padding: 13, flexDirection: 'row', alignItems: 'flex-start', gap: 10 }, tipText: { flex: 1, color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17 }, error: { borderRadius: 16, borderWidth: 1, borderColor: c.status.danger.border, backgroundColor: c.status.danger.bg, padding: 13, flexDirection: 'row', alignItems: 'flex-start', gap: 9 }, errorText: { flex: 1, color: c.status.danger.fg, fontFamily: fonts.semibold, fontSize: 12, lineHeight: 17 }, toggle: { minHeight: 76, borderRadius: 16, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 13, flexDirection: 'row', alignItems: 'center', gap: 12 }, toggleTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 13 }, toggleCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 16, marginTop: 3 }, current: { borderRadius: 14, backgroundColor: c.status.success.bg, padding: 12, flexDirection: 'row', alignItems: 'center', gap: 8 }, currentText: { flex: 1, color: c.status.success.fg, fontFamily: fonts.semibold, fontSize: 12 }, dangerSection: { borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: c.status.danger.border, paddingTop: 20, gap: 9 }, dangerLabel: { color: c.status.danger.fg, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 0.8 }, dangerCopy: { color: c.status.danger.fg, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17 }, archiveButton: { minHeight: 50, borderRadius: 15, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8 }, archiveText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 }, restoreButton: { borderColor: c.border.strong, backgroundColor: c.surface.sunken }, restoreText: { color: c.text.strong },
}));

export function ModuleEditorModal(props: ModuleEditorProps) {
  const { user } = useSession();
  return isAuthoringAdmin(user) ? <AdminModuleEditorModal {...props} /> : null;
}

export function ExerciseEditorModal(props: ExerciseEditorProps) {
  const { user } = useSession();
  return isAuthoringAdmin(user) ? <AdminExerciseEditorModal {...props} /> : null;
}

export function LessonSettingsModal(props: LessonSettingsProps) {
  const { user } = useSession();
  return isAuthoringAdmin(user) ? <AdminLessonSettingsModal {...props} /> : null;
}
