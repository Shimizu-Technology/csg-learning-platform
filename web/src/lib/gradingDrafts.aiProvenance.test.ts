// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { AI_GRADING_GENERATE_TIMEOUT_MS, api, setAuthTokenGetter } from './api'
import type { AiGradingSuggestion } from './aiGradingApi'
import {
  buildProvenanceForDismiss,
  buildProvenanceForInsertFeedback,
  buildProvenanceForUseGrade,
  computeAiGradingAttribution,
  updateProvenanceAfterFeedbackEdit,
  updateProvenanceAfterGradeEdit,
} from './aiGradingAttribution'
import {
  clearGradingDrafts,
  gradingDraftGeneration,
  gradingDraftKey,
  readGradingDraft,
  reconcileGradingDraftAiProvenance,
  resetGradingDraftViewerForTests,
  setGradingDraftViewer,
  stripAiProvenanceFromDraft,
  writeGradingDraft,
  type GradingDraft,
  type GradingDraftAiProvenance,
} from './gradingDrafts'
import { signOutViewer } from './signOutViewer'

function makeSuggestion(overrides: Partial<AiGradingSuggestion> = {}): AiGradingSuggestion {
  return {
    id: 701,
    submission_id: 42,
    attempt_number: 1,
    status: 'ready',
    safe_reason: null,
    stale: false,
    stale_reasons: [],
    recommended_grade: 'B',
    draft_feedback: 'Your loop handles the standard cases well. Add a boundary check for zero.',
    criterion_ratings: [
      {
        criterion_id: 10,
        criterion_title: 'Correctness',
        rating: 'meets',
        evidence_kind: 'written_answer',
        quotes: [
          {
            segment_id: 'written_answer',
            segment_label: 'Written answer',
            quote: 'if (price < 12) return 8',
            start: 0,
            end: 24,
          },
        ],
      },
      {
        criterion_id: 11,
        criterion_title: 'Edge cases',
        rating: 'developing',
        evidence_kind: 'written_answer',
        quotes: [
          {
            segment_id: 'written_answer',
            segment_label: 'Written answer',
            quote: 'else return 15',
            start: 25,
            end: 39,
          },
        ],
      },
    ],
    validated_claims: [],
    evidence_segments: [],
    validation_outcome: null,
    exercise_config_version: 3,
    model: 'claude-sonnet',
    prompt_version: 'v1',
    teaching_guide_version: 'tg-1',
    content_expires_at: '2026-12-20T00:00:00Z',
    created_at: '2026-12-06T00:00:00Z',
    updated_at: '2026-12-06T00:00:00Z',
    ...overrides,
  }
}

function makeDraft(overrides: Partial<GradingDraft> = {}): GradingDraft {
  return {
    savedAt: Date.parse('2026-12-06T12:00:00Z'),
    submissionId: 42,
    baseUpdatedAt: '2026-12-06T00:00:00.000000Z',
    attemptKey: 'e1:8',
    attemptNumber: 1,
    feedback: 'Your loop handles the standard cases well. Add a boundary check for zero.',
    criteria: {
      10: { rating: 'meets', feedback: '' },
      11: { rating: 'developing', feedback: '' },
    },
    selectedGrade: 'B',
    gradeSource: 'manual',
    overrideReason: '',
    aiProvenance: null,
    ...overrides,
  }
}

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  setAuthTokenGetter(async () => null)
  resetGradingDraftViewerForTests()
  window.localStorage.clear()
  vi.restoreAllMocks()
})

describe('AI grading API timeout and error parsing', () => {
  it('overrides default 12s timeout with 45s timeout on generateAiGradingSuggestion and does not retry POST', async () => {
    expect(AI_GRADING_GENERATE_TIMEOUT_MS).toBe(45_000)
    vi.useFakeTimers()
    setAuthTokenGetter(async () => 'token-123')

    const fetchMock = vi.fn((_url: string, init?: RequestInit) => {
      return new Promise<Response>((_resolve, reject) => {
        init?.signal?.addEventListener('abort', () => {
          reject(new DOMException('The operation was aborted.', 'AbortError'))
        })
      })
    })
    vi.stubGlobal('fetch', fetchMock)

    const promise = api.generateAiGradingSuggestion(42, {
      screened_payload_reviewed: true,
      screened_payload_digest: 'sha256:abc',
    })

    // Still pending well past the default 12s REQUEST_TIMEOUT_MS.
    await vi.advanceTimersByTimeAsync(15_000)
    expect(fetchMock).toHaveBeenCalledTimes(1)
    let settled = false
    void promise.then(() => {
      settled = true
    })
    await vi.advanceTimersByTimeAsync(25_000)
    expect(settled).toBe(false)

    // Aborts cleanly at 45s without retrying POST.
    await vi.advanceTimersByTimeAsync(5_500)
    const result = await promise
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(result.errorKind).toBe('timeout')
    expect(result.data).toBeNull()
  })

  it('parses 429 budget denial code, resets_at, and throttle_scope from response body and headers', async () => {
    setAuthTokenGetter(async () => 'token-123')
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue(
        new Response(
          JSON.stringify({
            error: 'AI grading limit reached; try again later',
            code: 'budget_exceeded',
            resets_at: '2026-12-07T14:00:00Z',
            throttle_scope: 'school_minute',
            retry_after: 120,
          }),
          {
            status: 429,
            headers: {
              'Content-Type': 'application/json',
              'Retry-After': '120',
              'X-AI-Grading-Reason': 'budget_exceeded',
              'X-AI-Grading-Reset-At': '2026-12-07T14:00:00Z',
              'X-AI-Grading-Throttle-Scope': 'school_minute',
            },
          },
        ),
      ),
    )

    const result = await api.generateAiGradingSuggestion(42, {
      screened_payload_reviewed: true,
      screened_payload_digest: 'sha256:abc',
    })
    expect(result.status).toBe(429)
    expect(result.errorCode).toBe('budget_exceeded')
    expect(result.resetsAt).toBe('2026-12-07T14:00:00Z')
    expect(result.throttleScope).toBe('school_minute')
    expect(result.retryAfter).toBe(120)
  })
})

describe('AI grading browser draft provenance, expiry, staleness, and sign-out', () => {
  it('persists AI provenance across reloads and rejects corrupted provenance shapes', () => {
    const suggestion = makeSuggestion()
    const prov = buildProvenanceForInsertFeedback(
      suggestion,
      buildProvenanceForUseGrade(suggestion, null),
      suggestion.draft_feedback!,
    )
    const now = Date.parse('2026-12-06T12:00:00Z')
    expect(writeGradingDraft(7, makeDraft({ aiProvenance: prov }), undefined, now)).toBe(true)

    const restored = readGradingDraft(7, 42, now + 60_000)
    expect(restored?.aiProvenance).toEqual(prov)

    // Corrupted provenance drops the invalid draft safely.
    window.localStorage.setItem(
      gradingDraftKey(7, 42),
      JSON.stringify({
        ...makeDraft(),
        savedAt: now,
        aiProvenance: { suggestionId: -1, gradeSource: 'bad' },
      }),
    )
    expect(readGradingDraft(7, 42, now + 60_000)).toBeNull()
  })

  it('clears AI provenance drafts synchronously on sign-out and viewer change', async () => {
    const suggestion = makeSuggestion()
    const prov = buildProvenanceForUseGrade(suggestion, null)
    const now = Date.parse('2026-12-06T12:00:00Z')
    setGradingDraftViewer(7)
    expect(writeGradingDraft(7, makeDraft({ aiProvenance: prov }), undefined, now)).toBe(true)
    const beforeSignOutGen = gradingDraftGeneration()

    const clerkSignOut = vi.fn(async () =>
      Object.keys(window.localStorage).filter((key) => key.startsWith('csg:grading-draft:')),
    )
    await signOutViewer(clerkSignOut)

    await expect(clerkSignOut.mock.results[0].value).resolves.toEqual([])
    expect(readGradingDraft(7, 42, now)).toBeNull()
    expect(writeGradingDraft(7, makeDraft({ aiProvenance: prov }), beforeSignOutGen, now)).toBe(false)

    // clearGradingDrafts alias also removes every stored AI provenance draft.
    setGradingDraftViewer(9)
    expect(writeGradingDraft(9, makeDraft({ aiProvenance: prov }), undefined, now)).toBe(true)
    clearGradingDrafts()
    expect(readGradingDraft(9, 42, now)).toBeNull()
  })

  it('strips expired AI-adopted content on read while keeping independent manual edits', () => {
    const suggestion = makeSuggestion({ content_expires_at: '2026-12-06T13:00:00Z' })
    const prov: GradingDraftAiProvenance = {
      ...buildProvenanceForUseGrade(suggestion, null),
      feedbackSource: 'unused',
      appliedAiFeedback: null,
    }
    const writeTime = Date.parse('2026-12-06T12:00:00Z')
    const afterExpiry = Date.parse('2026-12-06T13:05:00Z')

    // Manual feedback + manual criterion comment should survive; AI-adopted grade & untouched ratings are stripped.
    writeGradingDraft(
      7,
      makeDraft({
        feedback: 'Independent manual note from instructor.',
        criteria: {
          10: { rating: 'meets', feedback: 'Manual rubric note stays.' },
          11: { rating: 'developing', feedback: '' },
        },
        selectedGrade: 'B',
        aiProvenance: prov,
      }),
      undefined,
      writeTime,
    )

    const restored = readGradingDraft(7, 42, afterExpiry)
    expect(restored).not.toBeNull()
    expect(restored?.aiProvenance).toBeNull()
    expect(restored?.selectedGrade).toBeNull()
    expect(restored?.criteria[10]).toEqual({ rating: 'meets', feedback: 'Manual rubric note stays.' })
    expect(restored?.criteria[11]).toEqual({ rating: null, feedback: '' })
    expect(restored?.feedback).toBe('Independent manual note from instructor.')
  })

  it('drops an expired draft completely when it had only AI-adopted content and no manual edits', () => {
    const suggestion = makeSuggestion({ content_expires_at: '2026-12-06T13:00:00Z' })
    const prov = buildProvenanceForInsertFeedback(
      suggestion,
      buildProvenanceForUseGrade(suggestion, null),
      suggestion.draft_feedback!,
    )
    const writeTime = Date.parse('2026-12-06T12:00:00Z')
    const afterExpiry = Date.parse('2026-12-06T13:05:00Z')

    writeGradingDraft(7, makeDraft({ aiProvenance: prov }), undefined, writeTime)
    expect(readGradingDraft(7, 42, afterExpiry)).toBeNull()
    expect(window.localStorage.getItem(gradingDraftKey(7, 42))).toBeNull()
  })

  it('strips unconfirmed stale AI content on rehydration without deleting independent manual edits', () => {
    const suggestion = makeSuggestion({
      stale: true,
      stale_reasons: ['fingerprint_changed'],
    })
    const prov: GradingDraftAiProvenance = {
      ...buildProvenanceForUseGrade(suggestion, null),
      feedbackSource: 'unused',
      appliedAiFeedback: null,
      staleConfirmed: false,
    }
    const stored = makeDraft({
      feedback: 'Manual note kept intact.',
      selectedGrade: 'B',
      criteria: {
        10: { rating: 'meets', feedback: '' },
        11: { rating: 'developing', feedback: '' },
      },
      aiProvenance: prov,
    })

    const reconciled = reconcileGradingDraftAiProvenance(stored, {
      suggestion,
      now: Date.parse('2026-12-06T12:00:00Z'),
    })
    expect(reconciled.staleBlocked).toBe(true)
    expect(reconciled.stripped).toBe(true)
    expect(reconciled.draft.aiProvenance).toBeNull()
    expect(reconciled.draft.selectedGrade).toBeNull()
    expect(reconciled.draft.criteria[10].rating).toBeNull()
    expect(reconciled.draft.criteria[11].rating).toBeNull()
    expect(reconciled.draft.feedback).toBe('Manual note kept intact.')

    // Once stale content is explicitly confirmed, it is not blocked or stripped.
    const confirmedReconciled = reconcileGradingDraftAiProvenance(
      makeDraft({ aiProvenance: { ...prov, staleConfirmed: true } }),
      { suggestion, now: Date.parse('2026-12-06T12:00:00Z') },
    )
    expect(confirmedReconciled.staleBlocked).toBe(false)
    expect(confirmedReconciled.stripped).toBe(false)
    expect(confirmedReconciled.draft.selectedGrade).toBe('B')
  })

  it('strips AI content on exclusion or suppression while preserving manually edited grade/feedback', () => {
    const suggestion = makeSuggestion()
    const editedProv = updateProvenanceAfterFeedbackEdit(
      updateProvenanceAfterGradeEdit(
        buildProvenanceForInsertFeedback(
          suggestion,
          buildProvenanceForUseGrade(suggestion, null),
          suggestion.draft_feedback!,
        ),
        'A',
        { 10: { rating: 'exceeds', feedback: '' }, 11: { rating: 'meets', feedback: '' } },
      ),
      'Instructor rewrote the entire feedback manually.',
    )

    const stored = makeDraft({
      selectedGrade: 'A',
      feedback: 'Instructor rewrote the entire feedback manually.',
      criteria: { 10: { rating: 'exceeds', feedback: '' }, 11: { rating: 'meets', feedback: '' } },
      aiProvenance: editedProv,
    })

    const { draft, stripped } = stripAiProvenanceFromDraft(stored)
    expect(stripped).toBe(true)
    expect(draft.aiProvenance).toBeNull()
    expect(draft.selectedGrade).toBe('A')
    expect(draft.feedback).toBe('Instructor rewrote the entire feedback manually.')
    expect(draft.criteria[10].rating).toBe('exceeds')
  })

  it('strips appended AI feedback cleanly on expiry or exclusion while preserving the manual prefix', () => {
    const suggestion = makeSuggestion({ content_expires_at: '2026-12-06T13:00:00Z' })
    const manualPrefix = 'Great job naming your helper functions.'
    const appendedFeedback = `${manualPrefix}\n\n${suggestion.draft_feedback!}`
    const prov = buildProvenanceForInsertFeedback(suggestion, null, appendedFeedback, {
      insertedText: suggestion.draft_feedback!,
      previousFeedback: manualPrefix,
    })
    expect(prov.feedbackSource).toBe('ai_edited')
    expect(prov.insertedAiFeedback).toBe(suggestion.draft_feedback)
    expect(prov.manualFeedbackPrefix).toBe(manualPrefix)

    const writeTime = Date.parse('2026-12-06T12:00:00Z')
    const afterExpiry = Date.parse('2026-12-06T13:05:00Z')
    writeGradingDraft(
      7,
      makeDraft({
        selectedGrade: null,
        gradeSource: null,
        criteria: { 10: { rating: null, feedback: '' }, 11: { rating: null, feedback: '' } },
        feedback: appendedFeedback,
        aiProvenance: prov,
      }),
      undefined,
      writeTime,
    )

    const restored = readGradingDraft(7, 42, afterExpiry)
    expect(restored).not.toBeNull()
    expect(restored?.aiProvenance).toBeNull()
    expect(restored?.feedback).toBe(manualPrefix)
  })

  it('strips pre-edited inserted AI feedback cleanly (standalone and appended)', () => {
    const suggestion = makeSuggestion()
    const preEditedText = 'Your loop handles the standard cases well. Please also check zero and negatives.'

    // Standalone pre-edited AI feedback strips to empty string.
    const standaloneProv = buildProvenanceForInsertFeedback(suggestion, null, preEditedText, {
      insertedText: preEditedText,
      previousFeedback: '',
    })
    expect(standaloneProv.feedbackSource).toBe('ai_edited')
    expect(standaloneProv.insertedAiFeedback).toBe(preEditedText)

    const standaloneStripped = stripAiProvenanceFromDraft(
      makeDraft({
        selectedGrade: null,
        gradeSource: null,
        criteria: { 10: { rating: null, feedback: '' }, 11: { rating: null, feedback: '' } },
        feedback: preEditedText,
        aiProvenance: standaloneProv,
      }),
    )
    expect(standaloneStripped.stripped).toBe(true)
    expect(standaloneStripped.draft.feedback).toBe('')
    expect(standaloneStripped.draft.aiProvenance).toBeNull()

    // Pre-edited AI feedback appended to a manual prefix strips only the AI span.
    const manualPrefix = 'Checked in office hours.'
    const combined = `${manualPrefix}\n\n${preEditedText}`
    const appendedProv = buildProvenanceForInsertFeedback(suggestion, null, combined, {
      insertedText: preEditedText,
      previousFeedback: manualPrefix,
    })
    const appendedStripped = stripAiProvenanceFromDraft(
      makeDraft({
        selectedGrade: null,
        gradeSource: null,
        criteria: { 10: { rating: null, feedback: '' }, 11: { rating: null, feedback: '' } },
        feedback: combined,
        aiProvenance: appendedProv,
      }),
    )
    expect(appendedStripped.stripped).toBe(true)
    expect(appendedStripped.draft.feedback).toBe(manualPrefix)
  })

  it('strips untouched AI ratings and AI grade when gradeSource is ai_edited while keeping hand-edited ratings', () => {
    const suggestion = makeSuggestion()
    const usedProv = buildProvenanceForUseGrade(suggestion, null)
    expect(usedProv.appliedAiRatings).toEqual({ 10: 'meets', 11: 'developing' })

    // Staff changes criterion 10 by hand to 'exceeds' while leaving grade 'B' and criterion 11 untouched.
    const editedCriteria = {
      10: { rating: 'exceeds' as const, feedback: '' },
      11: { rating: 'developing' as const, feedback: '' },
    }
    const editedProv = updateProvenanceAfterGradeEdit(usedProv, 'B', editedCriteria)
    expect(editedProv?.gradeSource).toBe('ai_edited')

    const { draft, stripped } = stripAiProvenanceFromDraft(
      makeDraft({
        selectedGrade: 'B',
        gradeSource: 'manual',
        criteria: editedCriteria,
        feedback: 'Manual note.',
        aiProvenance: editedProv,
      }),
    )

    expect(stripped).toBe(true)
    expect(draft.aiProvenance).toBeNull()
    expect(draft.selectedGrade).toBeNull()
    expect(draft.gradeSource).toBeNull()
    expect(draft.criteria[10]).toEqual({ rating: 'exceeds', feedback: '' })
    expect(draft.criteria[11]).toEqual({ rating: null, feedback: '' })
    expect(draft.feedback).toBe('Manual note.')
  })
})

describe('AI grading separate grade and feedback attribution', () => {
  it('computes independent grade_disposition and feedback_disposition across all flows', () => {
    const suggestion = makeSuggestion()
    const now = Date.parse('2026-12-06T12:00:00Z')

    // 1. Adopted grade + unused feedback
    const gradeOnly = buildProvenanceForUseGrade(suggestion, null)
    expect(
      computeAiGradingAttribution({
        suggestion,
        provenance: gradeOnly,
        savedGrade: 'B',
        savedCriteria: { 10: { rating: 'meets', feedback: '' }, 11: { rating: 'developing', feedback: '' } },
        savedFeedback: 'My own manual note.',
        now,
      }),
    ).toEqual({
      suggestion_id: 701,
      grade_disposition: 'adopted',
      feedback_disposition: 'unused',
      stale_confirmed: false,
    })

    // 2. Edited rubric criterion (same grade) + adopted feedback
    const both = buildProvenanceForInsertFeedback(suggestion, gradeOnly, suggestion.draft_feedback!)
    expect(
      computeAiGradingAttribution({
        suggestion,
        provenance: both,
        savedGrade: 'B',
        savedCriteria: { 10: { rating: 'exceeds', feedback: '' }, 11: { rating: 'developing', feedback: '' } },
        savedFeedback: suggestion.draft_feedback!,
        now,
      }),
    ).toEqual({
      suggestion_id: 701,
      grade_disposition: 'edited',
      feedback_disposition: 'adopted',
      stale_confirmed: false,
    })

    // 3. Overridden grade + edited feedback
    expect(
      computeAiGradingAttribution({
        suggestion,
        provenance: both,
        savedGrade: 'A',
        savedCriteria: { 10: { rating: 'exceeds', feedback: '' }, 11: { rating: 'meets', feedback: '' } },
        savedFeedback: `${suggestion.draft_feedback!} Great progress.`,
        now,
      }),
    ).toEqual({
      suggestion_id: 701,
      grade_disposition: 'overridden',
      feedback_disposition: 'edited',
      stale_confirmed: false,
    })

    // 4. Unused grade + adopted feedback
    const feedbackOnly = buildProvenanceForInsertFeedback(suggestion, null, suggestion.draft_feedback!)
    expect(
      computeAiGradingAttribution({
        suggestion,
        provenance: feedbackOnly,
        savedGrade: 'A',
        savedCriteria: { 10: { rating: 'exceeds', feedback: '' }, 11: { rating: 'meets', feedback: '' } },
        savedFeedback: suggestion.draft_feedback!,
        now,
      }),
    ).toEqual({
      suggestion_id: 701,
      grade_disposition: 'unused',
      feedback_disposition: 'adopted',
      stale_confirmed: false,
    })

    // 5. Dismissed suggestion omits attribution so save does not double-count the POST /dismiss event
    const dismissed = makeSuggestion({ status: 'dismissed' })
    expect(
      computeAiGradingAttribution({
        suggestion: dismissed,
        provenance: buildProvenanceForDismiss(dismissed, null),
        savedGrade: 'A',
        savedCriteria: {},
        savedFeedback: '',
        now,
      }),
    ).toBeUndefined()
    expect(
      computeAiGradingAttribution({
        suggestion: dismissed,
        provenance: null,
        savedGrade: 'A',
        savedCriteria: {},
        savedFeedback: '',
        now,
      }),
    ).toBeUndefined()

    // 6. Stale suggestion without confirmation is never credited
    const stale = makeSuggestion({ stale: true, stale_reasons: ['fingerprint_changed'] })
    expect(
      computeAiGradingAttribution({
        suggestion: stale,
        provenance: gradeOnly,
        savedGrade: 'B',
        savedCriteria: { 10: { rating: 'meets', feedback: '' }, 11: { rating: 'developing', feedback: '' } },
        savedFeedback: '',
        now,
      }),
    ).toBeUndefined()

    // 7. Stale suggestion with explicit confirmation passes stale_confirmed: true
    expect(
      computeAiGradingAttribution({
        suggestion: stale,
        provenance: buildProvenanceForUseGrade(stale, null, { staleConfirmed: true }),
        savedGrade: 'B',
        savedCriteria: { 10: { rating: 'meets', feedback: '' }, 11: { rating: 'developing', feedback: '' } },
        savedFeedback: '',
        now,
      }),
    ).toEqual({
      suggestion_id: 701,
      grade_disposition: 'adopted',
      feedback_disposition: 'unused',
      stale_confirmed: true,
    })

    // 8. Expired suggestion returns undefined
    expect(
      computeAiGradingAttribution({
        suggestion: makeSuggestion({ content_expires_at: '2026-12-06T11:00:00Z' }),
        provenance: gradeOnly,
        savedGrade: 'B',
        savedCriteria: {},
        savedFeedback: '',
        now,
      }),
    ).toBeUndefined()
  })
})
