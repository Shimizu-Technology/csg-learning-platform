import { githubIssueUrl, openExternalPage } from '@/lib/external-links';
import { haptic } from '@/lib/haptics';
import { themedAlert as Alert } from '@/lib/alerts';
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { Button } from '@/components/ui/button';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { BadgeCheck, Check, ChevronDown, ChevronUp, Circle, Clock3, Code2, ExternalLink, FileText, Film, GitBranch, Lightbulb, Lock, Play, RotateCcw, Save, Send } from 'lucide-react-native';
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { ActivityIndicator, InputAccessoryView, Keyboard, Platform, StyleSheet, Text, TextInput, View } from 'react-native';

import { fontScaleLimits, fonts, monoFont } from '@/constants/csg-theme';
import { useKeepInputProps } from '@/hooks/use-keep-input-above-keyboard';
import { formatCourseDateTime } from '@/lib/course-time';
import { humanize, gradeLabel } from '@/lib/display-labels';
import { openAuthenticatedWebLesson } from '@/lib/external-links';
import { webLessonUrl } from '@/lib/hafa-starter-links';
import { blockReviewMode, lessonReviewPromise } from '@/lib/review-copy';
import { isEmptyVideoStep, isExerciseBlock, isSubmissionCheckpoint, submissionStatus } from '@/lib/learning-status';
import { buildSubmissionInput, canSubmitWork, isNewSubmissionAttempt, isLearnerOverviewQuery, learningKeys, submissionState, submissionTypeFor } from '@/lib/learning';
import { ApiError } from '@/lib/api';
import { analyticsAgeBucket, captureProductEvent } from '@/lib/analytics';
import { clearSubmissionDraft, loadSubmissionDraft, saveSubmissionDraft, submissionDraftMatches, submissionDraftFields, type SubmissionDraftFields, type SubmissionDraft } from '@/lib/submission-storage';
import type { LessonContentBlock, LessonDetail, SessionUser, Submission, SubmissionBrief, SubmissionInput, VideoProgressInput } from '@/lib/types';
import { useCsgAuth } from '@/providers/auth-provider';
import { useCohort } from '@/providers/cohort-provider';
import { useSession } from '@/providers/session-provider';
import { AuthoredContent, type StarterLinkContext } from './authored-content';
import { StatusBadge } from './learning-ui';
import { LessonMarkdown } from './lesson-markdown';
import { MessageCodeBlock } from './message-code-block';
import { InAppMediaPlayer, type InAppMediaPlayerHandle } from './in-app-media-player';
import { NativeVideoPlayer, type NativeVideoPlayerHandle } from './native-video-player';
import { VideoSegmentControls } from './video-segment-controls';
import { resolveMediaSource } from '@/lib/media-source';
import { SectionCoverage, type PlaybackSample } from '@/lib/section-watch';
import { activeVideoSegmentAt, normalizeVideoSegments, segmentPlaybackStart, videoSegmentKey, type VideoSegment } from '@/lib/video-segments';
import { videoVersions } from '@/lib/video-versions';

interface LessonContentBlockProps {
  block: LessonContentBlock;
  lesson: LessonDetail;
  lessonWritesPaused?: boolean;
  /** The lesson was fetched from the server since the screen opened; a saved copy can't allow the hint helper. */
  lessonFromServer?: boolean;
  lessonLevelCompletion?: boolean;
  hideProgress?: boolean;
}

interface PendingSubmissionDraft {
  userId: number;
  contentBlockId: number;
  cohortId?: number | null;
  fields: SubmissionDraftFields;
  baseSubmissionId: number | null;
  baseSubmissionUpdatedAt: string | null;
  changed: boolean;
}

export function LessonContentBlockCard({ block, lesson, lessonWritesPaused = false, lessonFromServer = false, lessonLevelCompletion = false, hideProgress = false }: LessonContentBlockProps) {
  const styles = useStyles();
  const { colors: c } = useTheme();
  const auth = useCsgAuth();
  const { api, user } = useSession();
  const studentMode = !user?.is_staff;
  const cohort = useCohort();
  const writesPaused = studentMode && (lessonWritesPaused || cohort.stale || cohort.loading || Boolean(cohort.error));
  const pauseMessage = lessonWritesPaused || cohort.stale ? 'Offline — reconnect to submit' : cohort.loading ? 'Checking course access — changes paused' : 'Course access could not be verified — refresh to submit';
  const queryClient = useQueryClient();
  const submissions = block.submissions || [];
  const { latest, passed, redo, editable } = submissionState(submissions);
  const submissionType = submissionTypeFor(block, lesson.requires_github);
  const isVideo = block.block_type === 'video' || block.block_type === 'recording';
  const videoSource = isVideo ? block.video_progress_sources?.default : undefined;
  const hasCore = Boolean(videoSource && normalizeVideoSegments(block.metadata).some((segment) => segment.required));
  const completed = block.progress?.status === 'completed';
  const [knowledgeCheckDraft, setKnowledgeCheckDraft] = useState<{ blockId: number; value: NonNullable<LessonContentBlock['knowledge_check']> } | null>(null);
  const knowledgeCheck = knowledgeCheckDraft?.blockId === block.id ? knowledgeCheckDraft.value : block.knowledge_check || null;
  const isExercise = isExerciseBlock(block);
  // Checkpoints with an explicit reviewed submission type (the Python pilot's
  // weekly checkpoints) are graded work, exactly like an exercise.
  const isCheckpointWork = isSubmissionCheckpoint({ ...block, knowledge_check: knowledgeCheck });
  const isWorkBlock = isExercise || isCheckpointWork;
  const usesTextSubmission = isWorkBlock && submissionType === 'text_submission';
  const usesRepoSubmission = isWorkBlock && submissionType.includes('repo_');
  const reviewMode = blockReviewMode(lesson, block.course_review_included);
  const unreviewed = reviewMode === 'unreviewed';
  const promise = lessonReviewPromise(lesson, block.course_review_included);
  const submittedPromise = lessonReviewPromise(lesson, block.course_review_included, true);
  const reviewedWork = isWorkBlock && submissionType !== 'manual_complete';
  const [selectedCheckOption, setSelectedCheckOption] = useState<number | null>(null);
  const pastCourse = reviewMode === 'legacy' ? 'Past course · review only' : 'Past course · read only';
  const refreshingCapabilities = studentMode && !lesson.capabilities;
  const readOnly = studentMode && (lesson.capabilities?.can_submit !== true || lesson.capabilities.read_only === true);
  const locked = readOnly || writesPaused || Boolean(lesson.submission_window?.submissions_closed && (isWorkBlock || (block.block_type === 'checkpoint' && !knowledgeCheck)));
  const showPromise = studentMode && reviewedWork && !locked && !editable && !passed && !!promise;
  const runner = block.submission_config?.runner as { enabled?: boolean; language?: string } | undefined;
  const [text, setText] = useState(latest?.text || '');
  const [repoUrl, setRepoUrl] = useState(latest?.repo_url || '');
  const [liveUrl, setLiveUrl] = useState(latest?.live_url || '');
  const [prUrl, setPrUrl] = useState(latest?.pr_url || '');
  const [branch, setBranch] = useState(latest?.branch || '');
  const [commitSha, setCommitSha] = useState(latest?.commit_sha || '');
  const [notes, setNotes] = useState(latest?.notes || '');
  const fields = useMemo(() => ({ text, repo_url: repoUrl, live_url: liveUrl, pr_url: prUrl, branch, commit_sha: commitSha, notes }), [text, repoUrl, liveUrl, prUrl, branch, commitSha, notes]);
  const baseFields = useMemo(() => submissionDraftFields(latest), [latest]);
  const restoreFields = useCallback((draft: Partial<SubmissionDraftFields>) => {
    const next = submissionDraftFields(draft);
    setText(next.text); setRepoUrl(next.repo_url); setLiveUrl(next.live_url); setPrUrl(next.pr_url);
    setBranch(next.branch); setCommitSha(next.commit_sha); setNotes(next.notes);
  }, []);
  const persistsDraft = usesTextSubmission || usesRepoSubmission;
  const [showDetails, setShowDetails] = useState(Boolean(latest?.pr_url || latest?.branch || latest?.commit_sha || latest?.notes));
  const [showSolution, setShowSolution] = useState(false);
  const [message, setMessage] = useState<{ body: string; success: boolean } | null>(null);
  const [draftNotice, setDraftNotice] = useState<string | null>(null);
  const [olderDraft, setOlderDraft] = useState<SubmissionDraft | null>(null);
  const [draftHydrated, setDraftHydrated] = useState(false);
  const draftTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const pendingDraftRef = useRef<PendingSubmissionDraft | null>(null);
  const studentEditedRef = useRef(false);
  const submittedFieldsRef = useRef<SubmissionDraftFields | null>(null);
  const trackedFeedbackRef = useRef<number | null>(null);
  const cohortId = studentMode ? lesson.cohort_id : null;
  const lessonQueryKey = useMemo(() => learningKeys.lesson(user?.id || 0, lesson.id, cohortId), [cohortId, lesson.id, user?.id]);

  const updateDemoBlock = useCallback((update: (current: LessonContentBlock) => LessonContentBlock) => {
    queryClient.setQueryData<{ lesson: LessonDetail }>(lessonQueryKey, (current) => current ? {
      lesson: { ...current.lesson, content_blocks: current.lesson.content_blocks.map((item) => item.id === block.id ? update(item) : item) },
    } : current);
  }, [block.id, lessonQueryKey, queryClient]);

  useEffect(() => {
    if (!studentMode || !persistsDraft || !user || readOnly) return;
    let canceled = false;
    void loadSubmissionDraft(user.id, block.id, cohortId).then((draft) => {
      if (canceled) return;
      if (draft && studentEditedRef.current) {
        setOlderDraft(draft);
        setDraftNotice('A device draft is available to restore.');
      } else if (draft && submissionDraftMatches(draft, latest?.id ?? null, latest?.updated_at ?? null) && JSON.stringify(submissionDraftFields(draft)) !== JSON.stringify(baseFields)) {
        restoreFields(draft);
        setShowDetails(Boolean(draft.pr_url || draft.branch || draft.commit_sha || draft.notes));
        setDraftNotice('Draft restored from this device. It has not been submitted.');
      } else if (draft && !submissionDraftMatches(draft, latest?.id ?? null, latest?.updated_at ?? null)) {
        setOlderDraft(draft);
        setDraftNotice('An older device draft is available to restore.');
      } else if (draft) {
        void clearSubmissionDraft(user.id, block.id, cohortId);
      }
    }).catch(() => {
      if (!canceled) setDraftNotice('Draft storage is temporarily unavailable. Keep this screen open.');
    }).finally(() => {
      if (!canceled) setDraftHydrated(true);
    });
    return () => { canceled = true; };
  }, [block.id, cohortId, latest?.id, latest?.updated_at, baseFields, restoreFields, readOnly, studentMode, persistsDraft, user]);

  useEffect(() => {
    if (!studentMode || !persistsDraft || !user || readOnly || !draftHydrated) return;
    if (draftTimerRef.current) clearTimeout(draftTimerRef.current);
    if (olderDraft && !studentEditedRef.current) return;
    const changed = JSON.stringify(fields) !== JSON.stringify(submittedFieldsRef.current ?? baseFields);
    const pending: PendingSubmissionDraft = { userId: user.id, contentBlockId: block.id, cohortId, fields, baseSubmissionId: latest?.id ?? null, baseSubmissionUpdatedAt: latest?.updated_at ?? null, changed };
    pendingDraftRef.current = pending;
    draftTimerRef.current = setTimeout(() => {
      void persistSubmissionDraft(pending).then(() => {
        if (pendingDraftRef.current !== pending) return;
        pendingDraftRef.current = null;
        setDraftNotice(changed ? 'Saved on this device · not submitted' : null);
      }).catch(() => setDraftNotice('Draft could not be saved. Keep this screen open.'));
    }, 300);
    return () => { if (draftTimerRef.current) clearTimeout(draftTimerRef.current); };
  }, [block.id, cohortId, draftHydrated, latest?.id, latest?.updated_at, baseFields, fields, olderDraft, readOnly, studentMode, persistsDraft, user]);

  useEffect(() => () => {
    if (draftTimerRef.current) clearTimeout(draftTimerRef.current);
    if (pendingDraftRef.current) void persistSubmissionDraft(pendingDraftRef.current).catch(() => undefined);
  }, []);

  useEffect(() => {
    if (!latest?.grade || trackedFeedbackRef.current === latest.id) return;
    trackedFeedbackRef.current = latest.id;
    captureProductEvent('feedback_viewed', {
      submission_id: latest.id,
      grade_state: latest.grade === 'R' ? 'redo' : 'passed',
      age_bucket: analyticsAgeBucket(latest.graded_at),
    });
  }, [latest?.grade, latest?.graded_at, latest?.id]);

  const refresh = async () => {
    if (!user) return;
    if (auth.demo) return;
    await Promise.all([
      queryClient.invalidateQueries({ queryKey: lessonQueryKey }),
      queryClient.invalidateQueries({ predicate: (query) => isLearnerOverviewQuery(query.queryKey, user.id) }),
    ]);
  };
  const progressMutation = useMutation({
    mutationFn: (status: string) => {
      if (writesPaused) return Promise.reject(new Error(pauseMessage));
      if (readOnly) return Promise.reject(new Error(pastCourse));
      return auth.demo ? Promise.resolve({ progress: { id: block.id, content_block_id: block.id, status, completed_at: status === 'completed' ? new Date().toISOString() : null } }) : (videoSource ? api.updateProgress(block.id, status, cohortId, videoSource) : api.updateProgress(block.id, status, cohortId));
    },
    onSuccess: (_result, status) => {
      if (status === 'completed') captureProductEvent('learning_step_completed', {
        module_id: lesson.module_id, lesson_id: lesson.id, content_block_id: block.id, block_type: block.block_type, source: 'manual',
      });
      if (auth.demo) updateDemoBlock((current) => ({ ...current, progress: { video_last_position: null, video_total_watched: null, ...current.progress, status, completed_at: status === 'completed' ? new Date().toISOString() : null } }));
      void refresh();
    },
    onError: (error) => Alert.alert('Could not update progress', (error as Error).message),
  });
  const knowledgeCheckMutation = useMutation({
    mutationFn: () => {
      if (writesPaused) throw new Error(pauseMessage);
      if (readOnly) throw new Error(pastCourse);
      if (!knowledgeCheck || selectedCheckOption === null) throw new Error('Choose an answer first.');
      return api.attemptKnowledgeCheck(knowledgeCheck.id, selectedCheckOption, cohortId);
    },
    onSuccess: async (result) => {
      setKnowledgeCheckDraft({ blockId: block.id, value: result.knowledge_check });
      if (result.knowledge_check.latest_attempt) captureProductEvent('knowledge_check_attempted', {
        knowledge_check_id: result.knowledge_check.id,
        content_block_id: block.id,
        correct: result.knowledge_check.latest_attempt.correct,
        attempt: result.knowledge_check.attempt_count,
      });
      await refresh();
    },
    onError: (error) => Alert.alert('Could not check answer', (error as Error).message),
  });
  const submissionMutation = useMutation({
    mutationFn: async () => {
      if (writesPaused) throw new Error(pauseMessage);
      if (readOnly) throw new Error(pastCourse);
      const input = buildSubmissionInput(block.id, submissionType, { text, repoUrl, liveUrl, prUrl, branch, commitSha, notes });
      if (auth.demo) return { submission: demoSubmission(block, lesson, user, input, latest) };
      if (editable && latest) return api.updateSubmission(latest.id, withoutContentBlock(input), cohortId);
      return api.createSubmission(input, cohortId);
    },
    onSuccess: async (result) => {
      if (draftTimerRef.current) clearTimeout(draftTimerRef.current);
      pendingDraftRef.current = null;
      submittedFieldsRef.current = fields;
      studentEditedRef.current = false;
      if (user) await clearSubmissionDraft(user.id, block.id, cohortId).catch(() => undefined);
      setDraftNotice(null);
      setOlderDraft(null);
      const attempt = result.submission.num_submissions || (latest?.num_submissions || 0) + 1;
      const isNewAttempt = isNewSubmissionAttempt(editable);
      if (isNewAttempt) captureProductEvent('submission_created', { content_block_id: block.id, submission_type: submissionType, attempt });
      if (redo && latest) captureProductEvent('redo_submitted', { submission_id: result.submission.id, attempt, age_bucket: analyticsAgeBucket(latest.graded_at) });
      if (isNewAttempt) captureProductEvent('learning_step_completed', {
        module_id: lesson.module_id, lesson_id: lesson.id, content_block_id: block.id, block_type: block.block_type, source: 'submission',
      });
      haptic('success');
      const confirmation = editable ? 'Updated.' : redo ? 'Resubmitted.' : 'Submitted.';
      const body = reviewMode === 'legacy'
        ? editable ? 'Submission updated · waiting for review.' : redo ? 'Redo submitted · waiting for review.' : 'Submitted · your instructor will review it.'
        : [confirmation, submittedPromise].filter(Boolean).join(' ');
      setMessage({ body, success: true });
      if (auth.demo) updateDemoBlock((current) => ({ ...current, progress: { video_last_position: null, video_total_watched: null, status: 'completed', completed_at: result.submission.created_at }, submissions: [result.submission] }));
      await refresh();
    },
    onError: async (error) => {
      if (user && persistsDraft) {
        try {
          await saveSubmissionDraft(user.id, block.id, fields, latest?.id ?? null, latest?.updated_at ?? null, cohortId);
          setDraftNotice('Saved on this device · not submitted');
        } catch {
          setDraftNotice('Draft could not be saved. Keep this screen open.');
        }
      }
      haptic('error');
      setMessage({ body: `Not submitted. ${(error as Error).message}`, success: false });
    },
  });
  const handoffMutation = useMutation({
    mutationFn: () => openAuthenticatedWebLesson(api, lesson.id, lesson.cohort_id, block.id),
    onError: (error) => Alert.alert('Could not open the code runner', (error as Error).message),
  });
  const canSubmit = useMemo(() => {
    if (locked || passed || submissionMutation.isPending) return false;
    return canSubmitWork(submissionType, { text, repoUrl, liveUrl });
  }, [liveUrl, locked, passed, repoUrl, submissionMutation.isPending, submissionType, text]);
  const submitLabel = editable ? 'Update submission' : redo ? 'Submit redo' : 'Submit work';
  // iOS keeps Submit and Hide keyboard above the keyboard; the form’s own Submit can sit behind it.
  // React Native attaches an accessory to only one input per ID, so every field gets its own.
  const keyboardBarFor = (field: SubmissionField) => Platform.OS === 'ios' ? `submission-keyboard-${block.id}-${field}` : undefined;
  const keyboardFields: SubmissionField[] = usesTextSubmission ? ['text'] : ['repo_url', ...(submissionType === 'repo_and_live_url_submission' ? ['live_url' as const] : []), ...(showDetails ? ['pr_url', 'branch', 'commit_sha', 'notes'] as const : [])];

  const icon = isVideo ? Play : isExercise ? Code2 : block.block_type === 'checkpoint' ? BadgeCheck : FileText;
  const Icon = icon;
  const blockTitle = block.title?.trim() || '';
  // The lesson hero already shows the lesson title; a block named the same only repeats it.
  const showBlockTitle = Boolean(blockTitle) && blockTitle !== lesson.title.trim();
  // Hafa Code shows Get a hint only with the flag; availability is the server's call, never the app's.
  const helperAvailable = studentMode && lessonFromServer && !writesPaused && block.study_helper_panel === 'available';
  const starterLinks = useMemo<StarterLinkContext>(() => ({
    lessonReturn: { url: webLessonUrl(lesson.id, lesson.cohort_id, block.id), label: lesson.title, helper: helperAvailable },
    hint: studentMode && usesTextSubmission && !locked && !passed ? 'submit' : 'practice',
  }), [block.id, helperAvailable, lesson.cohort_id, lesson.id, lesson.title, locked, passed, studentMode, usesTextSubmission]);
  const showMarkComplete = !lessonLevelCompletion && studentMode && !readOnly && !knowledgeCheck && !reviewedWork && !(isVideo && block.has_s3_video) && !hasCore;
  const markCompleteCopy = isExercise ? 'This practice does not need a submission. Mark it complete when you finish.' : null;

  // An imported video step with no video yet has nothing for a learner to do.
  if (studentMode && isEmptyVideoStep(block)) return null;

  return <View style={styles.card} testID={`lesson-block-${block.id}`}>
    <View style={styles.header}><View style={styles.icon}><Icon color={c.text.body} size={19} /></View><View style={styles.flex}><Text style={styles.kicker}>{blockKicker(block.block_type, isCheckpointWork && (reviewMode === 'legacy' || showPromise))}</Text>{(showBlockTitle || !blockTitle) && <Text style={styles.title}>{blockTitle || blockLabel(block.block_type)}</Text>}</View>{!hideProgress && studentMode && completed && (!reviewedWork || (submissionType === 'prework_github_sync' && !latest)) && <StatusBadge status="done" short />}</View>
    {!hideProgress && latest && <SubmissionStatus submission={latest} unreviewed={unreviewed} promise={submittedPromise} readOnly={reviewMode === 'legacy' ? readOnly : locked} canResubmit={reviewedWork && submissionType !== 'prework_github_sync'} submissionType={submissionType} filename={block.filename} />}
    {block.body && <View style={styles.body}><AuthoredContent body={block.body} starterLinks={starterLinks} /></View>}
    {!studentMode && block.solution && <View style={styles.solution}><Pressable accessibilityRole="button" accessibilityState={{ expanded: showSolution }} onPress={() => setShowSolution((value) => !value)} style={styles.solutionButton}><Text style={styles.solutionButtonText}>Instructor solution</Text>{showSolution ? <ChevronUp color={c.text.body} size={18} /> : <ChevronDown color={c.text.body} size={18} />}</Pressable>{showSolution && <View style={styles.solutionBody}><LessonMarkdown body={block.solution} /></View>}</View>}
    {knowledgeCheck && <View accessibilityLabel="Quick retrieval check" style={styles.checkCard}>
      <View style={styles.checkKicker}><Lightbulb color={c.text.body} size={16} /><Text style={styles.checkKickerText}>QUICK RECALL</Text>{knowledgeCheck.objective_code && <Text style={styles.objectiveCode}>{knowledgeCheck.objective_code}</Text>}</View>
      <Text style={styles.checkPrompt}>{knowledgeCheck.prompt}</Text>
      <View style={styles.checkOptions}>{knowledgeCheck.options.map((option, index) => {
        const result = knowledgeCheck.latest_attempt;
        const answerIndex = result?.correct_option ?? (!studentMode ? knowledgeCheck.correct_option : undefined);
        const correctAnswer = index === answerIndex;
        const incorrectChoice = Boolean(result && !result.correct && index === result.selected_option);
        const selected = selectedCheckOption === index;
        const disabled = !studentMode || readOnly || writesPaused || Boolean(result?.correct);
        return <Pressable key={`${index}:${option}`} accessibilityRole="radio" accessibilityState={{ checked: selected || Boolean(result?.correct && correctAnswer), disabled }} disabled={disabled} onPress={() => setSelectedCheckOption(index)} style={[styles.checkOption, selected && styles.checkOptionSelected, correctAnswer && styles.checkOptionCorrect, incorrectChoice && styles.checkOptionIncorrect]}><Text style={styles.checkOptionLetter}>{String.fromCharCode(65 + index)}</Text><Text style={styles.checkOptionText}>{option}</Text></Pressable>;
      })}</View>
      {!studentMode && knowledgeCheck.correct_option !== undefined && <View style={[styles.checkResult, styles.checkResultCorrect]}><Text style={[styles.checkResultTitle, { color: c.status.success.fg }]}>Answer key</Text><Text style={styles.checkExplanation}>{knowledgeCheck.explanation}</Text></View>}
      {studentMode && knowledgeCheck.latest_attempt && <View accessibilityLiveRegion="polite" style={[styles.checkResult, knowledgeCheck.latest_attempt.correct ? styles.checkResultCorrect : styles.checkResultRetry]}><Text style={[styles.checkResultTitle, { color: knowledgeCheck.latest_attempt.correct ? c.status.success.fg : c.status.warning.fg }]}>{knowledgeCheck.latest_attempt.correct ? 'Correct — check complete' : 'Not yet — review and retry'}</Text><Text style={styles.checkExplanation}>{knowledgeCheck.latest_attempt.explanation}</Text></View>}
      {studentMode && !readOnly && !knowledgeCheck.latest_attempt?.correct && <Pressable accessibilityRole="button" disabled={writesPaused || selectedCheckOption === null || knowledgeCheckMutation.isPending} onPress={() => knowledgeCheckMutation.mutate()} style={[styles.checkButton, (writesPaused || selectedCheckOption === null || knowledgeCheckMutation.isPending) && styles.buttonDisabled]}>{knowledgeCheckMutation.isPending ? <ActivityIndicator color={c.text.strong} /> : <Text style={styles.checkButtonText}>{knowledgeCheck.latest_attempt ? 'Try this answer' : 'Check answer'}</Text>}</Pressable>}
      {knowledgeCheck.attempt_count > 0 && <Text style={styles.checkAttempts}>{knowledgeCheck.attempt_count} {knowledgeCheck.attempt_count === 1 ? 'attempt' : 'attempts'} recorded</Text>}
    </View>}
    {block.filename && <View style={styles.file}><Code2 color={c.text.body} size={15} /><Text style={styles.fileText}>{block.filename}</Text></View>}
    {isVideo && <LessonVideo key={JSON.stringify([user?.id, cohortId, block.id, videoSource ?? block.video_url])} block={block} lesson={lesson} writesPaused={writesPaused} />}
    {runner?.enabled && <Pressable accessibilityRole="button" accessibilityLabel="Open code runner on the web" accessibilityState={{ busy: handoffMutation.isPending, disabled: handoffMutation.isPending }} disabled={handoffMutation.isPending} onPress={() => handoffMutation.mutate()} style={[styles.outlineButton, handoffMutation.isPending && styles.buttonDisabled]}>{handoffMutation.isPending ? <ActivityIndicator color={c.text.body} /> : <Code2 color={c.text.body} size={17} />}<Text style={styles.outlineText}>{handoffMutation.isPending ? 'Opening secure runner…' : `Open ${runner.language || 'code'} runner`}</Text><ExternalLink color={c.text.body} size={15} /></Pressable>}

    {writesPaused && <Text accessibilityRole="alert" style={styles.lockedCopy}>{pauseMessage}</Text>}
    {refreshingCapabilities && <Text accessibilityLiveRegion="polite" style={styles.lockedCopy}>Refreshing…</Text>}
    {locked && !writesPaused && !refreshingCapabilities && <View style={styles.locked}><Lock color={c.status.warning.fg} size={17} /><View style={styles.flex}><Text style={styles.lockedTitle}>{readOnly ? pastCourse : 'Submissions are closed'}</Text><Text style={styles.lockedCopy}>You can review this lesson and existing feedback.</Text></View></View>}
    {showPromise && <Text style={styles.statusCopy}>{promise}</Text>}
    {studentMode && isExercise && submissionType === 'prework_github_sync' && <View style={styles.sync}><GitBranch color={c.text.body} size={18} /><View style={styles.flex}><Text style={styles.syncTitle}>{reviewMode === 'legacy' ? 'Reviewed through GitHub' : 'Submit via GitHub'}</Text><Text style={styles.syncCopy}>{lesson.repository_name ? `Your work syncs from ${lesson.repository_name}.` : 'Your linked class repository is the source of truth.'}</Text></View></View>}
    {studentMode && !readOnly && (usesTextSubmission || usesRepoSubmission) && !passed && <View style={styles.form}>
      {usesTextSubmission ? <CodeField inputAccessoryViewID={keyboardBarFor('text')} editable={!locked && !submissionMutation.isPending} label={editable ? 'Update your response' : redo ? 'Submit your redo' : 'Your response'} hint="Paste your code and your answers. Line breaks and spaces are kept exactly." value={text} onChangeText={(value) => { studentEditedRef.current = true; setText(value); setDraftNotice('Saving draft on this device…'); setMessage(null); }} placeholder="Paste your code here…" /> : <>
        <Field inputAccessoryViewID={keyboardBarFor('repo_url')} editable={!locked && !submissionMutation.isPending} label="Repository URL" value={repoUrl} onChangeText={(value) => { studentEditedRef.current = true; setRepoUrl(value); setMessage(null); }} placeholder="https://github.com/…" keyboardType="url" />
        {submissionType === 'repo_and_live_url_submission' && <Field inputAccessoryViewID={keyboardBarFor('live_url')} editable={!locked && !submissionMutation.isPending} label="Live site URL" value={liveUrl} onChangeText={(value) => { studentEditedRef.current = true; setLiveUrl(value); setMessage(null); }} placeholder="https://…" keyboardType="url" />}
        <Button accessibilityRole="button" onPress={() => setShowDetails((value) => !value)} style={styles.detailsButton} variant="secondary" label={showDetails ? 'Hide optional details' : 'Add PR, branch, commit, or notes'} textStyle={styles.detailsText} />
        {showDetails && <><Field inputAccessoryViewID={keyboardBarFor('pr_url')} editable={!locked && !submissionMutation.isPending} label="Pull request URL" value={prUrl} onChangeText={(value) => { studentEditedRef.current = true; setPrUrl(value); }} placeholder="https://github.com/…/pull/…" keyboardType="url" /><Field inputAccessoryViewID={keyboardBarFor('branch')} editable={!locked && !submissionMutation.isPending} label="Branch" value={branch} onChangeText={(value) => { studentEditedRef.current = true; setBranch(value); }} placeholder="feature/my-work" /><Field inputAccessoryViewID={keyboardBarFor('commit_sha')} editable={!locked && !submissionMutation.isPending} label="Commit" value={commitSha} onChangeText={(value) => { studentEditedRef.current = true; setCommitSha(value); }} placeholder="Commit SHA" /><Field inputAccessoryViewID={keyboardBarFor('notes')} editable={!locked && !submissionMutation.isPending} label="Notes" value={notes} onChangeText={(value) => { studentEditedRef.current = true; setNotes(value); }} multiline placeholder={unreviewed ? 'Optional notes about your submission.' : 'Anything your instructor should know…'} /></>}
      </>}
      {olderDraft && <Pressable accessibilityRole="button" disabled={submissionMutation.isPending} onPress={() => { studentEditedRef.current = true; restoreFields(olderDraft); setShowDetails(Boolean(olderDraft.pr_url || olderDraft.branch || olderDraft.commit_sha || olderDraft.notes)); setOlderDraft(null); setDraftNotice('Older draft restored · not submitted'); }} style={styles.restoreDraft}><RotateCcw color={c.text.body} size={15} /><Text style={styles.restoreDraftText}>Restore older device draft</Text></Pressable>}
      {(olderDraft || Object.values(fields).some(Boolean)) && <Button variant="secondary" label="Discard device draft" accessibilityLabel="Discard device draft" disabled={submissionMutation.isPending} onPress={() => {
        if (draftTimerRef.current) clearTimeout(draftTimerRef.current);
        pendingDraftRef.current = null;
        studentEditedRef.current = false; restoreFields(baseFields); setOlderDraft(null); setDraftNotice(null); setMessage(null);
        if (user) void clearSubmissionDraft(user.id, block.id, cohortId).catch(() => setDraftNotice('Draft could not be discarded. Try again.'));
      }} />}
      {draftNotice && <View accessibilityLiveRegion="polite" style={styles.draftNotice}><Save color={c.text.muted} size={14} /><Text style={styles.draftNoticeText}>{draftNotice}</Text></View>}
      {message && <Text accessibilityLiveRegion="polite" style={[styles.message, message.success && styles.messageSuccess]}>{message.body}</Text>}
      <Button variant="primary" accessibilityRole="button" accessibilityLabel={submitLabel} disabled={!canSubmit} onPress={() => submissionMutation.mutate()} style={[styles.primaryButton, !canSubmit && styles.buttonDisabled]}>{submissionMutation.isPending ? <ActivityIndicator color={c.text.strong} /> : <><Send color={c.text.strong} size={17} /><Text style={styles.primaryText}>{submitLabel}</Text></>}</Button>
      {Platform.OS === 'ios' && keyboardFields.map((field) => <InputAccessoryView key={field} nativeID={keyboardBarFor(field)} backgroundColor={c.surface.raised}><View style={styles.keyboardBar}><Button variant="quiet" accessibilityLabel="Hide keyboard" onPress={() => Keyboard.dismiss()} style={styles.keyboardBarButton} textStyle={styles.keyboardBarText}><Text numberOfLines={1} maxFontSizeMultiplier={fontScaleLimits.utility}>Hide keyboard</Text></Button><Button variant="primary" accessibilityLabel={`${submitLabel}, above keyboard`} disabled={!canSubmit} onPress={() => { Keyboard.dismiss(); submissionMutation.mutate(); }} style={[styles.keyboardBarButton, !canSubmit && styles.buttonDisabled]}><Send color={c.text.onAction} size={15} /><Text numberOfLines={1} maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.keyboardBarText}>{editable ? 'Update' : 'Submit'}</Text></Button></View></InputAccessoryView>)}
    </View>}
    {(reviewedWork || submissions.some((submission) => submission.grade)) && <SubmissionHistory unreviewed={unreviewed} hideProgress={hideProgress} submissions={submissions} latestId={latest?.id ?? null} showLatest={!(studentMode && editable && !locked)} />}
    {showMarkComplete ? <>{markCompleteCopy && !completed && <Text style={styles.markCompleteCopy}>{markCompleteCopy}</Text>}<Button variant={completed ? "success" : "primary"} accessibilityRole="button" accessibilityLabel={completed ? 'Mark not done' : 'Mark complete'} disabled={locked || progressMutation.isPending} onPress={() => progressMutation.mutate(completed ? 'not_started' : 'completed')} style={[styles.completeButton, completed && styles.completeButtonDone, (locked || progressMutation.isPending) && styles.buttonDisabled]}>{progressMutation.isPending ? <ActivityIndicator color={c.text.strong} /> : <>{completed ? <Check color={c.status.success.fg} size={18} /> : <Circle color={c.text.body} size={18} />}<Text style={[styles.completeButtonText, completed && styles.completeButtonTextDone]}>{completed ? 'Done · tap to undo' : 'Mark complete'}</Text></>}</Button></> : null}
  </View>;
}

function LessonVideo({ block, lesson, writesPaused }: { block: LessonContentBlock; lesson: LessonDetail; writesPaused: boolean }) {
  const styles = useStyles();
  const versions = useMemo(() => (block.has_s3_video ? videoVersions(block.metadata) : []), [block.has_s3_video, block.metadata]);
  const [selectedVersionId, setSelectedVersionId] = useState<string | null>(() => versions[0]?.id ?? null);
  const activeVersionId = versions.some((version) => version.id === selectedVersionId) ? selectedVersionId : (versions[0]?.id ?? null);
  const versionSources = (block.video_progress_sources as { default?: string; versions?: Record<string, string> } | undefined)?.versions;
  const activeSource = (activeVersionId && versionSources?.[activeVersionId]) || block.video_progress_sources?.default;

  const versionSwitcher = versions.length > 1 ? (
    <View style={styles.versionRow} accessibilityRole="tablist" accessibilityLabel="Video versions">
      {versions.map((version) => {
        const active = version.id === activeVersionId;
        return (
          <Pressable
            key={version.id}
            accessibilityRole="tab"
            accessibilityState={{ selected: active }}
            accessibilityLabel={`Video version ${version.label}`}
            haptic="selection"
            onPress={() => setSelectedVersionId(version.id)}
            style={[styles.versionPill, active && styles.versionPillActive]}
          >
            <Text style={[styles.versionPillText, active && styles.versionPillTextActive]}>{version.label}</Text>
          </Pressable>
        );
      })}
    </View>
  ) : null;

  return (
    <LessonVideoPlayer
      key={`${block.id}:${activeVersionId ?? 'default'}:${activeSource ?? block.video_url ?? ''}`}
      block={block}
      lesson={lesson}
      writesPaused={writesPaused}
      source={activeSource}
      versionId={versions.length > 1 ? activeVersionId : null}
      header={versionSwitcher}
    />
  );
}

function LessonVideoPlayer({
  block,
  lesson,
  writesPaused,
  source,
  versionId,
  header,
}: {
  block: LessonContentBlock;
  lesson: LessonDetail;
  writesPaused: boolean;
  source: string | undefined;
  versionId: string | null;
  header: ReactNode;
}) {
  const styles = useStyles();
  const { colors: c } = useTheme();
  const { api, user } = useSession();
  const trackProgress = !writesPaused && !user?.is_staff && lesson.capabilities?.read_only !== true && lesson.capabilities?.can_submit === true;
  const trackProgressRef = useRef(trackProgress);
  useLayoutEffect(() => { trackProgressRef.current = trackProgress; }, [trackProgress]);
  const userId = user?.id ?? null;
  const cohortId = user?.is_staff ? null : lesson.cohort_id;
  const queryClient = useQueryClient();
  const trackedCompletionRef = useRef(block.progress?.status === 'completed');
  const savedVideoStateRef = useRef({ status: block.progress?.status || 'not_started', completed: block.progress?.status === 'completed' });
  const hostedPlayerRef = useRef<NativeVideoPlayerHandle>(null);
  const linkedPlayerRef = useRef<InAppMediaPlayerHandle>(null);
  const [selection, setSelection] = useState<{ segment: VideoSegment; source?: string } | null>(null);
  const [playingSegment, setPlayingSegment] = useState<{ segment: VideoSegment; source?: string } | null>(null);
  const selectedVideoSegment = selection && selection.source === source ? selection.segment : null;
  const activeVideoSegment = playingSegment && playingSegment.source === source ? playingSegment.segment : null;
  const resolvedLink = useMemo(() => (!block.has_s3_video && block.video_url ? resolveMediaSource(block.video_url) : null), [block.has_s3_video, block.video_url]);
  const isExternalVideo = !block.has_s3_video && Boolean(block.video_url) && (!resolvedLink || resolvedLink.type === 'external' || !resolvedLink.playbackUrl);
  const pendingRangesRef = useRef(new Set<string>());
  const lastOffered = useRef<string | null>(null);
  const lastProgressRef = useRef<VideoProgressInput | null>(null);
  const queueRef = useRef(Promise.resolve());
  const retryAt = useRef(0);
  const retryTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const stale = useRef(false);
  const mounted = useRef(false);
  const [saveNotice, setSaveNotice] = useState<'retry' | 'waiting' | 'stale' | null>(null);
  const [rejectedSection, setRejectedSection] = useState(false);
  useLayoutEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      clearTimeout(retryTimer.current);
    };
  }, []);
  const completedRanges = source ? block.progress?.completed_video_sections?.[source] ?? [] : [];
  const videoSegments = useMemo(() => normalizeVideoSegments(block.metadata), [block.metadata]);
  const [coverage] = useState(() => new SectionCoverage(videoSegments));
  useLayoutEffect(() => { coverage.updateSegments(videoSegments); }, [coverage, videoSegments]);
  const initialPosition = segmentPlaybackStart(videoSegments, block.progress?.video_last_position || 0);
  const fetchStream = useCallback(async () => {
    const response = versionId
      ? await api.contentVideoStream(block.id, undefined, cohortId, versionId)
      : await api.contentVideoStream(block.id, undefined, cohortId);
    if (source && response.video_source && response.video_source !== source) throw new Error('The recording changed. Reopen the lesson to load it.');
    return { stream_url: response.stream_url, expires_at: response.expires_at };
  }, [api, block.id, cohortId, source, versionId]);
  const saveProgress = useCallback(function save(progress: VideoProgressInput, retry = false) {
    if (!trackProgressRef.current || stale.current) return Promise.resolve();
    const previous = lastProgressRef.current;
    lastProgressRef.current = progress;
    const offered = [...pendingRangesRef.current];
    const offeredKey = JSON.stringify(offered);
    const changedRanges = lastOffered.current !== offeredKey && offered.length > 0;
    lastOffered.current = offeredKey;
    if (!retry && !changedRanges && previous?.last_position_seconds === progress.last_position_seconds &&
        previous?.total_watched_seconds === progress.total_watched_seconds && previous?.duration_seconds === progress.duration_seconds) {
      return queueRef.current;
    }
    const send = async () => {
      if (!trackProgressRef.current || stale.current || (retry && !mounted.current)) return;
      const pending = offered.filter((range) => pendingRangesRef.current.has(range));
      const ready = Date.now() >= retryAt.current;
      if (retry && !ready) {
        clearTimeout(retryTimer.current);
        retryTimer.current = setTimeout(() => {
          if (lastProgressRef.current) void save(lastProgressRef.current, true).catch(() => undefined);
        }, Math.max(1, retryAt.current - Date.now()));
        return;
      }
      const response = await api.updateContentVideoProgress(block.id, {
        ...progress,
        ...(source ? { video_source: source } : {}),
        ...(ready && pending.length ? { completed_section_ranges: pending } : {}),
      }, cohortId);
      const saved = response.video_progress;
      for (const range of (source && saved.completed_video_sections?.[source]) || []) pendingRangesRef.current.delete(range);
      for (const range of saved.section_rejected_ranges ?? []) pendingRangesRef.current.delete(range);
      if (ready) retryAt.current = saved.section_retry_after_seconds ? Date.now() + saved.section_retry_after_seconds * 1000 : 0;
      if (mounted.current) {
        if (saved.section_rejected_ranges?.length) setRejectedSection(true);
        if (pendingRangesRef.current.size && (!ready || saved.section_retry_after_seconds)) setSaveNotice('waiting');
        else if (pendingRangesRef.current.size && pending.length) setSaveNotice('retry');
        else setSaveNotice(null);
      }
      if (response.video_progress.completed && !trackedCompletionRef.current) {
        trackedCompletionRef.current = true;
        captureProductEvent('learning_step_completed', {
          module_id: lesson.module_id, lesson_id: lesson.id, content_block_id: block.id, block_type: block.block_type, source: 'video',
        });
      }
      const previous = savedVideoStateRef.current;
      const next = { status: response.video_progress.status, completed: response.video_progress.completed };
      const transitioned = previous.status !== next.status || previous.completed !== next.completed;
      savedVideoStateRef.current = next;
      if (!userId) return;
      queryClient.setQueryData<{ lesson: LessonDetail }>(learningKeys.lesson(userId, lesson.id, cohortId), (current) => current ? {
        lesson: {
          ...current.lesson,
          content_blocks: current.lesson.content_blocks.map((candidate) => {
            const candidateVersions = (candidate.video_progress_sources as { default?: string; versions?: Record<string, string> } | undefined)?.versions;
            const matchesSource = !source
              ? candidate.video_url === block.video_url
              : candidate.video_progress_sources?.default === source || Object.values(candidateVersions ?? {}).includes(source);
            if (candidate.id !== block.id || !matchesSource) return candidate;
            const saved = response.video_progress;
            const completed = candidate.progress?.status === 'completed' || saved.completed;
            const sections = { ...candidate.progress?.completed_video_sections };
            for (const [asset, ranges] of Object.entries(saved.completed_video_sections ?? {})) {
              sections[asset] = [...new Set([...(sections[asset] ?? []), ...ranges])];
            }
            return { ...candidate, progress: {
              status: completed ? 'completed' : saved.status,
              completed_at: candidate.progress?.completed_at ?? (completed ? new Date().toISOString() : null),
              video_last_position: saved.last_position,
              video_total_watched: Math.max(candidate.progress?.video_total_watched ?? 0, saved.total_watched),
              completed_video_sections: sections,
            } };
          }),
        },
      } : current);
      if (transitioned) void queryClient.invalidateQueries({ predicate: (query) => isLearnerOverviewQuery(query.queryKey, userId) });
    };
    const delivery = queueRef.current.then(send).catch((error: unknown) => {
      stale.current = error instanceof ApiError && [403, 404, 409, 422].includes(error.status ?? 0);
      if (mounted.current) setSaveNotice(stale.current ? 'stale' : 'retry');
      throw error;
    });
    queueRef.current = delivery.catch(() => undefined);
    return delivery;
  }, [api, block.block_type, block.id, block.video_url, cohortId, lesson.id, lesson.module_id, queryClient, source, userId]);

  const retryProgress = () => {
    clearTimeout(retryTimer.current);
    if (lastProgressRef.current) void saveProgress(lastProgressRef.current, true).catch(() => undefined);
  };
  const onPlaybackSample = useCallback<PlaybackSample>((from, to, watched) => {
    if (!source || !trackProgressRef.current) return;
    for (const range of coverage.observe(from, to, watched)) pendingRangesRef.current.add(range);
  }, [coverage, source]);
  const onPlaybackStateChange = useCallback(({ currentTime, playing }: { currentTime: number; playing: boolean }) => {
    const matched = playing ? activeVideoSegmentAt(videoSegments, currentTime) : null;
    setPlayingSegment((current) => {
      const currentKey = current && current.source === source ? videoSegmentKey(current.segment) : null;
      const nextKey = matched ? videoSegmentKey(matched) : null;
      if (currentKey === nextKey) return current;
      return matched ? { segment: matched, source } : null;
    });
  }, [source, videoSegments]);
  const seekToSegment = (segment: VideoSegment) => {
    if (isExternalVideo) return;
    setSelection({ segment, source });
    hostedPlayerRef.current?.seekTo(segment.start_seconds, true, segment.end_seconds);
    linkedPlayerRef.current?.seekTo(segment.start_seconds, true, segment.end_seconds);
  };
  const finishSegment = () => {
    setSelection(null);
    setPlayingSegment(null);
  };

  if (block.metadata?.staged_video_upload) return <View style={styles.stagedVideo}><Film color={c.text.body} size={18} /><View style={styles.flex}><Text style={styles.stagedVideoTitle}>Hosted video ready to save</Text><Text style={styles.stagedVideoCopy}>Playback becomes available as soon as this lesson draft is saved.</Text></View></View>;
  const sectionControls = <>
    <VideoSegmentControls segments={videoSegments} activeSegment={activeVideoSegment} completedRanges={completedRanges} onSelect={seekToSegment} interactive={!isExternalVideo} />
    {rejectedSection && <Text accessibilityLiveRegion="polite" style={styles.draftNoticeText}>A section could not be confirmed. Reopen the lesson to check its timestamps.</Text>}
    {saveNotice && <View style={styles.draftNotice}>
      <Text accessibilityLiveRegion="polite" style={styles.draftNoticeText}>{{
        retry: 'Recording progress could not be saved.',
        waiting: 'Your watch time is still syncing.',
        stale: 'The recording or class access changed. Reopen the lesson before saving.',
      }[saveNotice]}</Text>
      {(saveNotice === 'retry' || saveNotice === 'waiting') && <Button variant="secondary" onPress={retryProgress}><Text style={styles.outlineText}>Retry saving progress</Text></Button>}
    </View>}
  </>;
  const tracking = {
    userId: user?.id, initialPosition, initialTotalWatched: block.progress?.video_total_watched || 0, saveProgress,
    stopAtSeconds: selectedVideoSegment?.end_seconds ?? null, onStopAtReached: finishSegment, onPlaybackSample, onPlaybackStateChange,
    title: block.title || lesson.title, trackProgress, completionSaved: block.progress?.status === 'completed',
  };
  if (block.has_s3_video) return <View style={styles.nativeVideo}>{header}<NativeVideoPlayer key={source ?? versionId ?? block.id} ref={hostedPlayerRef} fetchStream={fetchStream} {...tracking} />{sectionControls}</View>;
  if (!block.video_url) return user?.is_staff ? <View style={styles.stagedVideo}><Film color={c.text.muted} size={18} /><View style={styles.flex}><Text style={styles.stagedVideoTitle}>No video source attached</Text><Text style={styles.stagedVideoCopy}>Add a link or hosted file in the editor.</Text></View></View> : null;
  return <View style={styles.nativeVideo}><InAppMediaPlayer key={source ?? block.video_url} ref={linkedPlayerRef} url={block.video_url} kind={block.block_type === 'recording' ? 'recording' : 'video'} {...tracking} />{sectionControls}</View>;

}

/** The latest review: one card with the status and the instructor's formatted feedback. */
function SubmissionStatus({ submission, promise, unreviewed, readOnly, canResubmit, submissionType, filename }: { submission: SubmissionBrief; promise: string; unreviewed: boolean; readOnly: boolean; canResubmit: boolean; submissionType: string; filename?: string | null }) {
  const styles = useStyles();
  const { colors: c, statusTones } = useTheme();
  const status = submissionStatus(submission, unreviewed);
  if (status === 'submitted' || status === 'awaiting_review') {
    const canUpdate = !readOnly && canResubmit;
    const heading = unreviewed ? 'Submitted.' : promise ? 'Waiting for review.' : 'Submitted · waiting for review';
    const body = unreviewed
      ? canUpdate ? 'You can still update this submission.' : ''
      : promise
        ? promise + (canUpdate ? ' You can still update this submission before they review it.' : '')
        : canUpdate ? 'Your instructor will reply here. You can still revise and resubmit before they review it.' : 'Your submitted work remains available for review.';
    return <View accessibilityRole="summary" style={[styles.status, unreviewed ? styles.statusPassed : styles.statusPending]} testID="submission-status">
      {unreviewed ? <Check color={statusTones.success.text} size={18} /> : <Clock3 color={statusTones.pending.text} size={18} />}
      <View style={styles.flex}>
        <Text style={styles.statusTitle}>{heading}</Text>
        {!!body && <Text style={styles.statusCopy}>{body}</Text>}
        <Text style={styles.statusMeta}>Attempt {submission.num_submissions || 1} · {formatCourseDateTime(submission.created_at, { fallback: submission.created_at })}</Text>
      </View>
    </View>;
  }
  const redo = status === 'redo';
  return <View accessibilityRole="summary" style={[styles.status, redo ? styles.statusRedo : styles.statusPassed]} testID="submission-status">{redo ? <RotateCcw color={c.status.warning.fg} size={18} /> : <BadgeCheck color={c.status.success.fg} size={18} />}<View style={styles.flex}><Text style={styles.statusTitle}>{redo ? !canResubmit ? submissionType === 'prework_github_sync' ? `Redo requested. Fix ${filename || 'your file'}, then commit and push again. Your new attempt appears here within an hour.` : 'Redo requested. Read the feedback from your instructor.' : readOnly ? 'Redo requested — review your feedback below.' : 'Redo requested — read the feedback, then resubmit below.' : `Reviewed by your instructor${submission.grade ? ` · ${gradeLabel(submission.grade)}` : ''}`}</Text>{redo && githubIssueUrl(submission.github_issue_url) && <Button variant="secondary" label="View GitHub issue" onPress={() => void openExternalPage(githubIssueUrl(submission.github_issue_url)).catch(() => Alert.alert('Could not open GitHub issue'))} />}{submission.feedback ? <View style={styles.feedbackBody} testID="submission-feedback"><AuthoredContent body={submission.feedback} compact written /></View> : redo ? <Text style={styles.statusCopy}>Review the instructions and try again. Message your instructor if you are not sure what to change.</Text> : null}<Text style={styles.statusMeta}>Attempt {submission.num_submissions || 1} · {formatCourseDateTime(submission.graded_at || submission.created_at, { fallback: submission.created_at })}</Text></View></View>;
}

/** Every attempt the learner sent, newest first, with its exact text. Earlier attempts stay folded. */
function SubmissionHistory({ submissions, latestId, showLatest, hideProgress, unreviewed }: { unreviewed: boolean; hideProgress: boolean; submissions: SubmissionBrief[]; latestId: number | null; showLatest: boolean }) {
  const styles = useStyles();
  const [showEarlier, setShowEarlier] = useState(false);
  const ordered = useMemo(() => [...submissions].sort((a, b) => (Date.parse(b.created_at) || 0) - (Date.parse(a.created_at) || 0) || b.id - a.id), [submissions]);
  // While the latest attempt is still editable, the response box above already shows its text.
  const earlier = ordered.filter((item) => item.id !== latestId);
  const latestItems = showLatest ? ordered.filter((item) => item.id === latestId).slice(0, 1) : [];
  if (!latestItems.length && !earlier.length) return null;
  const visible = showEarlier ? [...latestItems, ...earlier] : latestItems;
  return <View style={styles.history} testID="submission-history">
    {(latestItems.length > 0 || showEarlier) && <Text style={styles.historyTitle}>{ordered.length === 1 ? 'Your submission' : `Your submissions (${ordered.length})`}</Text>}
    {visible.map((item) => {
      const status = submissionStatus(item, unreviewed);
      return <View key={item.id} style={styles.historyItem}>
        <View style={styles.historyMeta}><Text style={styles.historyMetaText}>Attempt {item.num_submissions || 1} · {formatCourseDateTime(item.created_at, { fallback: item.created_at })}</Text>{!hideProgress && status && <StatusBadge status={status} short />}</View>
        {item.text ? <MessageCodeBlock code={item.text} language="Submitted" surface="lesson" testID="submitted-text" /> : null}
        {[item.repo_url, item.live_url, item.pr_url].filter(Boolean).map((url) => <Text key={url} selectable style={styles.historyLink}>{url}</Text>)}
        {item.id !== latestId && item.feedback ? <View style={styles.feedbackBody}><Text style={styles.historyFeedbackLabel}>Feedback</Text><AuthoredContent body={item.feedback} compact written /></View> : null}
      </View>;
    })}
    {earlier.length > 0 && <Button accessibilityRole="button" accessibilityState={{ expanded: showEarlier }} onPress={() => setShowEarlier((value) => !value)} style={styles.detailsButton} variant="secondary" label={showEarlier ? 'Hide earlier attempts' : `Show earlier attempts (${earlier.length})`} textStyle={styles.detailsText} />}
  </View>;
}

/**
 * The submission box is for code: no autocorrect, capitals, spell check, or
 * smart punctuation (which would turn quotes into “curly” ones Python rejects),
 * monospace at 16pt so iOS does not zoom and indentation lines up.
 */
export const CODE_INPUT_PROPS = {
  autoCapitalize: 'none',
  autoCorrect: false,
  spellCheck: false,
  autoComplete: 'off',
  smartInsertDelete: false,
  textContentType: 'none',
  keyboardType: Platform.OS === 'ios' ? 'ascii-capable' : 'visible-password',
  dataDetectorTypes: 'none',
} as const;

function CodeField(props: { inputAccessoryViewID?: string; editable?: boolean; label: string; hint: string; value: string; onChangeText: (value: string) => void; placeholder: string }) {
  const styles = useStyles();
  const { colors: c, scheme } = useTheme();
  return <View style={styles.field}><Text style={styles.label}>{props.label}</Text><Text style={styles.fieldHint}>{props.hint}</Text><TextInput keyboardAppearance={scheme} accessibilityLabel={props.label} accessibilityHint={props.hint} testID="submission-code-input" inputAccessoryViewID={props.inputAccessoryViewID} editable={props.editable} value={props.value} onChangeText={props.onChangeText} placeholder={props.placeholder} placeholderTextColor={c.text.body} multiline scrollEnabled={false} {...CODE_INPUT_PROPS} style={[styles.input, styles.inputMultiline, styles.codeInput]} /></View>;
}

function Field(props: { inputAccessoryViewID?: string; editable?: boolean; label: string; value: string; onChangeText: (value: string) => void; placeholder: string; multiline?: boolean; keyboardType?: 'default' | 'url' }) {
  const styles = useStyles();
  const { colors: c, scheme } = useTheme();
  const keepInput = useKeepInputProps();
  return <View style={styles.field}><Text style={styles.label}>{props.label}</Text><TextInput {...keepInput} keyboardAppearance={scheme} accessibilityLabel={props.label} inputAccessoryViewID={props.inputAccessoryViewID} editable={props.editable} value={props.value} onChangeText={props.onChangeText} placeholder={props.placeholder} placeholderTextColor={c.text.body} multiline={props.multiline} keyboardType={props.keyboardType} autoCapitalize={props.keyboardType === 'url' ? 'none' : 'sentences'} autoCorrect={props.keyboardType !== 'url'} style={[styles.input, props.multiline && styles.inputMultiline]} /></View>;
}

type SubmissionField = 'text' | 'repo_url' | 'live_url' | 'pr_url' | 'branch' | 'commit_sha' | 'notes';

function withoutContentBlock(input: SubmissionInput): Omit<SubmissionInput, 'content_block_id'> { const { content_block_id: _ignored, ...rest } = input; return rest; }
function demoSubmission(block: LessonContentBlock, lesson: LessonDetail, user: SessionUser | null, input: SubmissionInput, latest: SubmissionBrief | null): Submission {
  const createdAt = new Date().toISOString();
  const pendingAttempt = latest && !latest.grade ? latest : null;
  return { enrollment_id: null, latest_submission_id: null, rubric: null, cohort_name: null, module_position: null, course_delivery: null, week_number: null,
    id: pendingAttempt?.id ?? Date.now(), content_block_id: block.id, user_id: user?.id || 0, user_name: user?.full_name || 'Demo student', submission_type: block.submission_type || lesson.submission_type || 'text_submission', text: input.text || null,
    grade: null, feedback: null, graded_by: null, graded_at: null, github_issue_url: null, github_code_url: null, repo_url: input.repo_url || null, pr_url: input.pr_url || null, live_url: input.live_url || null, branch: input.branch || null, commit_sha: input.commit_sha || null, notes: input.notes || null,
    num_submissions: pendingAttempt?.num_submissions ?? (latest?.num_submissions || 0) + 1, created_at: pendingAttempt?.created_at ?? createdAt, updated_at: createdAt, content_block_title: block.title || 'Lesson work', content_block_type: block.block_type,
    lesson_id: lesson.id, lesson_title: lesson.title, module_id: lesson.module_id, cohort_id: lesson.cohort_id || null, filename: block.filename, submission_config: block.submission_config, language_hint: typeof block.metadata.language === 'string' ? block.metadata.language : null,
  };
}
function persistSubmissionDraft(pending: PendingSubmissionDraft) { return pending.changed ? saveSubmissionDraft(pending.userId, pending.contentBlockId, pending.fields, pending.baseSubmissionId, pending.baseSubmissionUpdatedAt, pending.cohortId) : clearSubmissionDraft(pending.userId, pending.contentBlockId, pending.cohortId); }
function blockKicker(blockType: string, submissionCheckpoint: boolean) { return submissionCheckpoint ? 'CHECKPOINT · SUBMIT FOR REVIEW' : humanize(blockType).toUpperCase(); }
function blockLabel(value: string) { return value === 'text' ? 'Lesson notes' : value === 'checkpoint' ? 'Checkpoint' : value === 'recording' ? 'Class recording' : humanize(value) || 'Lesson content'; }

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  card: { borderRadius: 21, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 17 }, header: { flexDirection: 'row', alignItems: 'center', gap: 11 }, icon: { width: 40, height: 40, borderRadius: 13, backgroundColor: c.surface.sunken, alignItems: 'center', justifyContent: 'center' }, flex: { flex: 1, minWidth: 0 }, kicker: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 0.9 }, title: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15, lineHeight: 21, marginTop: 2 }, completeBadge: { flexDirection: 'row', alignItems: 'center', gap: 4, borderRadius: 99, backgroundColor: c.surface.sunken, paddingHorizontal: 8, paddingVertical: 5 }, completeText: { color: c.status.success.fg, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 0.6 }, body: { marginTop: 15 }, solution: { borderRadius: 15, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, marginTop: 14, overflow: 'hidden' }, solutionButton: { minHeight: 48, paddingHorizontal: 13, flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 10 }, solutionButtonText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 }, solutionBody: { borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: c.border.strong, padding: 13 }, checkCard: { marginTop: 15, borderRadius: 18, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, padding: 14 }, checkKicker: { flexDirection: 'row', alignItems: 'center', gap: 7 }, checkKickerText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1 }, objectiveCode: { color: c.text.body, backgroundColor: c.surface.sunken, borderRadius: 10, overflow: 'hidden', paddingHorizontal: 7, paddingVertical: 3, fontFamily: monoFont, fontSize: 12 }, checkPrompt: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 15, lineHeight: 22, marginTop: 10 }, checkOptions: { gap: 8, marginTop: 12 }, checkOption: { minHeight: 48, borderRadius: 14, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.sunken, padding: 11, flexDirection: 'row', alignItems: 'center', gap: 10 }, checkOptionSelected: { borderColor: c.selection.indicator, backgroundColor: c.selection.bg }, checkOptionCorrect: { borderColor: c.status.success.fg, backgroundColor: c.surface.sunken }, checkOptionIncorrect: { borderColor: c.status.warning.fg, backgroundColor: c.surface.sunken }, checkOptionLetter: { color: c.text.body, fontFamily: fonts.extraBold, fontSize: 12 }, checkOptionText: { flex: 1, color: c.text.strong, fontFamily: fonts.semibold, fontSize: 12, lineHeight: 18 }, checkResult: { marginTop: 12, borderRadius: 14, borderWidth: 1, padding: 12 }, checkResultCorrect: { borderColor: c.status.success.border, backgroundColor: c.status.success.bg }, checkResultRetry: { borderColor: c.status.warning.border, backgroundColor: c.status.warning.bg }, checkResultTitle: { fontFamily: fonts.bold, fontSize: 12 }, checkExplanation: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17, marginTop: 4 }, checkButton: { minHeight: 48, borderRadius: 14, backgroundColor: c.selection.bg, alignItems: 'center', justifyContent: 'center', marginTop: 12 }, checkButtonText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 12 }, checkAttempts: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, marginTop: 8 }, file: { minHeight: 40, borderRadius: 12, backgroundColor: c.surface.sunken, borderWidth: 1, borderColor: c.border.subtle, paddingHorizontal: 12, flexDirection: 'row', alignItems: 'center', gap: 8, marginTop: 10 }, fileText: { color: c.text.body, fontFamily: monoFont, fontSize: 12 },   nativeVideo: { marginTop: 14 },
  versionRow: { flexDirection: 'row', flexWrap: 'wrap', gap: 8, marginBottom: 10 },
  versionPill: { minHeight: 44, borderRadius: 12, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.sunken, paddingHorizontal: 14, justifyContent: 'center', alignItems: 'center' },
  versionPillActive: { borderColor: c.selection.indicator, backgroundColor: c.selection.bg, borderWidth: 2 },
  versionPillText: { color: c.text.body, fontFamily: fonts.semibold, fontSize: 13 },
  versionPillTextActive: { color: c.text.strong, fontFamily: fonts.bold },
  stagedVideo: { minHeight: 62, borderRadius: 15, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, padding: 12, flexDirection: 'row', alignItems: 'center', gap: 10, marginTop: 12 }, stagedVideoTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 12 }, stagedVideoCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 16, marginTop: 3 }, outlineButton: { minHeight: 48, borderRadius: 14, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, paddingHorizontal: 14, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8, marginTop: 12 }, outlineText: { flex: 1, color: c.text.strong, fontFamily: fonts.bold, fontSize: 12 }, locked: { borderRadius: 14, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, padding: 12, flexDirection: 'row', gap: 10, marginTop: 14 }, lockedTitle: { color: c.status.warning.fg, fontFamily: fonts.bold, fontSize: 12 }, lockedCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 16, marginTop: 2 }, sync: { borderRadius: 14, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.sunken, padding: 12, flexDirection: 'row', gap: 10, marginTop: 14 }, syncTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 12 }, syncCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 16, marginTop: 2 }, status: { borderRadius: 14, backgroundColor: c.surface.sunken, borderWidth: 1, borderColor: c.border.subtle, padding: 12, flexDirection: 'row', gap: 10, marginTop: 14 }, statusRedo: { backgroundColor: c.status.warning.bg, borderColor: c.status.warning.border }, statusPassed: { backgroundColor: c.surface.sunken, borderColor: c.border.strong }, statusPending: { backgroundColor: c.surface.sunken, borderColor: c.border.strong }, statusRow: { marginTop: 12 }, feedbackBody: { marginTop: 6 }, history: { marginTop: 16, gap: 10 }, historyTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 13 }, historyItem: { gap: 8 }, historyMeta: { flexDirection: 'row', flexWrap: 'wrap', alignItems: 'center', justifyContent: 'space-between', gap: 8 }, historyMetaText: { color: c.text.body, fontFamily: fonts.semibold, fontSize: 12 }, historyLink: { color: c.text.body, fontFamily: monoFont, fontSize: 12 }, historyFeedbackLabel: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, marginBottom: 2 }, fieldHint: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17 }, codeInput: { fontFamily: monoFont, fontSize: 16, lineHeight: 22, minHeight: 160 }, markCompleteCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17, marginTop: 14 }, statusTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 12 }, statusCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, lineHeight: 17, marginTop: 5 }, statusMeta: { color: c.text.body, fontFamily: fonts.medium, fontSize: 12, marginTop: 6 }, form: { gap: 12, marginTop: 16 }, field: { gap: 6 }, label: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 }, input: { minHeight: 48, borderRadius: 14, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.sunken, color: c.text.strong, fontFamily: fonts.regular, fontSize: 13, paddingHorizontal: 13, paddingVertical: 12 }, inputMultiline: { minHeight: 108, textAlignVertical: 'top' }, detailsButton: { minHeight: 44, alignItems: 'flex-start', justifyContent: 'center' }, detailsText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 }, restoreDraft: { minHeight: 44, borderRadius: 13, borderWidth: 1, borderColor: c.border.strong, paddingHorizontal: 12, flexDirection: 'row', alignItems: 'center', gap: 7 }, restoreDraftText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 }, draftNotice: { minHeight: 32, flexDirection: 'row', alignItems: 'center', gap: 6 }, draftNoticeText: { flex: 1, color: c.status.warning.fg, fontFamily: fonts.medium, fontSize: 12, lineHeight: 16 }, message: { color: c.text.body, fontFamily: fonts.semibold, fontSize: 12, lineHeight: 16 }, messageSuccess: { color: c.status.success.fg }, keyboardBar: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 10, paddingHorizontal: 12, paddingVertical: 6, borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: c.border.subtle, backgroundColor: c.surface.raised }, keyboardBarButton: { flexShrink: 1, minHeight: 44, paddingVertical: 8, paddingHorizontal: 14 }, keyboardBarText: { fontFamily: fonts.bold, fontSize: 14 }, primaryButton: { minHeight: 50, borderRadius: 15, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8 }, primaryText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 12 }, buttonDisabled: { opacity: 0.42 }, completeButton: { minHeight: 48, borderRadius: 14, borderWidth: 1,  flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8, marginTop: 15 }, completeButtonDone: { }, completeButtonText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 }, completeButtonTextDone: { color: c.status.success.fg },
}));
