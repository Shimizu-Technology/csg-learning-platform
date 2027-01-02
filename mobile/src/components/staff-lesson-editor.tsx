import { BackButton } from '@/components/back-button';
import { brand } from '../lib/brand'
import { useSession } from '@/providers/session-provider';
import { isAuthoringAdmin, sharedLibraryReadOnlyNotice } from '@/lib/authoring-permissions';
import { switchColors } from '@/constants/csg-theme';
import { Button } from '@/components/ui/button';
import { themedAlert as Alert } from '@/lib/alerts';
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { AlertCircle, Check, Cloud, Eye, FileCode2, Film, Pencil, RefreshCw, Save, Trash2 } from 'lucide-react-native';
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { KeyboardAvoidingView, Platform, ScrollView, StyleSheet, Switch, Text, TextInput, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { LessonContentBlockCard } from '@/components/lesson-content-block';
import { LessonObjectives } from '@/components/lesson-objectives';
import { useMaintenanceBannerHeight } from '@/components/maintenance-banner';
import { KeepInputAboveKeyboard, useKeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';
import { RubricPanel } from '@/components/rubric-panel';
import { runnerForDraft } from '@/lib/code-runner';
import { StaffCodeRunnerSettings } from '@/components/staff-code-runner-settings';
import { StaffLearningDesignEditor } from '@/components/staff-learning-design-editor';
import { StaffMarkdownEditor } from '@/components/staff-markdown-editor';
import { StaffVideoSourceEditor } from '@/components/staff-video-source-editor';
import { fontScaleLimits, fonts, monoFont } from '@/constants/csg-theme';
import { authoredContentSource } from '@/lib/authored-content';
import { webLessonUrl } from '@/lib/hafa-starter-links';
import { ApiError } from '@/lib/api';
import { clearLessonEditorDraft, loadLessonEditorDraft, saveLessonEditorDraft } from '@/lib/curriculum-draft-storage';
import { fieldsForLesson, lessonEditorFieldsMatch, lessonEditorInput, lessonEditorValidation, lessonPreviewForFields, lessonSubmissionOptions, type LessonEditorFields } from '@/lib/lesson-editor';
import type { LearningObjective, LessonDetail, LessonEditorInput, Rubric } from '@/lib/types';
import type { VideoUploadAsset, VideoUploadProgress } from '@/lib/video-upload';

interface StaffLessonEditorProps {
  lesson: LessonDetail;
  userId: number;
  onBack: () => void;
  onOpenWeb?: () => void;
  onSave: (input: LessonEditorInput) => Promise<LessonDetail>;
  onReload: () => Promise<LessonDetail>;
  objectiveCatalog?: LearningObjective[];
  rubricCatalog?: Rubric[];
  catalogLoading?: boolean;
  catalogError?: boolean;
  canCreateResources?: boolean;
  onRetryCatalogs?: () => void;
  onCreateObjective?: (input: { code: string; title: string; description?: string; success_criteria: string }) => Promise<LearningObjective>;
  onCreateRubric?: (input: { title: string; description?: string; criteria: { title: string; description: string }[] }) => Promise<Rubric>;
  onUploadVideo: (asset: VideoUploadAsset, contentBlockId: number | undefined, onProgress: VideoUploadProgress, signal: AbortSignal) => Promise<{ s3_video_key: string; s3_video_content_type: string; s3_video_size: number }>;
  onAbandonVideo: (s3Key: string) => Promise<void>;
  onScheduleVideoCleanup: (s3Key: string) => Promise<void>;
  onRetryVideoCleanups: () => Promise<void>;
}

type DraftStatus = 'loading' | 'saved' | 'saving' | 'error';

function retrievalCheckForDraft(server: LessonEditorFields['retrieval_check'], draft?: LessonEditorFields['retrieval_check']) {
  if (!draft || draft.content_block_id !== server.content_block_id || server.attempt_count > 0) return server;
  return { ...draft, content_block_id: server.content_block_id, attempt_count: server.attempt_count };
}

export function StaffLessonEditor(props: StaffLessonEditorProps) {
  const { user } = useSession();
  if (!isAuthoringAdmin(user)) return user?.is_staff ? <StaffLessonReadOnlyPreview lesson={props.lesson} onBack={props.onBack} /> : null;
  return <AdminLessonEditor {...props} />;
}

export function StaffLessonReadOnlyPreview({ lesson, onBack }: Pick<StaffLessonEditorProps, 'lesson' | 'onBack'>) {
  const styles = useStyles();
  return <SafeAreaView style={styles.safe}>
    <View style={styles.header}>
      <BackButton style={styles.headerButton} onPress={onBack} />
      <Text style={styles.headerTitle}>Lesson preview</Text>
    </View>
    <ScrollView contentContainerStyle={styles.content}>
      <Text style={styles.sectionTitle}>{lesson.title}</Text>
      <Text style={styles.sectionCopy}>{sharedLibraryReadOnlyNotice}</Text>
      <LessonObjectives objectives={lesson.objectives} />
      {[...lesson.content_blocks].sort((a, b) => a.position - b.position).map((block) => <View key={block.id}>
        <RubricPanel rubric={block.rubric} />
        <LessonContentBlockCard block={block} lesson={lesson} />
      </View>)}
    </ScrollView>
  </SafeAreaView>;
}

function AdminLessonEditor({ lesson, userId, onBack, onOpenWeb, onSave, onReload, objectiveCatalog = [], rubricCatalog = [], catalogLoading = false, catalogError = false, canCreateResources = false, onRetryCatalogs = () => undefined, onCreateObjective, onCreateRubric, onUploadVideo, onAbandonVideo, onScheduleVideoCleanup, onRetryVideoCleanups }: StaffLessonEditorProps) {
  const styles = useStyles();
  const { colors: c, scheme } = useTheme();
  const maintenanceBannerHeight = useMaintenanceBannerHeight();
  const [initialLesson] = useState(lesson);
  const initialFields = useMemo(() => fieldsForLesson(initialLesson), [initialLesson]);
  const [sourceLesson, setSourceLesson] = useState(initialLesson);
  const [fields, setFields] = useState(initialFields);
  const latestFields = useRef(fields);
  useLayoutEffect(() => { latestFields.current = fields; }, [fields]);
  const [baseUpdatedAt, setBaseUpdatedAt] = useState(initialLesson.updated_at || '');
  const [draftReady, setDraftReady] = useState(false);
  const [draftStatus, setDraftStatus] = useState<DraftStatus>('loading');
  const [recovered, setRecovered] = useState(false);
  const [legacyHtmlDraft, setLegacyHtmlDraft] = useState(false);
  const [staleDraft, setStaleDraft] = useState(false);
  const [mode, setMode] = useState<'edit' | 'preview'>('edit');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [conflict, setConflict] = useState(false);
  const [videoUploading, setVideoUploading] = useState(false);
  const scrollRef = useRef<ScrollView>(null);
  const keyboardSpace = useKeepInputAboveKeyboard(scrollRef);
  const serverFields = useMemo(() => fieldsForLesson(sourceLesson), [sourceLesson]);
  const dirty = !lessonEditorFieldsMatch(fields, serverFields);
  const previewLesson = useMemo(() => lessonPreviewForFields(sourceLesson, fields, objectiveCatalog, rubricCatalog), [fields, objectiveCatalog, rubricCatalog, sourceLesson]);
  const videoBlock = sourceLesson.content_blocks.find((block) => ['video', 'recording'].includes(block.block_type));
  const selectedSubmission = lessonSubmissionOptions.find((option) => option.value === fields.submission_type)!;

  useEffect(() => {
    let active = true;
    void loadLessonEditorDraft(userId, initialLesson.id).then(async (draft) => {
      if (!active) return;
      const restoredFields = draft ? {
          ...initialFields,
          title: draft.title,
          required: draft.required,
          video_url: draft.video_url,
          s3_video_key: draft.s3_video_key !== undefined ? draft.s3_video_key : initialFields.s3_video_key,
          s3_video_content_type: draft.s3_video_content_type !== undefined ? draft.s3_video_content_type : initialFields.s3_video_content_type,
          s3_video_size: draft.s3_video_size !== undefined ? draft.s3_video_size : initialFields.s3_video_size,
          filename: draft.filename,
          instructions: draft.instructions,
          solution: draft.solution,
          submission_type: draft.submission_type,
          runner: runnerForDraft(initialFields.runner, draft.runner, draft.base_updated_at === initialLesson.updated_at),
          ...(draft.objective_alignments ? { objective_alignments: draft.objective_alignments } : {}),
          ...(draft.rubric_id !== undefined ? { rubric_id: draft.rubric_id } : {}),
          retrieval_check: retrievalCheckForDraft(initialFields.retrieval_check, draft.retrieval_check),
        } : null;
      if (draft && restoredFields && !lessonEditorFieldsMatch(restoredFields, initialFields)) {
        setLegacyHtmlDraft(authoredContentSource(initialFields.instructions).format === 'markdown' && authoredContentSource(restoredFields.instructions).format === 'html');
        setFields(restoredFields);
        setBaseUpdatedAt(draft.base_updated_at);
        setRecovered(true);
        setStaleDraft(Boolean(initialLesson.updated_at && draft.base_updated_at !== initialLesson.updated_at));
      } else if (draft) {
        await clearLessonEditorDraft(userId, initialLesson.id).catch(() => undefined);
      }
      if (active) { setDraftReady(true); setDraftStatus('saved'); }
    }).catch(() => {
      if (active) { setDraftReady(true); setDraftStatus('error'); }
    });
    return () => { active = false; };
  }, [initialFields, initialLesson.id, initialLesson.updated_at, userId]);

  const persistDraft = useCallback(async () => {
    if (!draftReady) return;
    if (lessonEditorFieldsMatch(fields, fieldsForLesson(sourceLesson))) {
      await clearLessonEditorDraft(userId, sourceLesson.id);
      setDraftStatus('saved');
      return;
    }
    setDraftStatus('saving');
    try {
      await saveLessonEditorDraft(userId, sourceLesson.id, fields, baseUpdatedAt);
      setDraftStatus('saved');
    } catch {
      setDraftStatus('error');
    }
  }, [baseUpdatedAt, draftReady, fields, sourceLesson, userId]);

  useEffect(() => {
    if (!draftReady) return undefined;
    const timer = setTimeout(() => void persistDraft(), 400);
    return () => clearTimeout(timer);
  }, [draftReady, fields, baseUpdatedAt, persistDraft]);

  const update = <K extends keyof LessonEditorFields>(key: K, value: LessonEditorFields[K]) => {
    setFields((current) => ({ ...current, [key]: value }));
    setError(null);
    setNotice(null);
  };

  const updateVideo = (patch: Partial<Pick<LessonEditorFields, 'video_url' | 's3_video_key' | 's3_video_content_type' | 's3_video_size'>>) => {
    setFields((current) => ({ ...current, ...patch }));
    setError(null);
    setNotice(null);
  };

  const updateSubmissionType = (submissionType: LessonEditorFields['submission_type']) => {
    setFields((current) => ({
      ...current,
      submission_type: submissionType,
      runner: submissionType === 'text_submission' ? current.runner : { ...current.runner, enabled: false },
    }));
    setError(null);
    setNotice(null);
  };

  const showMode = (nextMode: 'edit' | 'preview') => {
    if (nextMode === 'preview' && videoUploading) { Alert.alert('Video upload in progress', 'Keep this editor open until the video is ready to preview.'); return; }
    setMode(nextMode);
    requestAnimationFrame(() => scrollRef.current?.scrollTo({ y: 0, animated: false }));
  };

  const leave = () => {
    if (videoUploading) { Alert.alert('Video upload in progress', 'Keep this screen open until the video is ready to save.'); return; }
    if (!dirty) { onBack(); return; }
    Alert.alert('Keep this draft?', 'Your edits stay safely on this device so you can return later.', [
      { text: 'Continue editing', style: 'cancel' },
      { text: 'Leave and keep draft', onPress: () => { void persistDraft().finally(onBack); } },
    ]);
  };

  const save = async () => {
    if (legacyHtmlDraft) { setError('Choose whether to keep saved Markdown or use the HTML draft before saving.'); return; }
    if (videoUploading) { setError('Wait for the video upload to finish before saving.'); return; }
    const validation = lessonEditorValidation(fields);
    if (validation) { setError(validation); setMode('edit'); return; }
    if (!baseUpdatedAt) { setError('Refresh this lesson before saving so changes can be protected.'); return; }
    setSaving(true); setError(null); setNotice(null);
    try {
      const saved = await onSave(lessonEditorInput(sourceLesson, fields, baseUpdatedAt));
      const nextFields = fieldsForLesson(saved);
      setSourceLesson(saved); setFields(nextFields); setBaseUpdatedAt(saved.updated_at || '');
      setConflict(false); setRecovered(false); setStaleDraft(false); setLegacyHtmlDraft(false); setNotice('Lesson saved. View as student now uses this version.');
      await clearLessonEditorDraft(userId, lesson.id);
      setDraftStatus('saved');
    } catch (saveError) {
      if (saveError instanceof ApiError && (saveError.status === 409 || saveError.code === 'stale_editor')) {
        setConflict(true);
        setError('This lesson changed elsewhere after your draft began. Your edits are still safe.');
      } else {
        setError((saveError as Error).message || 'The lesson could not be saved.');
      }
    } finally {
      setSaving(false);
    }
  };

  const rebase = async () => {
    setSaving(true); setError(null);
    try {
      const latest = await onReload();
      if (!latest.updated_at) throw new Error('The latest lesson version is unavailable.');
      const current = latestFields.current;
      const rebased = { ...current, runner: runnerForDraft(fieldsForLesson(latest).runner, current.runner) };
      setFields(rebased);
      setSourceLesson(latest); setBaseUpdatedAt(latest.updated_at); setConflict(false); setStaleDraft(false);
      setNotice('Latest version loaded underneath your draft. Review your edits, then save again.');
      await saveLessonEditorDraft(userId, latest.id, rebased, latest.updated_at);
    } catch (reloadError) {
      setError((reloadError as Error).message || 'The latest lesson could not be loaded.');
    } finally {
      setSaving(false);
    }
  };

  const discard = () => Alert.alert('Discard this draft?', 'This removes the device copy and loads the latest saved lesson.', [
    { text: 'Keep editing', style: 'cancel' },
    { text: 'Discard draft', style: 'destructive', onPress: () => void (async () => {
      setSaving(true); setError(null);
      try {
        const stagedVideoKey = fields.s3_video_key && fields.s3_video_key !== serverFields.s3_video_key ? fields.s3_video_key : null;
        const latest = await onReload();
        if (stagedVideoKey) await onScheduleVideoCleanup(stagedVideoKey);
        await clearLessonEditorDraft(userId, lesson.id);
        setSourceLesson(latest); setFields(fieldsForLesson(latest)); setBaseUpdatedAt(latest.updated_at || '');
        setConflict(false); setRecovered(false); setStaleDraft(false); setLegacyHtmlDraft(false); setNotice('Draft discarded. You are editing the latest saved lesson.');
        setDraftStatus('saved');
        if (stagedVideoKey) void onRetryVideoCleanups().catch(() => undefined);
      } catch (reloadError) {
        setError((reloadError as Error).message || 'The latest lesson could not be loaded.');
      } finally { setSaving(false); }
    })() },
  ]);

  return <SafeAreaView edges={['top', 'bottom']} style={styles.safe}><KeyboardAvoidingView behavior={Platform.OS === 'ios' ? 'padding' : undefined} keyboardVerticalOffset={maintenanceBannerHeight} style={styles.safe}>
    <View style={styles.header}><BackButton style={styles.headerButton} onPress={leave} /><View style={styles.headerCopy}><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.headerKicker}>CURRICULUM EDITOR</Text><Text numberOfLines={1} maxFontSizeMultiplier={fontScaleLimits.title} style={styles.headerTitle}>{fields.title || 'Untitled lesson'}</Text></View><Button variant="primary" accessibilityRole="button" accessibilityLabel="Save lesson" disabled={!dirty || saving || videoUploading || !draftReady || legacyHtmlDraft} onPress={() => void save()} style={[styles.saveHeader, (!dirty || saving || videoUploading || !draftReady || legacyHtmlDraft) && styles.disabled]}><Save color={c.text.strong} size={17} /><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.saveHeaderText}>{videoUploading ? 'Uploading' : saving ? 'Saving' : 'Save'}</Text></Button></View>
    {/* One row that scrolls sideways at the largest text (UI-01), not a wrapped second row. */}
    <ScrollView horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled" style={styles.modeBar} contentContainerStyle={styles.modeRow}><Pressable accessibilityRole="button" accessibilityState={{ selected: mode === 'edit' }} onPress={() => showMode('edit')} style={[styles.modeButton, mode === 'edit' && styles.modeButtonActive]}><Pencil color={mode === 'edit' ? c.selection.indicator : c.text.body} size={17} /><Text maxFontSizeMultiplier={fontScaleLimits.utility} numberOfLines={1} style={[styles.modeText, mode === 'edit' && styles.modeTextActive]}>Edit</Text></Pressable><Pressable accessibilityRole="button" accessibilityState={{ selected: mode === 'preview' }} disabled={videoUploading} onPress={() => showMode('preview')} style={[styles.modeButton, mode === 'preview' && styles.modeButtonActive, videoUploading && styles.disabled]}><Eye color={mode === 'preview' ? c.selection.indicator : c.text.body} size={17} /><Text maxFontSizeMultiplier={fontScaleLimits.utility} numberOfLines={1} style={[styles.modeText, mode === 'preview' && styles.modeTextActive]}>Preview draft</Text></Pressable><Text numberOfLines={1} maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.draftStatus}>{draftStatus === 'loading' ? 'Loading draft…' : draftStatus === 'saving' ? 'Saving draft…' : draftStatus === 'error' ? 'Draft not saved' : dirty ? 'Saved on device' : 'Up to date'}</Text></ScrollView>
    <ScrollView ref={scrollRef} keyboardDismissMode="interactive" keyboardShouldPersistTaps="handled" {...keyboardSpace.scrollProps} contentContainerStyle={styles.content}><KeepInputAboveKeyboard value={keyboardSpace.inputProps}>
      {onOpenWeb && <Button variant="secondary" label="Open full editor on web" onPress={onOpenWeb} />}
      {recovered && <Notice icon={<Cloud color={c.text.body} size={18} />} tone="ruby" title="Draft recovered" copy={staleDraft ? 'This draft began before the latest server update. Refresh its base before saving.' : 'Your unsaved edits were restored from this device.'} />}
      {legacyHtmlDraft && <View style={styles.conflict} accessibilityRole="alert"><View style={styles.flex}>
        <Text style={styles.conflictTitle}>This draft came from an older app version and is in HTML.</Text>
        <Text style={styles.conflictCopy}>The saved lesson is Markdown. Choose which instructions to keep before saving. Your other draft edits stay intact.</Text>
        <Button variant="secondary" label="Keep saved Markdown" onPress={() => { update('instructions', serverFields.instructions); setLegacyHtmlDraft(false); }} />
        <Button variant="secondary" label="Use draft anyway" onPress={() => setLegacyHtmlDraft(false)} />
      </View></View>}
      {conflict && <View accessibilityRole="alert" style={styles.conflict}><AlertCircle color={c.status.warning.fg} size={21} /><View style={styles.flex}><Text style={styles.conflictTitle}>Someone else updated this lesson</Text><Text style={styles.conflictCopy}>Load the latest version underneath your draft. Fields in your draft will win when you save again.</Text><Pressable accessibilityRole="button" disabled={saving} onPress={() => void rebase()} style={styles.conflictAction}><RefreshCw color={c.status.warning.fg} size={16} /><Text style={styles.conflictActionText}>Refresh base and keep draft</Text></Pressable></View></View>}
      {error && <Notice icon={<AlertCircle color={c.status.danger.fg} size={18} />} tone="danger" title="Something needs attention" copy={error} />}
      {notice && <Notice icon={<Check color={c.status.success.fg} size={18} />} tone="success" title="Ready" copy={notice} />}
      {mode === 'preview' ? <DraftPreview lesson={previewLesson} dirty={dirty} /> : <>
        <EditorSection eyebrow="1 · ESSENTIALS" title="Lesson details" copy="Keep the title specific enough to find quickly in the curriculum library.">
          <Field label="TITLE"><TextInput {...keyboardSpace.inputProps} keyboardAppearance={scheme} accessibilityLabel="Lesson title" value={fields.title} onChangeText={(value) => update('title', value)} placeholder="What will students learn or build?" placeholderTextColor={c.text.body} style={styles.input} /></Field>
          <View style={styles.toggle}><View style={styles.flex}><Text style={styles.toggleTitle}>{fields.required ? 'Required lesson' : 'Optional stretch'}</Text><Text style={styles.toggleCopy}>{fields.required ? 'Counts toward the student’s required weekly work.' : 'Visible to students without counting toward required completion.'}</Text></View><Switch accessibilityLabel="Required lesson" value={fields.required} onValueChange={(value) => update('required', value)} {...switchColors(c, fields.required)}  /></View>
        </EditorSection>
        <EditorSection eyebrow="2 · WATCH" title="Lesson video" copy={`Use a video link or upload the lesson file directly to ${brand.schoolShortName}.`}>
          <StaffVideoSourceEditor
            value={{ video_url: fields.video_url, s3_video_key: fields.s3_video_key, s3_video_content_type: fields.s3_video_content_type, s3_video_size: fields.s3_video_size }}
            persistedS3Key={videoBlock?.s3_video_key || null}
            uploadedAt={videoBlock?.s3_video_uploaded_at}
            uploadedBy={videoBlock?.s3_video_uploaded_by}
            onChange={updateVideo}
            onUpload={(asset, onProgress, signal) => onUploadVideo(asset, videoBlock?.id, onProgress, signal)}
            onAbandon={onAbandonVideo}
            onCleanupDeferred={onScheduleVideoCleanup}
            onBusyChange={setVideoUploading}
          />
        </EditorSection>
        <EditorSection eyebrow="3 · BUILD" title="Exercise and submission" copy="Write the student-facing task first, then keep the answer in the instructor-only solution.">
          <Field label="INSTRUCTIONS"><StaffMarkdownEditor starterLinks={{ lessonReturn: { url: webLessonUrl(sourceLesson.id, sourceLesson.cohort_id), label: fields.title }, hint: 'practice' }} value={fields.instructions} onChange={(value) => update('instructions', value)} /></Field>
          <Field label="FILENAME"><View style={styles.inputWithIcon}><FileCode2 color={c.text.muted} size={17} /><TextInput {...keyboardSpace.inputProps} keyboardAppearance={scheme} accessibilityLabel="Exercise filename" autoCapitalize="none" autoCorrect={false} value={fields.filename} onChangeText={(value) => update('filename', value)} placeholder="e.g. 111.rb or styles.css" placeholderTextColor={c.text.body} style={styles.inlineInput} /></View></Field>
          <Field label="SUBMISSION"><ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chips}>{lessonSubmissionOptions.map((option) => <Pressable key={option.value} accessibilityRole="button" accessibilityState={{ selected: fields.submission_type === option.value }} onPress={() => updateSubmissionType(option.value)} style={[styles.chip, fields.submission_type === option.value && styles.chipActive]}><Text style={[styles.chipText, fields.submission_type === option.value && styles.chipTextActive]}>{option.label}</Text></Pressable>)}</ScrollView><Text style={styles.helper}>{selectedSubmission.description}</Text></Field>
          {fields.submission_type === 'text_submission' && <StaffCodeRunnerSettings value={fields.runner} onChange={(runner) => update('runner', runner)} />}
          <Field label="INSTRUCTOR SOLUTION"><TextInput {...keyboardSpace.inputProps} keyboardAppearance={scheme} accessibilityLabel="Instructor solution" autoCapitalize="none" autoCorrect={false} multiline spellCheck={false} textAlignVertical="top" value={fields.solution} onChangeText={(value) => update('solution', value)} placeholder="Reference answer, walkthrough, or grading notes…" placeholderTextColor={c.text.body} style={[styles.input, styles.solution]} /><Text style={styles.privateCopy}>Staff only. Students never receive this content.</Text></Field>
        </EditorSection>
        <StaffLearningDesignEditor
          lesson={sourceLesson}
          fields={fields}
          objectives={objectiveCatalog}
          rubrics={rubricCatalog}
          catalogLoading={catalogLoading}
          catalogError={catalogError}
          canCreateResources={canCreateResources}
          onRetryCatalogs={onRetryCatalogs}
          onChange={(next) => { setFields(next); setError(null); setNotice(null); }}
          onCreateObjective={async (input) => {
            if (!onCreateObjective) throw new Error('Only admins can create curriculum objectives.');
            return onCreateObjective(input);
          }}
          onCreateRubric={async (input) => {
            if (!onCreateRubric) throw new Error('Only admins can create curriculum rubrics.');
            return onCreateRubric(input);
          }}
        />
        <View style={styles.actions}><Button variant="primary" accessibilityRole="button" accessibilityLabel="Save lesson changes" disabled={!dirty || saving || videoUploading || !draftReady || legacyHtmlDraft} onPress={() => void save()} style={[styles.primary, (!dirty || saving || videoUploading || !draftReady || legacyHtmlDraft) && styles.disabled]}><Save color={c.text.strong} size={19} /><Text style={styles.primaryText}>{videoUploading ? 'Uploading video…' : saving ? 'Saving lesson…' : dirty ? 'Save lesson changes' : 'Everything is saved'}</Text></Button>{dirty && <Pressable accessibilityRole="button" disabled={saving || videoUploading} onPress={discard} style={styles.discard}><Trash2 color={c.text.body} size={17} /><Text style={styles.discardText}>Discard device draft</Text></Pressable>}</View>
      </>}
    </KeepInputAboveKeyboard></ScrollView>
  </KeyboardAvoidingView></SafeAreaView>;
}

function DraftPreview({ lesson, dirty }: { lesson: LessonDetail; dirty: boolean }) {
  const styles = useStyles();
  const { colors: c } = useTheme();
  return <View style={styles.preview}><Notice icon={<Eye color={c.text.body} size={18} />} tone="ruby" title={dirty ? 'Viewing as student: unsaved draft' : 'Viewing as student: saved lesson'} copy={dirty ? 'This preview uses the draft on your device. Save when it looks right.' : 'This matches the lesson version students will receive.'} /><View style={styles.previewHero}><View style={styles.previewIcon}><Film color={c.text.body} size={20} /></View><Text style={styles.previewType}>{lesson.lesson_type.toUpperCase()}</Text><Text style={styles.previewTitle}>{lesson.title}</Text><Text style={styles.previewMeta}>{lesson.required ? 'Required' : 'Optional'} · {lesson.content_blocks.length} blocks</Text></View><LessonObjectives objectives={lesson.objectives} /><View style={styles.previewBlocks}>{[...lesson.content_blocks].sort((a, b) => a.position - b.position).map((block) => <View key={block.id} style={styles.previewBlock}><RubricPanel rubric={block.rubric} /><LessonContentBlockCard block={block} lesson={lesson} /></View>)}</View>{!lesson.content_blocks.length && <View style={styles.empty}><Text style={styles.emptyTitle}>Nothing to preview yet</Text><Text style={styles.emptyCopy}>Add a video link or exercise instructions to build the student view.</Text></View>}</View>;
}

function EditorSection({ eyebrow, title, copy, children }: { eyebrow: string; title: string; copy: string; children: React.ReactNode }) {
  const styles = useStyles();
  return <View style={styles.section}><Text style={styles.eyebrow}>{eyebrow}</Text><Text style={styles.sectionTitle}>{title}</Text><Text style={styles.sectionCopy}>{copy}</Text><View style={styles.fields}>{children}</View></View>;
}

function Field({ label, children }: { label: string; children: React.ReactNode }) {
  const styles = useStyles();
  return <View style={styles.field}><Text style={styles.label}>{label}</Text>{children}</View>;
}

function Notice({ icon, tone, title, copy }: { icon: React.ReactNode; tone: 'ruby' | 'danger' | 'success'; title: string; copy: string }) {
  const styles = useStyles();
  return <View accessibilityRole={tone === 'danger' ? 'alert' : undefined} style={[styles.notice, tone === 'danger' && styles.noticeDanger, tone === 'success' && styles.noticeSuccess]}>{icon}<View style={styles.flex}><Text style={[styles.noticeTitle, tone === 'danger' && styles.noticeDangerText, tone === 'success' && styles.noticeSuccessText]}>{title}</Text><Text style={[styles.noticeCopy, tone === 'danger' && styles.noticeDangerText, tone === 'success' && styles.noticeSuccessText]}>{copy}</Text></View></View>;
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: c.surface.page }, flex: { flex: 1, minWidth: 0 }, header: { minHeight: 68, borderBottomWidth: StyleSheet.hairlineWidth, borderBottomColor: c.border.subtle, paddingHorizontal: 10, flexDirection: 'row', alignItems: 'center', gap: 7 }, headerButton: { width: 44, height: 44, borderRadius: 14, alignItems: 'center', justifyContent: 'center' }, headerCopy: { flex: 1, minWidth: 0 }, headerKicker: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1 }, headerTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15, marginTop: 2 }, saveHeader: { minHeight: 44, borderRadius: 14,  paddingHorizontal: 13, flexDirection: 'row', alignItems: 'center', gap: 6 }, saveHeaderText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 12 }, disabled: { opacity: 0.42 },
  modeBar: { flexGrow: 0, borderBottomWidth: StyleSheet.hairlineWidth, borderBottomColor: c.border.subtle, backgroundColor: c.surface.raised }, modeRow: { flexGrow: 1, minHeight: 54, paddingHorizontal: 12, flexDirection: 'row', alignItems: 'center', gap: 5 }, modeButton: { minHeight: 44, borderRadius: 13, paddingHorizontal: 11, flexDirection: 'row', alignItems: 'center', gap: 6 }, modeButtonActive: { backgroundColor: c.selection.bg, borderColor: c.selection.indicator, borderWidth: 2 }, modeText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 }, modeTextActive: { color: c.text.strong, fontFamily: fonts.extraBold }, draftStatus: { flexGrow: 1, minWidth: 96, color: c.text.body, fontFamily: fonts.medium, fontSize: 12, textAlign: 'right' }, content: { padding: 16, paddingBottom: 80, gap: 13 },
  notice: { borderRadius: 16, borderWidth: 1, borderColor: c.status.warning.border, backgroundColor: c.status.warning.bg, padding: 13, flexDirection: 'row', alignItems: 'flex-start', gap: 10 }, noticeDanger: { borderColor: c.status.danger.border, backgroundColor: c.status.danger.bg }, noticeSuccess: { borderColor: c.status.success.border, backgroundColor: c.status.success.bg }, noticeTitle: { color: c.status.warning.fg, fontFamily: fonts.bold, fontSize: 13 }, noticeDangerText: { color: c.status.danger.fg }, noticeSuccessText: { color: c.status.success.fg }, noticeCopy: { color: c.status.warning.fg, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17, marginTop: 3 }, conflict: { borderRadius: 18, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, padding: 14, flexDirection: 'row', alignItems: 'flex-start', gap: 11 }, conflictTitle: { color: c.status.warning.fg, fontFamily: fonts.bold, fontSize: 14 }, conflictCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17, marginTop: 4 }, conflictAction: { alignSelf: 'flex-start', minHeight: 44, borderRadius: 13, borderWidth: 1, borderColor: c.border.strong, paddingHorizontal: 12, flexDirection: 'row', alignItems: 'center', gap: 7, marginTop: 10 }, conflictActionText: { color: c.status.warning.fg, fontFamily: fonts.bold, fontSize: 12 },
  section: { borderRadius: 21, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.sunken, padding: 16 }, eyebrow: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1 }, sectionTitle: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 19, marginTop: 7 }, sectionCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 18, marginTop: 5 }, fields: { gap: 16, marginTop: 18 }, field: { gap: 7 }, label: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 0.8 }, input: { minHeight: 50, borderRadius: 15, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, color: c.text.strong, fontFamily: fonts.regular, fontSize: 13, paddingHorizontal: 13, paddingVertical: 12 }, solution: { minHeight: 160, lineHeight: 20, fontFamily: monoFont }, inputWithIcon: { minHeight: 50, borderRadius: 15, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, paddingHorizontal: 13, flexDirection: 'row', alignItems: 'center', gap: 9 }, inlineInput: { flex: 1, color: c.text.strong, fontFamily: fonts.regular, fontSize: 13, paddingVertical: 12 }, toggle: { minHeight: 76, borderRadius: 16, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 13, flexDirection: 'row', alignItems: 'center', gap: 12 }, toggleTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 13 }, toggleCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 16, marginTop: 3 }, chips: { gap: 7 }, chip: { minHeight: 44, borderRadius: 14, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, paddingHorizontal: 14, alignItems: 'center', justifyContent: 'center' }, chipActive: { borderColor: c.selection.indicator, backgroundColor: c.selection.bg, borderWidth: 2 }, chipText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 }, chipTextActive: { color: c.text.strong, fontFamily: fonts.extraBold }, helper: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17 }, privateCopy: { color: c.status.warning.fg, fontFamily: fonts.medium, fontSize: 12 },
  actions: { alignItems: 'center', gap: 8, paddingVertical: 5 }, primary: { width: '100%', minHeight: 54, borderRadius: 16,  flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8 }, primaryText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 13 }, discard: { minHeight: 44, paddingHorizontal: 14, flexDirection: 'row', alignItems: 'center', gap: 7 }, discardText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 },
  preview: { gap: 13 }, previewHero: { borderRadius: 22, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, padding: 20 }, previewIcon: { width: 44, height: 44, borderRadius: 14, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center', marginBottom: 15 }, previewType: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1 }, previewTitle: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 26, lineHeight: 33, letterSpacing: -0.7, marginTop: 5 }, previewMeta: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, marginTop: 13, textTransform: 'uppercase' }, previewBlocks: { gap: 12 }, previewBlock: { gap: 8 }, empty: { alignItems: 'center', paddingVertical: 50 }, emptyTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15 }, emptyCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 18, textAlign: 'center', marginTop: 5 },
}));
