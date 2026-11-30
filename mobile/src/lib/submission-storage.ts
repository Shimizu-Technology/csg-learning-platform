import AsyncStorage from '@react-native-async-storage/async-storage';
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

const submissionStorageWrites = new Map<string, Promise<void>>();

function enqueueSubmissionWrite(userId: number, key: string, operation: (generation: number) => Promise<void>) {
  const generation = userStorageGeneration(userId);
  const previous = submissionStorageWrites.get(key) || Promise.resolve();
  const write = previous.catch(() => undefined).then(async () => {
    if (!userStorageGenerationIsCurrent(userId, generation)) return;
    await operation(generation);
  });
  submissionStorageWrites.set(key, write);
  return write.finally(() => {
    if (submissionStorageWrites.get(key) === write) submissionStorageWrites.delete(key);
  });
}

export interface SubmissionDraftFields {
  text: string;
  repo_url: string;
  live_url: string;
  pr_url: string;
  branch: string;
  commit_sha: string;
  notes: string;
}

export const emptySubmissionDraft: SubmissionDraftFields = { text: '', repo_url: '', live_url: '', pr_url: '', branch: '', commit_sha: '', notes: '' };

export function submissionDraftFields(value: { [K in keyof SubmissionDraftFields]?: string | null } | null | undefined): SubmissionDraftFields {
  return Object.fromEntries(Object.entries(emptySubmissionDraft).map(([key, fallback]) => [key, value?.[key as keyof SubmissionDraftFields] ?? fallback])) as unknown as SubmissionDraftFields;
}

export interface SubmissionDraft extends SubmissionDraftFields {
  version: 2;
  base_submission_id: number | null;
  base_submission_updated_at: string | null;
  saved_at: string;
}

export type StoredGradingGrade = 'A' | 'B' | 'C' | 'R' | 'P';
export type StoredRubricRating = 'exceeds' | 'meets' | 'developing' | 'redo';

export type StoredGradeSource = 'rubric' | 'manual';

export interface GradingDraft {
  grade: StoredGradingGrade | null;
  /** Where `grade` came from: the rubric ratings (it keeps following them) or the reviewer. Drafts saved before this field have none; treat their grade as chosen by hand. */
  grade_source?: StoredGradeSource | null;
  feedback: string;
  criterion_results: Record<number, { rating: StoredRubricRating | null; feedback: string }>;
  base_submission_updated_at: string | null;
  saved_at: string;
}

export function legacySubmissionDraftKey(userId: number, contentBlockId: number, cohortId?: number | null) {
  return legacyStorageKey('submission-draft', `${userId}.${cohortId == null ? '' : `${cohortId}.`}${contentBlockId}`);
}

export function submissionDraftKey(userId: number, contentBlockId: number, cohortId?: number | null, school?: SchoolScope | null) {
  return scopedStorageKey('submission-draft', `${userId}.${cohortId == null ? '' : `${cohortId}.`}${contentBlockId}`, school);
}

export function legacyGradingDraftKey(userId: number, submissionId: number) {
  return legacyStorageKey('grading-draft', `${userId}.${submissionId}`);
}

export function gradingDraftKey(userId: number, submissionId: number, school?: SchoolScope | null) {
  return scopedStorageKey('grading-draft', `${userId}.${submissionId}`, school);
}

export function gradingDraftMatches(draft: GradingDraft, submissionUpdatedAt: string | null) {
  return draft.base_submission_updated_at === submissionUpdatedAt;
}

export function submissionDraftMatches(draft: SubmissionDraft, submissionId: number | null, submissionUpdatedAt: string | null) {
  return draft.base_submission_id === submissionId && draft.base_submission_updated_at === submissionUpdatedAt;
}

export async function loadSubmissionDraft(userId: number, contentBlockId: number, cohortId?: number | null, school?: SchoolScope | null): Promise<SubmissionDraft | null> {
  if (!userStorageIsActive(userId)) return null;
  const scope = resolveSchoolScope(school);
  const storageGeneration = userStorageGeneration(userId);
  const key = submissionDraftKey(userId, contentBlockId, cohortId, scope);
  const legacyKey = legacySubmissionDraftKey(userId, contentBlockId, cohortId);
  const pending = submissionStorageWrites.get(key);
  if (pending) await pending.catch(() => undefined);
  const value = await readWithLegacyFallback(key, legacyKey, userId, scope, {
    shouldCommitCopy: () => userStorageGenerationIsCurrent(userId, storageGeneration),
    enqueueCopy: (operation) => enqueueSubmissionWrite(userId, key, async () => { await operation(); }),
  });
  if (!userStorageGenerationIsCurrent(userId, storageGeneration)) return null;
  if (!value) return null;

  try {
    const draft = JSON.parse(value) as Partial<Omit<SubmissionDraft, 'version'>> & { version?: number };
    if (typeof draft.text !== 'string' || (draft.base_submission_id !== null && typeof draft.base_submission_id !== 'number') || typeof draft.saved_at !== 'string') throw new Error('Invalid draft');
    if (draft.base_submission_updated_at !== undefined && draft.base_submission_updated_at !== null && typeof draft.base_submission_updated_at !== 'string') throw new Error('Invalid draft version');
    if (draft.version !== undefined && draft.version !== 1 && draft.version !== 2) throw new Error('Unsupported draft version');
    for (const fieldKey of Object.keys(emptySubmissionDraft) as (keyof SubmissionDraftFields)[]) {
      if (draft[fieldKey] !== undefined && typeof draft[fieldKey] !== 'string') throw new Error('Invalid draft field');
    }
    // Existing text-only drafts migrate in place without crossing enrollment keys.
    const migrated: SubmissionDraft = { ...draft, ...submissionDraftFields(draft), version: 2, base_submission_updated_at: draft.base_submission_updated_at ?? null } as SubmissionDraft;
    if (draft.version !== 2) await enqueueSubmissionWrite(userId, key, async (generation) => {
      if (await AsyncStorage.getItem(key) === value) await AsyncStorage.setItem(key, JSON.stringify(migrated));
      if (!userStorageGenerationIsCurrent(userId, generation)) await AsyncStorage.removeItem(key);
    });
    return userStorageGenerationIsCurrent(userId, storageGeneration) ? migrated : null;
  } catch {
    await enqueueSubmissionWrite(userId, key, async () => {
      if (await AsyncStorage.getItem(key) === value) await AsyncStorage.removeItem(key);
    }).catch(() => undefined);
    return null;
  }
}

export async function saveSubmissionDraft(userId: number, contentBlockId: number, value: string | SubmissionDraftFields, baseSubmissionId: number | null, baseSubmissionUpdatedAt: string | null, cohortId?: number | null, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  const key = submissionDraftKey(userId, contentBlockId, cohortId, scope);
  const legacyKey = legacySubmissionDraftKey(userId, contentBlockId, cohortId);
  markScopedKeyWritten(key);
  return enqueueSubmissionWrite(userId, key, async (storageGeneration) => {
    const fields = typeof value === 'string' ? { ...emptySubmissionDraft, text: value } : submissionDraftFields(value);
    if (!Object.values(fields).some((field) => field.trim())) {
      await AsyncStorage.removeItem(key);
      await markScopedKeyCleared(key, legacyKey, userId, scope);
      return;
    }
    const draft: SubmissionDraft = { ...fields, version: 2, base_submission_id: baseSubmissionId, base_submission_updated_at: baseSubmissionUpdatedAt, saved_at: new Date().toISOString() };
    await AsyncStorage.setItem(key, JSON.stringify(draft));
    if (!userStorageGenerationIsCurrent(userId, storageGeneration)) await AsyncStorage.removeItem(key);
  });
}

export function clearSubmissionDraft(userId: number, contentBlockId: number, cohortId?: number | null, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  const key = submissionDraftKey(userId, contentBlockId, cohortId, scope);
  const legacyKey = legacySubmissionDraftKey(userId, contentBlockId, cohortId);
  markScopedKeyWritten(key);
  return enqueueSubmissionWrite(userId, key, async () => {
    await AsyncStorage.removeItem(key);
    await markScopedKeyCleared(key, legacyKey, userId, scope);
  });
}

export async function loadGradingDraft(userId: number, submissionId: number, school?: SchoolScope | null): Promise<GradingDraft | null> {
  if (!userStorageIsActive(userId)) return null;
  const scope = resolveSchoolScope(school);
  const storageGeneration = userStorageGeneration(userId);
  const key = gradingDraftKey(userId, submissionId, scope);
  const legacyKey = legacyGradingDraftKey(userId, submissionId);
  const pending = submissionStorageWrites.get(key);
  if (pending) await pending.catch(() => undefined);
  const value = await readWithLegacyFallback(key, legacyKey, userId, scope, {
    shouldCommitCopy: () => userStorageGenerationIsCurrent(userId, storageGeneration),
    enqueueCopy: (operation) => enqueueSubmissionWrite(userId, key, async () => { await operation(); }),
  });
  if (!userStorageGenerationIsCurrent(userId, storageGeneration)) return null;
  if (!value) return null;

  try {
    const draft = JSON.parse(value) as Partial<GradingDraft>;
    const grades = ['A', 'B', 'C', 'R', 'P', null];
    const ratings = ['exceeds', 'meets', 'developing', 'redo', null];
    if (!Object.prototype.hasOwnProperty.call(draft, 'grade') || !grades.includes(draft.grade as StoredGradingGrade | null) || typeof draft.feedback !== 'string' || typeof draft.saved_at !== 'string') throw new Error('Invalid grading draft');
    if (draft.base_submission_updated_at !== null && typeof draft.base_submission_updated_at !== 'string') throw new Error('Invalid grading draft version');
    if (draft.grade_source !== undefined && !['rubric', 'manual', null].includes(draft.grade_source)) throw new Error('Invalid grading draft grade source');
    if (!draft.criterion_results || typeof draft.criterion_results !== 'object' || Array.isArray(draft.criterion_results)) throw new Error('Invalid grading criteria');
    for (const result of Object.values(draft.criterion_results)) {
      if (!result || typeof result !== 'object' || !ratings.includes(result.rating) || typeof result.feedback !== 'string') throw new Error('Invalid grading criterion');
    }
    return draft as GradingDraft;
  } catch {
    await enqueueSubmissionWrite(userId, key, async () => {
      if (await AsyncStorage.getItem(key) === value) await AsyncStorage.removeItem(key);
    }).catch(() => undefined);
    return null;
  }
}

export function saveGradingDraft(userId: number, submissionId: number, draft: Omit<GradingDraft, 'saved_at'>, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  const key = gradingDraftKey(userId, submissionId, scope);
  markScopedKeyWritten(key);
  return enqueueSubmissionWrite(userId, key, async (storageGeneration) => {
    await AsyncStorage.setItem(key, JSON.stringify({ ...draft, saved_at: new Date().toISOString() } satisfies GradingDraft));
    if (!userStorageGenerationIsCurrent(userId, storageGeneration)) await AsyncStorage.removeItem(key);
  });
}

export function clearGradingDraft(userId: number, submissionId: number, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  const key = gradingDraftKey(userId, submissionId, scope);
  const legacyKey = legacyGradingDraftKey(userId, submissionId);
  markScopedKeyWritten(key);
  return enqueueSubmissionWrite(userId, key, async () => {
    await AsyncStorage.removeItem(key);
    await markScopedKeyCleared(key, legacyKey, userId, scope);
  });
}

export async function clearUserSubmissionDrafts(
  userId: number,
  cleanup: UserStorageCleanup = beginUserStorageCleanup(userId),
  school?: SchoolScope | null,
) {
  const matches = (key: string) =>
    matchesUserScopedStorageKey(key, 'submission-draft', userId, school)
    || matchesUserScopedStorageKey(key, 'grading-draft', userId, school);
  const pendingWrites = Array.from(submissionStorageWrites.entries())
    .filter(([key]) => matches(key))
    .map(([, write]) => write.catch(() => undefined));
  await Promise.all(pendingWrites);
  const keys = (await AsyncStorage.getAllKeys()).filter(matches);
  if (!userStorageCleanupIsCurrent(cleanup)) return;
  if (keys.length) await AsyncStorage.multiRemove(keys);
}
