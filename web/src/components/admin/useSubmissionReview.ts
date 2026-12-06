import { unavailableResponse } from '../../lib/loadFailure'
import { useCallback, useEffect, useRef, useState } from 'react'
import { api } from '../../lib/api'
import { useConfirm } from '../../contexts/ConfirmContext'
import { useToast } from '../../contexts/ToastContext'
import { useAuthContext } from '../../contexts/AuthContext'
import { DISCARD_DRAFT_CONFIRMATION, DISCARD_SET_ASIDE_DRAFT_CONFIRMATION, REDO_NEEDS_FEEDBACK, feedbackDraftDiffers, isBlankFeedback } from '../../lib/submissionQueue'
import {
  clearGradingDraft,
  gradingDraftGeneration,
  hasManualDraftContent,
  otherAttemptDrafts,
  readGradingDraft,
  reconcileGradingDraftAiProvenance,
  stripAiProvenanceFromDraft,
  submissionAttemptKey,
  writeGradingDraft,
  type GradingDraft,
  type GradingDraftAiProvenance,
} from '../../lib/gradingDrafts'
import type { AiGradingAttributionInput, AiGradingSuggestion } from '../../lib/aiGradingApi'
import {
  buildProvenanceForInsertFeedback,
  buildProvenanceForUseGrade,
  updateProvenanceAfterFeedbackEdit,
  updateProvenanceAfterGradeEdit,
} from '../../lib/aiGradingAttribution'
import { isPreviousAttempt } from '../shared/AttemptReview'
import { leavesPath, useLeaveGuard } from '../../lib/useLeaveGuard'
import { invalidateRecordQueues } from '../../lib/recordQueueCache'
import type { RubricRating, Submission } from '../../types/api'
import { gradeChoicesFor, gradeFromRubric, normalizeGradingScale, type GradeChoice } from '../../lib/gradingScale'
import { gradeLabel } from '../../lib/glossary'

type CriteriaDraft = Record<number, { rating: RubricRating | null; feedback: string }>
function criteriaFor(submission: Submission): CriteriaDraft {
  return Object.fromEntries(
    (submission.rubric?.criteria || []).map((criterion) => [
      criterion.id,
      { rating: criterion.rating || null, feedback: criterion.feedback || '' },
    ]),
  )
}

/** How long typing settles before the draft is copied to this browser. */
const DRAFT_WRITE_DELAY_MS = 300

/**
 * A review kept in this browser from before the page loaded: put back (it was written on this
 * exact version of this attempt), or set aside because the work changed since, this attempt is no
 * longer the latest, or the learner has submitted again since the draft was written.
 */
export type StoredReviewDraft =
  | { kind: 'restored'; savedAt: number }
  /**
   * `superseded`: the instructor has since edited this same submission, so the stored copy now holds
   * the new review; the set-aside text stays on screen (in memory) to copy for the rest of this view.
   */
  | { kind: 'set_aside'; reason: 'changed' | 'previous_attempt' | 'new_attempt'; draft: GradingDraft; superseded?: boolean }

/** The review a stored draft puts back on this submission: ratings for its current criteria, a grade its scale offers. */
function draftReview(stored: GradingDraft, submission: Submission) {
  const criteria: CriteriaDraft = Object.fromEntries(
    Object.entries(criteriaFor(submission)).map(([id, value]) => [id, stored.criteria[Number(id)] || value]),
  )
  // A grade the rubric picked follows the restored ratings on this submission's scale; one chosen
  // by hand stays only while the scale still offers it.
  if (stored.gradeSource === 'rubric') {
    const suggested = gradeFromRubric(submission.grading_scale, (submission.rubric?.criteria || []).map((criterion) => criteria[criterion.id]?.rating))
    return { feedback: stored.feedback, criteria, selectedGrade: suggested, gradeSource: suggested ? 'rubric' as const : null, overrideReason: stored.overrideReason, aiProvenance: stored.aiProvenance ?? null }
  }
  const keepsGrade = stored.selectedGrade !== null && gradeChoicesFor(submission.grading_scale).includes(stored.selectedGrade)
  return {
    feedback: stored.feedback,
    criteria,
    selectedGrade: keepsGrade ? stored.selectedGrade : null,
    gradeSource: keepsGrade ? 'manual' as const : null,
    overrideReason: stored.overrideReason,
    aiProvenance: stored.aiProvenance ?? null,
  }
}

type DraftReview = ReturnType<typeof draftReview>

function reviewDiffers(submission: Submission, review: DraftReview) {
  return review.selectedGrade !== null ||
    feedbackDraftDiffers(submission, review.feedback, review.criteria) ||
    review.overrideReason.trim() !== (submission.grade_suggestion?.override_reason || '')
}

/**
 * What a freshly loaded review does with this staff member's stored drafts: put back the draft of
 * this exact attempt version, or report one set aside. A draft written on another version never
 * restores by itself: saving it would replace work the instructor hasn't seen (another grader's
 * grade, a learner's edit), and a new attempt starts its own review.
 */
function storedDraftOnLoad(userId: number | null, next: Submission): { review: DraftReview | null; notice: StoredReviewDraft | null } {
  if (!userId) return { review: null, notice: null }
  const previous = isPreviousAttempt(next)
  const own = readGradingDraft(userId, next.id)
  if (own && (previous || own.baseUpdatedAt !== next.updated_at))
    return { review: null, notice: { kind: 'set_aside', reason: previous ? 'previous_attempt' : 'changed', draft: own } }
  if (own) {
    const restored = draftReview(own, next)
    if (reviewDiffers(next, restored)) return { review: restored, notice: { kind: 'restored', savedAt: own.savedAt } }
    clearGradingDraft(userId, next.id)
  }
  if (previous) return { review: null, notice: null }
  const older = otherAttemptDrafts(userId, submissionAttemptKey(next), next.id).sort((a, b) => b.savedAt - a.savedAt)[0]
  return { review: null, notice: older ? { kind: 'set_aside', reason: 'new_attempt', draft: older } : null }
}

/** The single web grading writer. A conflict never discards or silently resubmits a draft. */
export function useSubmissionReview(
  submissionId: number,
  onSaved?: (submission: Submission) => void,
  /** Which navigations replace this review; an inline review also goes when its selection param changes. */
  leaves: Parameters<typeof useLeaveGuard>[0]['blocks'] = leavesPath,
) {
  const confirm = useConfirm()
  const toast = useToast()
  // Drafts are kept per signed-in staff member. Another account in place reloads the review (the
  // protected shell also remounts by viewer), so one person's draft never lands under another's key.
  const staffId = useAuthContext().user?.id ?? null
  const generation = useRef(0)
  // Independent generation for silent background refreshes so they never invalidate an active grade save.
  const quietGeneration = useRef(0)
  const saving = useRef(false)
  // Counts saved grades, so a GitHub refresh that started before one can tell it is out of date.
  const saves = useRef(0)
  const [submission, setSubmission] = useState<Submission | null>(null)
  const [feedback, setFeedbackState] = useState('')
  const [criteria, setCriteria] = useState<CriteriaDraft>({})
  const [selectedGrade, setSelectedGradeState] = useState<GradeChoice | null>(null)
  // Whether the chosen grade came from the rubric ratings. Choosing a grade by hand stops the
  // rubric from changing it again; loading or saving a review starts over.
  const [gradeSource, setGradeSource] = useState<'rubric' | 'manual' | null>(null)
  const [aiProvenance, setAiProvenance] = useState<GradingDraftAiProvenance | null>(null)
  const [aiStaleBlocked, setAiStaleBlocked] = useState(false)
  const [overrideReason, setOverrideReason] = useState('')
  const [loading, setLoading] = useState(true)
  const [grading, setGrading] = useState(false)
  const [noAccess, setNoAccess] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [conflict, setConflict] = useState(false)
  const [storedDraft, setStoredDraft] = useState<StoredReviewDraft | null>(null)
  // The draft as last rendered, for a draft-keeping reload (which runs after an await).
  const draft = useRef({ submission, feedback, criteria, gradeSource, selectedGrade, overrideReason, aiProvenance })
  useEffect(() => {
    draft.current = { submission, feedback, criteria, gradeSource, selectedGrade, overrideReason, aiProvenance }
  })

  const setFeedback = useCallback((value: string | ((current: string) => string)) => {
    setFeedbackState((current) => {
      const next = typeof value === 'function' ? value(current) : value
      setAiProvenance((prov) => updateProvenanceAfterFeedbackEdit(prov, next))
      return next
    })
  }, [])

  const setSelectedGrade = useCallback((value: GradeChoice | null) => {
    setSelectedGradeState(value)
    setGradeSource(value ? 'manual' : null)
    setAiProvenance((prov) => updateProvenanceAfterGradeEdit(prov, value, draft.current.criteria))
  }, [])

  const applyReview = useCallback((review: DraftReview) => {
    setFeedbackState(review.feedback)
    setCriteria(review.criteria)
    setSelectedGradeState(review.selectedGrade)
    setGradeSource(review.gradeSource)
    setOverrideReason(review.overrideReason)
    setAiProvenance(review.aiProvenance)
    setAiStaleBlocked(false)
  }, [])

  const load = useCallback(
    async (preserveDraft = false, quiet = false) => {
      if (quiet && saving.current) return
      const request = quiet ? generation.current : ++generation.current
      const quietRequest = ++quietGeneration.current
      const saveGen = saves.current
      const isCurrent = () =>
        quiet
          ? request === generation.current &&
            quietRequest === quietGeneration.current &&
            !saving.current &&
            saves.current === saveGen
          : request === generation.current
      if (!quiet) {
        setLoading(true)
        setError(null)
      }
      try {
        if (!Number.isInteger(submissionId) || submissionId <= 0)
          throw new Error('This submission link is invalid.')
        const result = await api.getSubmission(submissionId)
        if (!isCurrent()) return
        if (quiet && (!result || !result.data || result.error || result.fromCache)) return
        setNoAccess(unavailableResponse(result))
        if (unavailableResponse(result)) { setSubmission(null); return }
        if (!result.data || result.error || result.fromCache)
          throw new Error(result.error || 'Could not load submission details.')
        const next = result.data.submission
        setSubmission(next)
        if (!preserveDraft) {
          setFeedbackState(next.feedback || '')
          setCriteria(criteriaFor(next))
          setSelectedGradeState(null)
          setGradeSource(null)
          setOverrideReason(next.grade_suggestion?.override_reason || '')
          setAiProvenance(null)
          setAiStaleBlocked(false)
          const stored = storedDraftOnLoad(staffId, next)
          if (stored.review) applyReview(stored.review)
          setStoredDraft(stored.notice)
        } else {
          const kept = draft.current
          const merged: CriteriaDraft = Object.fromEntries(
            Object.entries(criteriaFor(next)).map(([id, value]) => [id, kept.criteria[Number(id)] || value]),
          )
          setCriteria(merged)
          // A grade the rubric picked follows the merged ratings on the saved record's scale; a grade
          // chosen by hand stays unless that scale no longer offers it (then the reviewer picks again).
          if (kept.gradeSource === 'rubric') {
            const suggested = gradeFromRubric(next.grading_scale, (next.rubric?.criteria || []).map((criterion) => merged[criterion.id]?.rating))
            setSelectedGradeState(suggested)
            setGradeSource(suggested ? 'rubric' : null)
          } else if (kept.selectedGrade && !gradeChoicesFor(next.grading_scale).includes(kept.selectedGrade)) {
            setSelectedGradeState(null)
            setGradeSource(null)
          }
        }
        setConflict(false)
      } catch (cause) {
        if (!quiet && request === generation.current)
          setError(cause instanceof Error ? cause.message : 'Could not load submission details.')
      } finally {
        if (!quiet && request === generation.current) setLoading(false)
      }
    },
    [submissionId, applyReview, staffId],
  )

  useEffect(() => {
    setSubmission(null)
    setStoredDraft(null)
    setSelectedGradeState(null)
    setGradeSource(null)
    setOverrideReason('')
    setAiProvenance(null)
    setAiStaleBlocked(false)
    saving.current = false
    void load()
    return () => {
      generation.current += 1
      quietGeneration.current += 1
    }
  }, [load])

  // Every way out (links, browser Back, a query change that swaps the review) asks first.
  // A chosen grade is a draft too: Save is the only way to keep it (UX-1).
  const dirty =
    selectedGrade !== null ||
    feedbackDraftDiffers(submission, feedback, criteria) ||
    overrideReason.trim() !== (submission?.grade_suggestion?.override_reason || '')
  const guard = useLeaveGuard({
    dirty,
    blocks: leaves,
    // A grade in flight is neither saved nor safe to abandon.
    confirm: async () => !saving.current && (await confirm(DISCARD_DRAFT_CONFIRMATION)),
    // Discarded: the copy in this browser goes too, so a reload doesn't bring it back.
    onDiscard: () => forgetStoredDraft(),
  })
  // A confirmed leave only holds the answer; the stored draft goes in onDiscard, once a leave from a
  // dirty review actually happens. A clean review (say, one showing a set-aside draft) keeps it.
  const confirmLeave = async () => !saving.current && (await guard.confirmLeave())

  // While the review differs from what is saved, keep a copy in this browser (reload, closed tab,
  // crash). Only the latest attempt is kept: an earlier one can't be graded.
  const pendingWrite = useRef<{ timer: number; run: () => void } | null>(null)
  const [persistTick, setPersistTick] = useState(0)
  const cancelPendingWrite = useCallback(() => {
    if (pendingWrite.current) window.clearTimeout(pendingWrite.current.timer)
    pendingWrite.current = null
  }, [])
  /** Drops the stored copy of this review (saved or discarded) and any write still waiting. */
  function forgetStoredDraft() {
    cancelPendingWrite()
    if (staffId && submission) clearGradingDraft(staffId, submission.id)
  }
  /** Writes a draft still waiting for typing to settle, before the review stops keeping one. */
  const flushPendingWrite = useCallback(() => {
    const pending = pendingWrite.current
    if (!pending) return
    window.clearTimeout(pending.timer)
    pending.run()
  }, [])
  // A draft set aside on this very submission stays stored until the instructor deals with it, or
  // until they start a new review here: the first edit supersedes it (the stored copy becomes the
  // new review), and the set-aside text stays on screen to copy.
  const setAsideHere = storedDraft?.kind === 'set_aside' && storedDraft.draft.submissionId === submission?.id
  const keepsSetAside = setAsideHere && !(storedDraft.kind === 'set_aside' && storedDraft.superseded)
  useEffect(() => {
    if (dirty && keepsSetAside) setStoredDraft((current) => (current?.kind === 'set_aside' ? { ...current, superseded: true } : current))
  }, [dirty, keepsSetAside])
  // A restored draft that is back to what is saved is no longer a restored draft.
  useEffect(() => {
    if (!dirty && !loading) setStoredDraft((current) => (current?.kind === 'restored' ? null : current))
  }, [dirty, loading])
  useEffect(() => {
    if (!staffId || !submission || loading || submission.id !== submissionId || isPreviousAttempt(submission)) return
    if (!dirty) {
      if (!keepsSetAside) clearGradingDraft(staffId, submission.id)
      return
    }
    const draftToKeep = {
      submissionId: submission.id,
      baseUpdatedAt: submission.updated_at,
      attemptKey: submissionAttemptKey(submission),
      attemptNumber: submission.num_submissions ?? null,
      feedback,
      criteria,
      selectedGrade,
      gradeSource,
      overrideReason,
      ...(aiProvenance ? { aiProvenance } : {}),
    }
    // A sign-out before the timer fires cancels this write (gradingDraftGeneration).
    const scheduledIn = gradingDraftGeneration()
    const run = () => {
      pendingWrite.current = null
      writeGradingDraft(staffId, draftToKeep, scheduledIn)
    }
    pendingWrite.current = { timer: window.setTimeout(run, DRAFT_WRITE_DELAY_MS), run }
    return cancelPendingWrite
  }, [staffId, submission, submissionId, loading, dirty, keepsSetAside, feedback, criteria, selectedGrade, gradeSource, overrideReason, aiProvenance, persistTick, cancelPendingWrite])
  // Closing or reloading the tab writes a draft still waiting for typing to settle.
  useEffect(() => {
    window.addEventListener('pagehide', flushPendingWrite)
    return () => window.removeEventListener('pagehide', flushPendingWrite)
  }, [flushPendingWrite])

  /** Puts the review back to what is saved, after the usual discard question, and forgets the stored draft. */
  async function discardRestoredDraft() {
    if (!submission || saving.current || !(await confirm(DISCARD_DRAFT_CONFIRMATION))) return
    forgetStoredDraft()
    setFeedbackState(submission.feedback || '')
    setCriteria(criteriaFor(submission))
    setSelectedGradeState(null)
    setGradeSource(null)
    setOverrideReason(submission.grade_suggestion?.override_reason || '')
    setAiProvenance(null)
    setAiStaleBlocked(false)
    setStoredDraft(null)
  }
  /**
   * Deletes a set-aside draft from this browser. Once a new review here has superseded it, the
   * stored copy is that new review, so only the notice goes.
   */
  async function discardSetAsideDraft() {
    if (storedDraft?.kind !== 'set_aside' || !staffId) return
    if (!storedDraft.superseded) {
      if (!(await confirm(DISCARD_SET_ASIDE_DRAFT_CONFIRMATION))) return
      clearGradingDraft(staffId, storedDraft.draft.submissionId)
    }
    setStoredDraft(null)
  }
  /**
   * Uses a draft set aside because this submission changed, on the version now on screen: like
   * "Reload saved version — keep draft" after a conflict, the instructor has seen the newer work.
   */
  function restoreSetAsideDraft() {
    if (!submission || storedDraft?.kind !== 'set_aside' || storedDraft.reason !== 'changed' || storedDraft.superseded || dirty ||
      saving.current || conflict || isPreviousAttempt(submission)) return
    applyReview(draftReview(storedDraft.draft, submission))
    setStoredDraft({ kind: 'restored', savedAt: storedDraft.draft.savedAt })
  }

  // The Redo message goes as soon as there is feedback to send.
  useEffect(() => {
    if (!isBlankFeedback(feedback)) setError((current) => (current === REDO_NEEDS_FEEDBACK ? null : current))
  }, [feedback])

  const unratedCriteria = (submission?.rubric?.criteria || []).filter((criterion) => !criteria[criterion.id]?.rating)
  const gradingScale = normalizeGradingScale(submission?.grading_scale)
  /** Rate one rubric criterion; until a grade is chosen by hand, the rubric picks the matching grade. */
  function rateCriterion(criterionId: number, rating: RubricRating) {
    const next = { ...criteria, [criterionId]: { rating, feedback: criteria[criterionId]?.feedback || '' } }
    setCriteria(next)
    if (gradeSource === 'manual' || !submission?.rubric) {
      setAiProvenance((prov) => updateProvenanceAfterGradeEdit(prov, selectedGrade, next))
      return
    }
    const suggested = gradeFromRubric(gradingScale, submission.rubric.criteria.map((criterion) => next[criterion.id]?.rating))
    setSelectedGradeState(suggested)
    setGradeSource(suggested ? 'rubric' : null)
    setAiProvenance((prov) => updateProvenanceAfterGradeEdit(prov, suggested, next))
  }

  /** Applies an AI-suggested grade and every verified rubric rating into the editable draft. */
  const applyAiGrade = useCallback(
    (aiSuggestion: AiGradingSuggestion, options: { staleConfirmed?: boolean } = {}) => {
      if (!submission || !aiSuggestion.recommended_grade) return
      const allowedGrades = gradeChoicesFor(submission.grading_scale)
      if (!allowedGrades.includes(aiSuggestion.recommended_grade)) return
      const nextCriteria: CriteriaDraft = { ...draft.current.criteria }
      const appliedAiRatings: Record<number, RubricRating> = {}
      for (const entry of aiSuggestion.criterion_ratings) {
        if (entry.criterion_id in nextCriteria || submission.rubric?.criteria.some((c) => c.id === entry.criterion_id)) {
          nextCriteria[entry.criterion_id] = {
            rating: entry.rating,
            feedback: nextCriteria[entry.criterion_id]?.feedback || '',
          }
          appliedAiRatings[entry.criterion_id] = entry.rating
        }
      }
      setCriteria(nextCriteria)
      setSelectedGradeState(aiSuggestion.recommended_grade)
      setGradeSource('manual')
      setAiProvenance((current) =>
        buildProvenanceForUseGrade(aiSuggestion, current, { ...options, appliedAiRatings }),
      )
      setAiStaleBlocked(false)
      setError((current) =>
        current === REDO_NEEDS_FEEDBACK && aiSuggestion.recommended_grade !== 'R' ? null : current,
      )
    },
    [submission],
  )

  /** Inserts or appends AI-suggested draft feedback independently of grade selection. */
  const applyAiFeedback = useCallback(
    (
      aiSuggestion: AiGradingSuggestion,
      nextFeedback: string,
      options: { staleConfirmed?: boolean; insertedText?: string; previousFeedback?: string } = {},
    ) => {
      const previousFeedback = options.previousFeedback ?? draft.current.feedback
      setFeedbackState(nextFeedback)
      setAiProvenance((current) =>
        buildProvenanceForInsertFeedback(aiSuggestion, current, nextFeedback, {
          ...options,
          previousFeedback,
        }),
      )
      setAiStaleBlocked(false)
    },
    [],
  )

  /**
   * Dismisses an AI suggestion and cleanly reverts any untouched AI-applied grade, rubric ratings,
   * and inserted AI feedback span while preserving every independent manual edit.
   */
  const markAiDismissed = useCallback(
    (aiSuggestion: AiGradingSuggestion) => {
      const currentDraft = draft.current
      const currentSubmission = currentDraft.submission
      if (currentSubmission && currentDraft.aiProvenance?.suggestionId === aiSuggestion.id) {
        const synthetic: GradingDraft = {
          savedAt: Date.now(),
          submissionId: currentSubmission.id,
          baseUpdatedAt: currentSubmission.updated_at,
          attemptKey: submissionAttemptKey(currentSubmission),
          attemptNumber: currentSubmission.num_submissions ?? null,
          feedback: currentDraft.feedback,
          criteria: currentDraft.criteria,
          selectedGrade: currentDraft.selectedGrade,
          gradeSource: currentDraft.gradeSource,
          overrideReason: currentDraft.overrideReason,
          aiProvenance: currentDraft.aiProvenance,
        }
        const { draft: stripped } = stripAiProvenanceFromDraft(synthetic)
        setFeedbackState(stripped.feedback)
        setCriteria(stripped.criteria)
        setSelectedGradeState(stripped.selectedGrade)
        setGradeSource(stripped.gradeSource)
        if (staffId && !hasManualDraftContent(stripped)) {
          clearGradingDraft(staffId, currentSubmission.id)
        }
      }
      setAiProvenance(null)
      setAiStaleBlocked(false)
    },
    [staffId],
  )

  /** Reconciles restored browser AI provenance against server expiry, suppression, exclusion, or staleness. */
  const reconcileAiState = useCallback(
    (state: { suggestion?: AiGradingSuggestion | null; hiddenReason?: 'suppressed' | 'expired' | null; excluded?: boolean }) => {
      const currentDraft = draft.current
      const currentSubmission = currentDraft.submission
      if (!currentDraft.aiProvenance || !currentSubmission) {
        setAiStaleBlocked(false)
        return
      }
      const synthetic: GradingDraft = {
        savedAt: Date.now(),
        submissionId: currentSubmission.id,
        baseUpdatedAt: currentSubmission.updated_at,
        attemptKey: submissionAttemptKey(currentSubmission),
        attemptNumber: currentSubmission.num_submissions ?? null,
        feedback: currentDraft.feedback,
        criteria: currentDraft.criteria,
        selectedGrade: currentDraft.selectedGrade,
        gradeSource: currentDraft.gradeSource,
        overrideReason: currentDraft.overrideReason,
        aiProvenance: currentDraft.aiProvenance,
      }
      const result = reconcileGradingDraftAiProvenance(synthetic, state)
      setAiStaleBlocked(result.staleBlocked)
      if (!result.stripped) return
      setFeedbackState(result.draft.feedback)
      setCriteria(result.draft.criteria)
      setSelectedGradeState(result.draft.selectedGrade)
      setGradeSource(result.draft.gradeSource)
      setAiProvenance(null)
      if (staffId && !hasManualDraftContent(result.draft)) {
        clearGradingDraft(staffId, currentSubmission.id)
      }
    },
    [staffId],
  )

  async function grade(
    value: string,
    options?: {
      suggestionDecision?: 'accepted' | 'overridden' | 'dismissed'
      suggestionOverrideReason?: string
      aiGradingAttribution?: AiGradingAttributionInput
    },
  ): Promise<'saved' | 'needs_feedback' | 'needs_rubric' | 'not_saved'> {
    if (!submission || loading || conflict || saving.current || isPreviousAttempt(submission))
      return 'not_saved'
    const rubricCriteria = submission.rubric?.criteria || []
    const redo = value === 'R'
    // A redo needs written feedback so the student knows what to change; rubric ratings stay optional (U-0.4).
    if (redo && isBlankFeedback(feedback)) {
      setError(REDO_NEEDS_FEEDBACK)
      return 'needs_feedback'
    }
    if (!redo && unratedCriteria.length) return 'needs_rubric'
    // A redo may leave criteria unrated, but a comment needs a rating to be stored.
    if (redo && rubricCriteria.some((criterion) => !criteria[criterion.id]?.rating && criteria[criterion.id]?.feedback.trim())) {
      setError('Rate the criteria you commented on, or clear those comments, before requesting a redo.')
      return 'not_saved'
    }
    const ratedCriteria = rubricCriteria
      .filter((criterion) => criteria[criterion.id]?.rating)
      .map((criterion) => ({
        rubric_criterion_id: criterion.id,
        rating: criteria[criterion.id].rating!,
        feedback: criteria[criterion.id].feedback,
      }))
    const includeOverrideReason = options !== undefined && 'suggestionOverrideReason' in options && options.suggestionOverrideReason !== undefined
    const trimmedOverrideReason = includeOverrideReason ? options.suggestionOverrideReason!.trim() : undefined
    setError(null)
    quietGeneration.current += 1
    saving.current = true
    setGrading(true)
    const request = generation.current
    try {
      const result = await api.gradeSubmission(submission.id, {
        grade: value,
        feedback,
        base_submission_updated_at: submission.updated_at,
        // No ratings on a redo: omit the field so the server keeps any earlier evidence.
        criterion_results: ratedCriteria.length || !redo ? ratedCriteria : undefined,
        ...(options?.suggestionDecision ? { suggestion_decision: options.suggestionDecision } : {}),
        ...(includeOverrideReason ? { suggestion_override_reason: trimmedOverrideReason } : {}),
        ...(options?.aiGradingAttribution ? { ai_grading_attribution: options.aiGradingAttribution } : {}),
      })
      if (request !== generation.current) return 'not_saved'
      if (!result.data || result.error) {
        setError(result.error || 'Could not save this grade.')
        if (result.latestSubmissionId && result.latestSubmissionId !== submission.id) {
          // This attempt is no longer gradable and stops keeping a draft: write the latest typing first.
          flushPendingWrite()
          setSubmission({ ...submission, latest_submission_id: result.latestSubmissionId })
        } else if (result.status === 409) setConflict(true)
        return 'not_saved'
      }
      saves.current += 1
      // Saved: the stored draft goes before onSaved can move on to another review.
      forgetStoredDraft()
      setStoredDraft(null)
      setSubmission(result.data.submission)
      setFeedbackState(result.data.submission.feedback || '')
      setCriteria(criteriaFor(result.data.submission))
      setSelectedGradeState(null)
      setGradeSource(null)
      setOverrideReason(result.data.submission.grade_suggestion?.override_reason || '')
      setAiProvenance(null)
      setAiStaleBlocked(false)
      const saved = result.data.submission
      const delivery = saved.github_issue_delivery
      const pendingIssue = delivery?.status === 'pending' && delivery.updated_at !== submission.github_issue_delivery?.updated_at
      if (pendingIssue && value === 'R' && delivery.action === 'open_or_comment')
        toast.success('Redo saved · GitHub issue queued')
      else if (pendingIssue && value !== 'R' && delivery.action === 'close')
        toast.success('Grade saved · GitHub issue will close')
      else
        toast.success(saved.user_name ? `Saved ${gradeLabel(value)} for ${saved.user_name}` : `Saved ${gradeLabel(value)}`)
      // Saved: Save and next may navigate before the clean draft renders.
      guard.release()
      // Every queue that listed this submission is out of date; the next record asks again.
      invalidateRecordQueues()
      onSaved?.(result.data.submission)
      return 'saved'
    } catch (cause) {
      if (request === generation.current)
        setError(cause instanceof Error ? cause.message : 'Could not save this grade.')
      return 'not_saved'
    } finally {
      if (request === generation.current) {
        saving.current = false
        setGrading(false)
      }
    }
  }

  return {
    noAccess,
    submission,
    setSubmission,
    feedback,
    setFeedback,
    criteria,
    setCriteria,
    unratedCriteria,
    selectedGrade,
    setSelectedGrade,
    /** True while the chosen grade is the one the rubric ratings point to. */
    gradeFromRubric: gradeSource === 'rubric' && selectedGrade !== null,
    rateCriterion,
    gradingScale,
    overrideReason,
    setOverrideReason,
    aiProvenance,
    aiStaleBlocked,
    applyAiGrade,
    applyAiFeedback,
    markAiDismissed,
    reconcileAiState,
    loading,
    grading,
    error,
    setError,
    conflict,
    load,
    confirmLeave,
    keepGuarding: () => {
      guard.rearm()
      // The leave didn't happen: keep the draft in this browser again.
      setPersistTick((tick) => tick + 1)
    },
    /** True while the review differs from what is saved. */
    dirty,
    /** A draft from this browser that was put back or set aside on load. */
    storedDraft,
    discardRestoredDraft,
    discardSetAsideDraft,
    restoreSetAsideDraft,
    dismissStoredDraftNotice: () => setStoredDraft((current) => (current?.kind === 'restored' ? null : current)),
    grade,
    /** How many grades this review has saved; compare before and after an async refresh. */
    saveGeneration: () => saves.current,
  }
}
