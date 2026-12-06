import type { RubricRating } from '../types/api'
import type { AiGradingAttributionInput, AiGradingDisposition, AiGradingSuggestion } from './aiGradingApi'
import type { GradingDraftAiProvenance } from './gradingDrafts'
import type { GradeChoice } from './gradingScale'

export type CriteriaDraftMap = Record<number, { rating: RubricRating | null; feedback: string }>

export function suggestionFingerprintKey(suggestion: AiGradingSuggestion): string {
  return [
    suggestion.id,
    suggestion.attempt_number,
    suggestion.exercise_config_version ?? '',
    suggestion.updated_at ?? suggestion.created_at ?? '',
  ].join(':')
}

export function criteriaMapFromSuggestion(suggestion: AiGradingSuggestion): Record<number, RubricRating> {
  return Object.fromEntries(
    suggestion.criterion_ratings.map((entry) => [entry.criterion_id, entry.rating]),
  )
}

export function buildProvenanceForUseGrade(
  suggestion: AiGradingSuggestion,
  existing: GradingDraftAiProvenance | null,
  options: { staleConfirmed?: boolean; appliedAiRatings?: Record<number, RubricRating> } = {},
): GradingDraftAiProvenance {
  const sameSuggestion = existing?.suggestionId === suggestion.id ? existing : null
  return {
    suggestionId: suggestion.id,
    suggestionExpiresAt: suggestion.content_expires_at,
    suggestionFingerprint: suggestionFingerprintKey(suggestion),
    gradeSource: 'ai_adopted',
    feedbackSource: sameSuggestion?.feedbackSource ?? 'unused',
    staleConfirmed: Boolean(options.staleConfirmed ?? sameSuggestion?.staleConfirmed),
    appliedAiGrade: suggestion.recommended_grade,
    appliedAiFeedback: sameSuggestion?.appliedAiFeedback ?? null,
    ...(sameSuggestion?.insertedAiFeedback !== undefined
      ? { insertedAiFeedback: sameSuggestion.insertedAiFeedback }
      : {}),
    ...(sameSuggestion?.manualFeedbackPrefix !== undefined
      ? { manualFeedbackPrefix: sameSuggestion.manualFeedbackPrefix }
      : {}),
    appliedAiRatings: options.appliedAiRatings ?? criteriaMapFromSuggestion(suggestion),
  }
}

export function buildProvenanceForInsertFeedback(
  suggestion: AiGradingSuggestion,
  existing: GradingDraftAiProvenance | null,
  nextFeedback: string,
  options: { staleConfirmed?: boolean; insertedText?: string; previousFeedback?: string } = {},
): GradingDraftAiProvenance {
  const sameSuggestion = existing?.suggestionId === suggestion.id ? existing : null
  const draftText = suggestion.draft_feedback || ''
  const trimmedDraft = draftText.trim()
  const trimmedNext = nextFeedback.trim()
  const explicitInserted = options.insertedText?.trim()
  const explicitPrefix = options.previousFeedback?.trim()

  let insertedAiFeedback: string | null
  let manualFeedbackPrefix: string | null = explicitPrefix || null

  if (explicitInserted) {
    insertedAiFeedback = explicitInserted
  } else if (explicitPrefix && trimmedNext.startsWith(explicitPrefix)) {
    const suffix = trimmedNext.slice(explicitPrefix.length).trim()
    insertedAiFeedback = suffix || trimmedDraft || null
  } else if (trimmedDraft && trimmedNext.endsWith(trimmedDraft)) {
    insertedAiFeedback = trimmedDraft
    const idx = trimmedNext.lastIndexOf(trimmedDraft)
    const prefix = idx > 0 ? trimmedNext.slice(0, idx).trim() : ''
    manualFeedbackPrefix = prefix || null
  } else {
    insertedAiFeedback = trimmedNext || trimmedDraft || null
  }

  const feedbackSource = trimmedNext === trimmedDraft && trimmedDraft.length > 0 ? 'ai_adopted' : 'ai_edited'
  const existingRatings = sameSuggestion?.appliedAiRatings ?? sameSuggestion?.appliedAiCriteria
  return {
    suggestionId: suggestion.id,
    suggestionExpiresAt: suggestion.content_expires_at,
    suggestionFingerprint: suggestionFingerprintKey(suggestion),
    gradeSource: sameSuggestion?.gradeSource ?? 'unused',
    feedbackSource,
    staleConfirmed: Boolean(options.staleConfirmed ?? sameSuggestion?.staleConfirmed),
    appliedAiGrade: sameSuggestion?.appliedAiGrade ?? null,
    appliedAiFeedback: draftText || null,
    insertedAiFeedback,
    manualFeedbackPrefix,
    ...(existingRatings ? { appliedAiRatings: existingRatings } : {}),
  }
}

export function buildProvenanceForDismiss(
  suggestion: AiGradingSuggestion,
  existing: GradingDraftAiProvenance | null,
): GradingDraftAiProvenance {
  const sameSuggestion = existing?.suggestionId === suggestion.id ? existing : null
  return {
    suggestionId: suggestion.id,
    suggestionExpiresAt: suggestion.content_expires_at,
    suggestionFingerprint: suggestionFingerprintKey(suggestion),
    gradeSource: 'dismissed',
    feedbackSource: 'dismissed',
    staleConfirmed: Boolean(sameSuggestion?.staleConfirmed),
    appliedAiGrade: null,
    appliedAiFeedback: null,
    insertedAiFeedback: null,
    manualFeedbackPrefix: null,
  }
}

export function updateProvenanceAfterGradeEdit(
  provenance: GradingDraftAiProvenance | null,
  nextGrade: GradeChoice | null,
  nextCriteria: CriteriaDraftMap,
): GradingDraftAiProvenance | null {
  if (!provenance) return null
  if (
    provenance.gradeSource !== 'ai_adopted' &&
    provenance.gradeSource !== 'ai_edited' &&
    provenance.gradeSource !== 'ai_overridden'
  ) {
    return provenance
  }

  const appliedRatings = provenance.appliedAiRatings ?? provenance.appliedAiCriteria
  let gradeSource: GradingDraftAiProvenance['gradeSource']
  if (!nextGrade || (provenance.appliedAiGrade && nextGrade !== provenance.appliedAiGrade)) {
    gradeSource = 'ai_overridden'
  } else if (appliedRatings) {
    const allMatch = Object.entries(appliedRatings).every(
      ([idKey, rating]) => nextCriteria[Number(idKey)]?.rating === rating,
    )
    gradeSource = allMatch ? 'ai_adopted' : 'ai_edited'
  } else {
    gradeSource = 'ai_adopted'
  }

  return gradeSource === provenance.gradeSource ? provenance : { ...provenance, gradeSource }
}

export function updateProvenanceAfterFeedbackEdit(
  provenance: GradingDraftAiProvenance | null,
  nextFeedback: string,
): GradingDraftAiProvenance | null {
  if (!provenance) return null
  if (provenance.feedbackSource !== 'ai_adopted' && provenance.feedbackSource !== 'ai_edited') {
    return provenance
  }
  const applied = provenance.appliedAiFeedback?.trim() || ''
  const current = nextFeedback.trim()
  const feedbackSource: GradingDraftAiProvenance['feedbackSource'] =
    applied && current === applied ? 'ai_adopted' : 'ai_edited'
  return feedbackSource === provenance.feedbackSource ? provenance : { ...provenance, feedbackSource }
}

export function computeAiGradingAttribution({
  suggestion,
  provenance,
  savedGrade,
  savedCriteria,
  savedFeedback,
  now = Date.now(),
}: {
  suggestion: AiGradingSuggestion | null | undefined
  provenance: GradingDraftAiProvenance | null | undefined
  savedGrade: string
  savedCriteria: CriteriaDraftMap
  savedFeedback: string
  now?: number
}): AiGradingAttributionInput | undefined {
  if (!suggestion) return undefined
  // Dismissed suggestions already persisted a dismissed/dismissed AiGradingDecisionEvent via POST /dismiss.
  if (!['ready', 'insufficient_evidence', 'validation_failed'].includes(suggestion.status)) {
    return undefined
  }

  if (suggestion.content_expires_at) {
    const expiresAt = Date.parse(suggestion.content_expires_at)
    if (Number.isFinite(expiresAt) && expiresAt <= now) return undefined
  }

  const activeProv = provenance?.suggestionId === suggestion.id ? provenance : null

  if (activeProv?.gradeSource === 'dismissed' && activeProv?.feedbackSource === 'dismissed') {
    return undefined
  }

  // Stale suggestions can never be silently credited; require explicit confirmation.
  if (suggestion.stale && !activeProv?.staleConfirmed) {
    return undefined
  }

  if (suggestion.status === 'validation_failed') {
    return {
      suggestion_id: suggestion.id,
      grade_disposition: 'unused',
      feedback_disposition: 'unused',
      stale_confirmed: Boolean(suggestion.stale && activeProv?.staleConfirmed),
    }
  }

  // Compute grade_disposition independently.
  let gradeDisposition: AiGradingDisposition = 'unused'
  if (suggestion.recommended_grade) {
    const usedGrade =
      activeProv?.gradeSource === 'ai_adopted' ||
      activeProv?.gradeSource === 'ai_edited' ||
      activeProv?.gradeSource === 'ai_overridden'
    if (usedGrade) {
      if (savedGrade !== suggestion.recommended_grade) {
        gradeDisposition = 'overridden'
      } else {
        const allCriteriaMatch = suggestion.criterion_ratings.every(
          (entry) => savedCriteria[entry.criterion_id]?.rating === entry.rating,
        )
        gradeDisposition = allCriteriaMatch ? 'adopted' : 'edited'
      }
    }
  }

  // Compute feedback_disposition independently.
  let feedbackDisposition: AiGradingDisposition = 'unused'
  const draftFeedback = suggestion.draft_feedback?.trim() || ''
  if (draftFeedback) {
    const usedFeedback =
      activeProv?.feedbackSource === 'ai_adopted' || activeProv?.feedbackSource === 'ai_edited'
    if (usedFeedback) {
      const current = savedFeedback.trim()
      if (!current) {
        feedbackDisposition = 'overridden'
      } else if (current === draftFeedback) {
        feedbackDisposition = 'adopted'
      } else {
        feedbackDisposition = 'edited'
      }
    }
  }

  return {
    suggestion_id: suggestion.id,
    grade_disposition: gradeDisposition,
    feedback_disposition: feedbackDisposition,
    stale_confirmed: Boolean(suggestion.stale && activeProv?.staleConfirmed),
  }
}
