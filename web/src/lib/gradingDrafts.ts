import type { RubricRating } from '../types/api'
import type { AiGradingSuggestion } from './aiGradingApi'
import type { GradeChoice } from './gradingScale'

/*
 * An unsaved grading review kept in this browser, so a reload, closed tab or
 * crash doesn't lose it. It is never sent on its own: restoring puts it back
 * in the review and the instructor still chooses Save. Each draft belongs to
 * one signed-in staff member and one submission, and records the version of
 * the submission it was written against (its updated_at, the same base the
 * grade API checks). A draft only restores onto that exact version; anything
 * else (a learner edit, another grader, a newer attempt) sets it aside.
 *
 * Storage can be missing or full (private windows, blocked site data), so
 * every access is guarded and failure just means no backup. Mobile keeps the
 * same kind of draft on the device (mobile/src/lib/submission-storage.ts).
 */

const KEY_PREFIX = 'csg:grading-draft:v1:'
/**
 * The staff member every open tab of this browser may write drafts for. Shared through
 * localStorage, so a tab still showing the previous account can't write its drafts back after
 * another tab signed out or signed in as someone else.
 */
export const GRADING_DRAFT_VIEWER_KEY = `${KEY_PREFIX}viewer`
/** Drafts older than this are dropped when read. */
export const GRADING_DRAFT_MAX_AGE_MS = 14 * 24 * 60 * 60 * 1000
/** A draft bigger than this (serialized) isn't stored; the review still works. */
export const GRADING_DRAFT_MAX_BYTES = 64 * 1024
/** At most this many drafts per staff member; the oldest go first. */
export const GRADING_DRAFT_MAX_COUNT = 50

const RATINGS: ReadonlyArray<RubricRating | null> = ['exceeds', 'meets', 'developing', 'redo', null]
const NON_NULL_RATINGS: ReadonlyArray<RubricRating> = ['exceeds', 'meets', 'developing', 'redo']
const GRADES: ReadonlyArray<string | null> = ['A', 'B', 'C', 'P', 'R', null]
const AI_GRADE_SOURCES: ReadonlyArray<AiDraftGradeSource> = [
  'manual',
  'ai_adopted',
  'ai_edited',
  'ai_overridden',
  'dismissed',
  'unused',
]
const AI_FEEDBACK_SOURCES: ReadonlyArray<AiDraftFeedbackSource> = [
  'manual',
  'ai_adopted',
  'ai_edited',
  'dismissed',
  'unused',
]

export type AiDraftGradeSource = 'manual' | 'ai_adopted' | 'ai_edited' | 'ai_overridden' | 'dismissed' | 'unused'
export type AiDraftFeedbackSource = 'manual' | 'ai_adopted' | 'ai_edited' | 'dismissed' | 'unused'

export interface GradingDraftAiProvenance {
  suggestionId: number
  suggestionExpiresAt: string | null
  suggestionFingerprint: string | null
  gradeSource: AiDraftGradeSource
  feedbackSource: AiDraftFeedbackSource
  staleConfirmed: boolean
  appliedAiGrade: GradeChoice | null
  appliedAiFeedback: string | null
  /** Exact AI feedback span inserted into the draft (including pre-insert edits). */
  insertedAiFeedback?: string | null
  /** Independent manual feedback present before AI feedback was appended. */
  manualFeedbackPrefix?: string | null
  /** Exact criterion ratings applied by Use grade. */
  appliedAiRatings?: Record<number, RubricRating>
  /** Legacy alias for stored drafts written before appliedAiRatings. */
  appliedAiCriteria?: Record<number, RubricRating>
}

export interface GradingDraft {
  savedAt: number
  submissionId: number
  /** The submission's updated_at when the draft was written. */
  baseUpdatedAt: string
  /** The learner's work on this exercise across attempts, to notice a draft left on an older attempt. */
  attemptKey: string
  attemptNumber: number | null
  feedback: string
  criteria: Record<number, { rating: RubricRating | null; feedback: string }>
  selectedGrade: GradeChoice | null
  gradeSource: 'rubric' | 'manual' | null
  overrideReason: string
  /** Per-component provenance when an AI grading suggestion was interacted with in this draft. */
  aiProvenance?: GradingDraftAiProvenance | null
}

/** A batch review's shared feedback and the cards ticked or unticked by hand. */
export interface BatchGradingDraft {
  savedAt: number
  feedback: string
  /** Submission id → chosen, with the version it was chosen on; a changed card is left to the checks. */
  choices: Record<number, { selected: boolean; updatedAt: string }>
}

export const gradingDraftKey = (userId: number, submissionId: number) => `${KEY_PREFIX}${userId}:${submissionId}`
export const batchGradingDraftKey = (userId: number, scope: string) => `${KEY_PREFIX}${userId}:batch:${scope}`

/** Which learner's work on which exercise a submission is, matching the API's attempt key. */
export function submissionAttemptKey(submission: { enrollment_id?: number | null; user_id: number; content_block_id: number }) {
  return `${submission.enrollment_id ? `e${submission.enrollment_id}` : `u${submission.user_id}`}:${submission.content_block_id}`
}

/*
 * Bumped whenever a viewer's drafts are cleared (sign-out, account change).
 * A write scheduled before that carries the old generation and is dropped,
 * so a pending timer can't put the departing viewer's review back.
 */
let generation = 0
export const gradingDraftGeneration = () => generation

/*
 * Whose drafts may be written: the signed-in staff member once the session
 * has loaded, nobody between a sign-out and the next session, and anyone
 * while no session has reported yet (undefined; component tests).
 */
let activeViewer: number | null | undefined

function storage(): Storage | null {
  try {
    return window.localStorage
  } catch {
    return null
  }
}

function readRaw(key: string): unknown {
  try {
    const raw = storage()?.getItem(key)
    return raw ? JSON.parse(raw) : null
  } catch {
    return null
  }
}

const expired = (savedAt: number, now: number) => !(now - savedAt < GRADING_DRAFT_MAX_AGE_MS)

function validRatingsMap(value: unknown): value is Record<number, RubricRating> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false
  return Object.values(value as Record<string, RubricRating>).every((rating) => NON_NULL_RATINGS.includes(rating))
}

function validAiProvenance(value: unknown): value is GradingDraftAiProvenance | null | undefined {
  if (value === undefined || value === null) return true
  if (typeof value !== 'object' || Array.isArray(value)) return false
  const prov = value as Partial<GradingDraftAiProvenance>
  if (typeof prov.suggestionId !== 'number' || !Number.isInteger(prov.suggestionId) || prov.suggestionId <= 0) return false
  if (prov.suggestionExpiresAt !== null && typeof prov.suggestionExpiresAt !== 'string') return false
  if (prov.suggestionFingerprint !== null && typeof prov.suggestionFingerprint !== 'string') return false
  if (!prov.gradeSource || !AI_GRADE_SOURCES.includes(prov.gradeSource)) return false
  if (!prov.feedbackSource || !AI_FEEDBACK_SOURCES.includes(prov.feedbackSource)) return false
  if (typeof prov.staleConfirmed !== 'boolean') return false
  if (!GRADES.includes(prov.appliedAiGrade ?? null)) return false
  if (prov.appliedAiFeedback !== null && typeof prov.appliedAiFeedback !== 'string') return false
  if (prov.insertedAiFeedback !== undefined && prov.insertedAiFeedback !== null && typeof prov.insertedAiFeedback !== 'string') return false
  if (prov.manualFeedbackPrefix !== undefined && prov.manualFeedbackPrefix !== null && typeof prov.manualFeedbackPrefix !== 'string') return false
  if (prov.appliedAiRatings !== undefined && !validRatingsMap(prov.appliedAiRatings)) return false
  if (prov.appliedAiCriteria !== undefined && !validRatingsMap(prov.appliedAiCriteria)) return false
  return true
}

function validDraft(value: unknown): value is GradingDraft {
  if (!value || typeof value !== 'object') return false
  const draft = value as Partial<GradingDraft>
  if (typeof draft.savedAt !== 'number' || typeof draft.submissionId !== 'number' || typeof draft.baseUpdatedAt !== 'string' ||
    typeof draft.attemptKey !== 'string' || typeof draft.feedback !== 'string' || typeof draft.overrideReason !== 'string') return false
  if (!GRADES.includes(draft.selectedGrade ?? null) || !['rubric', 'manual', null].includes(draft.gradeSource ?? null)) return false
  if (!draft.criteria || typeof draft.criteria !== 'object' || Array.isArray(draft.criteria)) return false
  if (!validAiProvenance(draft.aiProvenance)) return false
  return Object.values(draft.criteria).every((result) =>
    Boolean(result) && typeof result === 'object' && RATINGS.includes(result.rating ?? null) && typeof result.feedback === 'string')
}

export function isAiProvenanceExpired(provenance: GradingDraftAiProvenance | null | undefined, now = Date.now()): boolean {
  if (!provenance?.suggestionExpiresAt) return false
  const expiresAt = Date.parse(provenance.suggestionExpiresAt)
  return Number.isFinite(expiresAt) && expiresAt <= now
}

export function hasManualDraftContent(draft: Pick<GradingDraft, 'feedback' | 'selectedGrade' | 'overrideReason' | 'criteria'>): boolean {
  if (draft.selectedGrade !== null) return true
  if (draft.feedback.trim().length > 0) return true
  if (draft.overrideReason.trim().length > 0) return true
  return Object.values(draft.criteria).some((entry) => entry.rating !== null || entry.feedback.trim().length > 0)
}

function removeInsertedFeedbackSpan(feedback: string, span: string): string | null {
  const needle = span.trim()
  if (!needle) return null
  if (feedback.trim() === needle) return ''
  const idx = feedback.lastIndexOf(needle)
  if (idx < 0) return null
  const before = feedback.slice(0, idx).trimEnd()
  const after = feedback.slice(idx + needle.length).trimStart()
  if (!before && !after) return ''
  if (!before) return after
  if (!after) return before
  return `${before}\n\n${after}`
}

/**
 * Strips expired, suppressed, or excluded AI suggestion content and provenance from a draft
 * while preserving every independent manual edit (manual grade, manually changed ratings,
 * criterion comments, and manual feedback).
 */
export function stripAiProvenanceFromDraft(draft: GradingDraft): { draft: GradingDraft; stripped: boolean } {
  const prov = draft.aiProvenance
  if (!prov) return { draft, stripped: false }

  let nextFeedback = draft.feedback
  if (prov.feedbackSource === 'ai_adopted' || prov.feedbackSource === 'ai_edited') {
    const candidates = [prov.insertedAiFeedback, prov.appliedAiFeedback].filter(
      (value): value is string => Boolean(value && value.trim()),
    )
    for (const candidate of candidates) {
      const cleaned = removeInsertedFeedbackSpan(nextFeedback, candidate)
      if (cleaned !== null) {
        nextFeedback = cleaned
        break
      }
    }
  }

  let nextSelectedGrade = draft.selectedGrade
  let nextGradeSource = draft.gradeSource
  const nextCriteria: GradingDraft['criteria'] = Object.fromEntries(
    Object.entries(draft.criteria).map(([id, value]) => [Number(id), { ...value }]),
  )

  if (
    prov.gradeSource === 'ai_adopted' ||
    prov.gradeSource === 'ai_edited' ||
    prov.gradeSource === 'ai_overridden'
  ) {
    if (prov.appliedAiGrade && draft.selectedGrade === prov.appliedAiGrade) {
      nextSelectedGrade = null
      nextGradeSource = null
    }
    const appliedRatings = prov.appliedAiRatings ?? prov.appliedAiCriteria
    if (appliedRatings) {
      for (const [idKey, appliedRating] of Object.entries(appliedRatings)) {
        const id = Number(idKey)
        const current = nextCriteria[id]
        if (current && current.rating === appliedRating && !current.feedback.trim()) {
          nextCriteria[id] = { rating: null, feedback: '' }
        }
      }
    }
  }

  const sanitized: GradingDraft = {
    ...draft,
    feedback: nextFeedback,
    selectedGrade: nextSelectedGrade,
    gradeSource: nextGradeSource,
    criteria: nextCriteria,
    aiProvenance: null,
  }

  return { draft: sanitized, stripped: true }
}

/**
 * Reconciles browser-stored AI provenance against authoritative server state on rehydration.
 * Strips expired, suppressed, excluded, or missing suggestion data without touching manual edits,
 * and flags stale suggestions so they can never be silently applied or credited.
 */
export function reconcileGradingDraftAiProvenance(
  draft: GradingDraft,
  state: {
    suggestion?: AiGradingSuggestion | null
    hiddenReason?: 'suppressed' | 'expired' | null
    excluded?: boolean
    now?: number
  },
): { draft: GradingDraft; stripped: boolean; staleBlocked: boolean } {
  const prov = draft.aiProvenance
  if (!prov) return { draft, stripped: false, staleBlocked: false }

  const now = state.now ?? Date.now()
  const shouldStrip =
    Boolean(state.excluded) ||
    state.hiddenReason === 'expired' ||
    state.hiddenReason === 'suppressed' ||
    isAiProvenanceExpired(prov, now) ||
    state.suggestion === null ||
    (state.suggestion !== undefined && state.suggestion.id !== prov.suggestionId) ||
    state.suggestion?.status === 'suppressed'

  if (shouldStrip) {
    const result = stripAiProvenanceFromDraft(draft)
    return { draft: result.draft, stripped: result.stripped, staleBlocked: false }
  }

  if (state.suggestion?.stale && !prov.staleConfirmed) {
    const result = stripAiProvenanceFromDraft(draft)
    return { draft: result.draft, stripped: result.stripped, staleBlocked: true }
  }

  return { draft, stripped: false, staleBlocked: false }
}

function validBatchDraft(value: unknown): value is BatchGradingDraft {
  if (!value || typeof value !== 'object') return false
  const draft = value as Partial<BatchGradingDraft>
  if (typeof draft.savedAt !== 'number' || typeof draft.feedback !== 'string') return false
  if (!draft.choices || typeof draft.choices !== 'object' || Array.isArray(draft.choices)) return false
  return Object.values(draft.choices).every((choice) =>
    Boolean(choice) && typeof choice === 'object' && typeof choice.selected === 'boolean' && typeof choice.updatedAt === 'string')
}

/** This staff member's draft for one submission, or null (none, unreadable, invalid or expired). */
export function readGradingDraft(userId: number, submissionId: number, now = Date.now()): GradingDraft | null {
  const key = gradingDraftKey(userId, submissionId)
  const value = readRaw(key)
  if (!value) return null
  if (!validDraft(value) || value.submissionId !== submissionId || expired(value.savedAt, now)) {
    clearKey(key)
    return null
  }
  if (isAiProvenanceExpired(value.aiProvenance, now)) {
    const { draft: stripped } = stripAiProvenanceFromDraft(value)
    if (!hasManualDraftContent(stripped)) {
      clearKey(key)
      return null
    }
    try {
      storage()?.setItem(key, JSON.stringify(stripped))
    } catch {
      // Storage unavailable; return the sanitized draft in memory.
    }
    return stripped
  }
  return value
}

export function readBatchGradingDraft(userId: number, scope: string, now = Date.now()): BatchGradingDraft | null {
  const key = batchGradingDraftKey(userId, scope)
  const value = readRaw(key)
  if (!value) return null
  if (!validBatchDraft(value) || expired(value.savedAt, now)) {
    clearKey(key)
    return null
  }
  return value
}

/**
 * Drafts this staff member left on other attempts of the same work: when a
 * learner submits again, the review of the older attempt doesn't carry over.
 */
export function otherAttemptDrafts(userId: number, attemptKey: string, submissionId: number, now = Date.now()): GradingDraft[] {
  return userKeys(userId)
    .filter((key) => !key.includes(':batch:'))
    .map((key) => readRaw(key))
    .filter((draft): draft is GradingDraft => validDraft(draft) && draft.attemptKey === attemptKey && draft.submissionId !== submissionId && !expired(draft.savedAt, now))
}

/** True while this browser's shared viewer is still this staff member. */
function sharedViewerIs(target: Storage, userId: number) {
  try {
    return target.getItem(GRADING_DRAFT_VIEWER_KEY) === String(userId)
  } catch {
    return false
  }
}

function write(key: string, value: object, userId: number, scheduledIn: number) {
  if (scheduledIn !== generation || (activeViewer !== undefined && activeViewer !== userId)) return false
  const target = storage()
  if (!target) return false
  if (activeViewer !== undefined && !sharedViewerIs(target, userId)) {
    // Another tab signed out or switched accounts: this tab writes nothing more until a session
    // names its viewer again.
    activeViewer = null
    return false
  }
  let serialized: string
  try {
    serialized = JSON.stringify(value)
  } catch {
    return false
  }
  if (serialized.length > GRADING_DRAFT_MAX_BYTES) {
    // Too big to keep; an older, smaller copy would restore the wrong text.
    clearKey(key)
    return false
  }
  try {
    target.setItem(key, serialized)
  } catch {
    // Full or blocked: no backup this time, the review still works. The older copy goes, so a
    // reload never restores text the instructor has since changed.
    clearKey(key)
    return false
  }
  prune(userId, key)
  return true
}

export function writeGradingDraft(userId: number, draft: Omit<GradingDraft, 'savedAt'>, scheduledIn = generation, now = Date.now()) {
  return write(gradingDraftKey(userId, draft.submissionId), { ...draft, savedAt: now }, userId, scheduledIn)
}

export function writeBatchGradingDraft(userId: number, scope: string, draft: Omit<BatchGradingDraft, 'savedAt'>, scheduledIn = generation, now = Date.now()) {
  return write(batchGradingDraftKey(userId, scope), { ...draft, savedAt: now }, userId, scheduledIn)
}

function clearKey(key: string) {
  try {
    storage()?.removeItem(key)
  } catch {
    // Nothing to clear.
  }
}

export const clearGradingDraft = (userId: number, submissionId: number) => clearKey(gradingDraftKey(userId, submissionId))
export const clearBatchGradingDraft = (userId: number, scope: string) => clearKey(batchGradingDraftKey(userId, scope))

function userKeys(userId: number | null): string[] {
  const target = storage()
  if (!target) return []
  const prefix = userId == null ? KEY_PREFIX : `${KEY_PREFIX}${userId}:`
  const keys: string[] = []
  try {
    for (let index = 0; index < target.length; index += 1) {
      const key = target.key(index)
      if (key?.startsWith(prefix)) keys.push(key)
    }
  } catch {
    return []
  }
  return keys
}

/** Drops expired drafts and, past the count cap, this staff member's oldest ones (never the one just written). */
function prune(userId: number, keep: string, now = Date.now()) {
  const entries = userKeys(userId).map((key) => {
    const value = readRaw(key) as { savedAt?: unknown } | null
    return { key, savedAt: typeof value?.savedAt === 'number' ? value.savedAt : 0 }
  })
  const live = entries.filter((entry) => entry.key === keep || !expired(entry.savedAt, now))
  entries.filter((entry) => !live.includes(entry)).forEach((entry) => clearKey(entry.key))
  if (live.length <= GRADING_DRAFT_MAX_COUNT) return
  live
    .filter((entry) => entry.key !== keep)
    .sort((a, b) => a.savedAt - b.savedAt)
    .slice(0, live.length - GRADING_DRAFT_MAX_COUNT)
    .forEach((entry) => clearKey(entry.key))
}

/**
 * Removes a viewer's grading drafts from this browser when they sign out or
 * another account takes over, and cancels writes still waiting. With no known
 * viewer (signed out before the session loaded), every grading draft goes.
 */
export function clearViewerGradingDrafts(userId: number | null) {
  generation += 1
  userKeys(userId).forEach(clearKey)
}

/**
 * Before any sign-out (and when access is revoked): every grading draft in this browser goes now,
 * synchronously, and nothing is written again until a session names the next viewer. A pending
 * write or a pagehide flush can't race the sign-out redirect.
 */
export function forgetAllGradingDrafts() {
  activeViewer = null
  // The shared viewer key shares the prefix, so this removes it too.
  clearViewerGradingDrafts(null)
}

/** Alias for clearing every stored grading draft and AI provenance entry on sign-out. */
export const clearGradingDrafts = forgetAllGradingDrafts

/**
 * Starts a sign-out: forgets every draft now, and returns an undo for when the sign-out fails.
 * The undo lets this viewer write again only if nothing has happened since (no other sign-out,
 * session or clear); writes scheduled before the attempt stay dropped either way.
 */
export function beginGradingDraftSignOut(): () => void {
  const previous = activeViewer
  forgetAllGradingDrafts()
  const after = generation
  return () => {
    if (activeViewer !== null || generation !== after) return
    activeViewer = previous
    const target = storage()
    if (typeof previous !== 'number' || !target) return
    try {
      // Only when no other tab has named a viewer since; otherwise writes here stay off.
      if (target.getItem(GRADING_DRAFT_VIEWER_KEY) === null) target.setItem(GRADING_DRAFT_VIEWER_KEY, String(previous))
    } catch {
      // Without the shared key, writes stay off; the review still works.
    }
  }
}

/** A session loaded for this staff member: only their drafts stay in this browser. */
export function setGradingDraftViewer(userId: number) {
  activeViewer = userId
  const own = `${KEY_PREFIX}${userId}:`
  userKeys(null).filter((key) => !key.startsWith(own)).forEach(clearKey)
  try {
    storage()?.setItem(GRADING_DRAFT_VIEWER_KEY, String(userId))
  } catch {
    // Without the shared key this tab writes no drafts; the review still works.
  }
}

/** Tests only: back to "no session reported yet". */
export function resetGradingDraftViewerForTests() {
  activeViewer = undefined
}

/** A draft as plain text, for copying a set-aside review somewhere safe. */
export function gradingDraftText(draft: GradingDraft, criterionTitles: Record<number, string> = {}): string {
  const parts: string[] = []
  if (draft.selectedGrade) parts.push(`Grade: ${draft.selectedGrade}`)
  Object.entries(draft.criteria).forEach(([id, result]) => {
    if (!result.rating && !result.feedback.trim()) return
    const title = criterionTitles[Number(id)] || `Criterion ${id}`
    parts.push(`${title}: ${result.rating || 'not rated'}${result.feedback.trim() ? `\n${result.feedback.trim()}` : ''}`)
  })
  if (draft.feedback.trim()) parts.push(`Feedback:\n${draft.feedback.trim()}`)
  if (draft.overrideReason.trim()) parts.push(`Override note: ${draft.overrideReason.trim()}`)
  return parts.join('\n\n')
}
