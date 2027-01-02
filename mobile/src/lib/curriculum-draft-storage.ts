import AsyncStorage from '@react-native-async-storage/async-storage';
import { isRunnerLanguage } from './code-runner';
import type { LessonEditorFields } from './lesson-editor';
import {
  legacyStorageKey,
  markScopedKeyCleared,
  markScopedKeyWritten,
  matchesUserScopedStorageKey,
  readWithLegacyFallback,
  resolveSchoolScope,
  scopedStorageKey,
  type SchoolScope,
} from './school-context';
import { beginUserStorageCleanup, userStorageCleanupIsCurrent, userStorageGeneration, userStorageGenerationIsCurrent, userStorageIsActive, type UserStorageCleanup } from './user-storage-lifecycle';

const curriculumDraftWrites = new Map<string, Promise<void>>();
const submissionTypes = new Set(['manual_complete', 'text_submission', 'prework_github_sync', 'repo_url_submission', 'repo_and_live_url_submission']);

type OptionalDraftFields = 'objective_alignments' | 'rubric_id' | 'retrieval_check' | 's3_video_key' | 's3_video_content_type' | 's3_video_size' | 'runner';

export type LessonEditorDraft = Omit<LessonEditorFields, OptionalDraftFields> & Partial<Pick<LessonEditorFields, OptionalDraftFields>> & {
  base_updated_at: string;
  saved_at: string;
};

export function legacyLessonEditorDraftKey(userId: number, lessonId: number) {
  return legacyStorageKey('lesson-editor-draft', `${userId}.${lessonId}`);
}

export function lessonEditorDraftKey(userId: number, lessonId: number, school?: SchoolScope | null) {
  return scopedStorageKey('lesson-editor-draft', `${userId}.${lessonId}`, school);
}

function enqueueDraftWrite(userId: number, key: string, operation: (generation: number) => Promise<void>) {
  const generation = userStorageGeneration(userId);
  const previous = curriculumDraftWrites.get(key) || Promise.resolve();
  const write = previous.catch(() => undefined).then(async () => {
    if (!userStorageGenerationIsCurrent(userId, generation)) return;
    await operation(generation);
  });
  curriculumDraftWrites.set(key, write);
  return write.finally(() => {
    if (curriculumDraftWrites.get(key) === write) curriculumDraftWrites.delete(key);
  });
}

export async function loadLessonEditorDraft(userId: number, lessonId: number, school?: SchoolScope | null) {
  if (!userStorageIsActive(userId)) return null;
  const scope = resolveSchoolScope(school);
  const generation = userStorageGeneration(userId);
  const key = lessonEditorDraftKey(userId, lessonId, scope);
  const legacyKey = legacyLessonEditorDraftKey(userId, lessonId);
  const pending = curriculumDraftWrites.get(key);
  if (pending) await pending.catch(() => undefined);
  const value = await readWithLegacyFallback(key, legacyKey, userId, scope, {
    shouldCommitCopy: () => userStorageGenerationIsCurrent(userId, generation),
    enqueueCopy: (operation) => enqueueDraftWrite(userId, key, async () => { await operation(); }),
  });
  if (!userStorageGenerationIsCurrent(userId, generation) || !value) return null;
  try {
    const draft = JSON.parse(value) as Partial<LessonEditorDraft>;
    if (typeof draft.title !== 'string' || typeof draft.required !== 'boolean' || typeof draft.video_url !== 'string' || typeof draft.filename !== 'string' || typeof draft.instructions !== 'string' || typeof draft.solution !== 'string' || typeof draft.submission_type !== 'string' || !submissionTypes.has(draft.submission_type) || typeof draft.base_updated_at !== 'string' || typeof draft.saved_at !== 'string') throw new Error('Invalid lesson draft');
    if (draft.s3_video_key !== undefined && !(draft.s3_video_key === null || typeof draft.s3_video_key === 'string')) throw new Error('Invalid lesson draft video');
    if (draft.s3_video_content_type !== undefined && !(draft.s3_video_content_type === null || typeof draft.s3_video_content_type === 'string')) throw new Error('Invalid lesson draft video type');
    if (draft.s3_video_size !== undefined && !(draft.s3_video_size === null || (Number.isInteger(draft.s3_video_size) && draft.s3_video_size > 0))) throw new Error('Invalid lesson draft video size');
    if (draft.runner !== undefined && !(draft.runner !== null && typeof draft.runner === 'object' && typeof draft.runner.enabled === 'boolean' && isRunnerLanguage(draft.runner.language))) throw new Error('Invalid lesson draft runner');
    if (draft.objective_alignments !== undefined && (!Array.isArray(draft.objective_alignments) || draft.objective_alignments.some((alignment) => !Number.isInteger(alignment?.learning_objective_id) || !(alignment?.content_block_id === null || Number.isInteger(alignment?.content_block_id))))) throw new Error('Invalid lesson draft objectives');
    if (draft.rubric_id !== undefined && !(draft.rubric_id === null || Number.isInteger(draft.rubric_id))) throw new Error('Invalid lesson draft rubric');
    if (draft.retrieval_check !== undefined) {
      const check = draft.retrieval_check;
      if (typeof check.enabled !== 'boolean' || typeof check.title !== 'string' || typeof check.prompt !== 'string' || !Array.isArray(check.options) || check.options.some((option) => typeof option !== 'string') || !Number.isInteger(check.correct_option) || typeof check.explanation !== 'string' || !(check.learning_objective_id === null || Number.isInteger(check.learning_objective_id)) || !(check.content_block_id === undefined || Number.isInteger(check.content_block_id)) || !Number.isInteger(check.attempt_count)) throw new Error('Invalid lesson draft check');
    }
    return draft as LessonEditorDraft;
  } catch {
    await enqueueDraftWrite(userId, key, async () => {
      if (await AsyncStorage.getItem(key) === value) await AsyncStorage.removeItem(key);
    }).catch(() => undefined);
    return null;
  }
}

export function saveLessonEditorDraft(userId: number, lessonId: number, fields: LessonEditorFields, baseUpdatedAt: string, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  const key = lessonEditorDraftKey(userId, lessonId, scope);
  markScopedKeyWritten(key);
  return enqueueDraftWrite(userId, key, async (generation) => {
    const draft: LessonEditorDraft = { ...fields, base_updated_at: baseUpdatedAt, saved_at: new Date().toISOString() };
    await AsyncStorage.setItem(key, JSON.stringify(draft));
    if (!userStorageGenerationIsCurrent(userId, generation)) await AsyncStorage.removeItem(key);
  });
}

export function clearLessonEditorDraft(userId: number, lessonId: number, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  const key = lessonEditorDraftKey(userId, lessonId, scope);
  const legacyKey = legacyLessonEditorDraftKey(userId, lessonId);
  markScopedKeyWritten(key);
  return enqueueDraftWrite(userId, key, async () => {
    await AsyncStorage.removeItem(key);
    await markScopedKeyCleared(key, legacyKey, userId, scope);
  });
}

export async function clearUserLessonEditorDrafts(
  userId: number,
  cleanup: UserStorageCleanup = beginUserStorageCleanup(userId),
  school?: SchoolScope | null,
) {
  const matches = (key: string) => matchesUserScopedStorageKey(key, 'lesson-editor-draft', userId, school);
  const pending = Array.from(curriculumDraftWrites.entries()).filter(([key]) => matches(key)).map(([, write]) => write.catch(() => undefined));
  await Promise.all(pending);
  const keys = (await AsyncStorage.getAllKeys()).filter(matches);
  if (userStorageCleanupIsCurrent(cleanup) && keys.length) await AsyncStorage.multiRemove(keys);
}
