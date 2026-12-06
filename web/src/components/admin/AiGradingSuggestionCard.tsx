import { useEffect, useId, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import {
  AlertTriangle,
  CheckCircle2,
  CircleAlert,
  Clock,
  Eye,
  Info,
  MessageSquarePlus,
  RefreshCw,
  Sparkles,
  X,
} from 'lucide-react'
import { useConfirm } from '../../contexts/ConfirmContext'
import {
  AI_GRADING_BLOCK_REASON_COPY,
  AI_GRADING_INELIGIBLE_REASON_COPY,
  AI_GRADING_INSUFFICIENT_REASON_COPY,
  AI_GRADING_REDACTION_CATEGORY_LABELS,
  AI_GRADING_RETRY_REASON_COPY,
  AI_GRADING_SEGMENT_LABELS,
  AI_GRADING_STALE_REASON_LABELS,
  AI_GRADING_THROTTLE_REASON_COPY,
  AI_GRADING_THROTTLE_SCOPE_COPY,
  dismissAiGradingSuggestion,
  generateAiGradingSuggestion,
  isLinkSubmissionType,
  previewAiGradingSuggestion,
  type AiGradingPreviewData,
  type AiGradingSuggestion,
} from '../../lib/aiGradingApi'
import type { CriteriaDraftMap } from '../../lib/aiGradingAttribution'
import { appendFeedbackSnippet } from '../../lib/feedbackSnippets'
import { formatShortDateTime } from '../../lib/format'
import { gradeLabel, humanize } from '../../lib/glossary'
import type { GradeChoice } from '../../lib/gradingScale'
import type { RubricRating, Submission } from '../../types/api'
import { Badge } from '../ui/Badge'
import { Button } from '../ui/Button'

const RATING_LABELS: Record<RubricRating, string> = {
  exceeds: 'Exceeds',
  meets: 'Meets',
  developing: 'Developing',
  redo: 'Needs redo',
}

type ActionErrorState = {
  kind: 'throttle' | 'retry' | 'blocked' | 'ineligible' | 'generic'
  message: string
  code?: string
  resetsAt?: string
  throttleScope?: string
  reasons?: string[]
}

export interface AiGradingSuggestionCardProps {
  submission: Submission
  suggestion: AiGradingSuggestion | null
  loadingInitial?: boolean
  excluded: boolean
  hiddenReason?: 'suppressed' | 'expired' | null
  aiStaleBlocked?: boolean
  disabled: boolean
  writesPaused?: boolean
  currentGrade: GradeChoice | null
  currentCriteria: CriteriaDraftMap
  currentFeedback: string
  onSuggestionChange: (next: AiGradingSuggestion | null) => void
  onRefreshSuggestion: () => Promise<void>
  onUseGrade: (suggestion: AiGradingSuggestion, options?: { staleConfirmed?: boolean }) => void
  onInsertFeedback: (
    suggestion: AiGradingSuggestion,
    nextFeedback: string,
    options?: { staleConfirmed?: boolean; insertedText?: string; previousFeedback?: string },
  ) => void
  onDismissed: (suggestion: AiGradingSuggestion) => void
}

function formatRedactionSummary(categories: Record<string, number>): string {
  const entries = Object.entries(categories).filter(([, count]) => count > 0)
  if (!entries.length) return ''
  return entries
    .map(([category, count]) => {
      const label = AI_GRADING_REDACTION_CATEGORY_LABELS[category] || humanize(category).toLowerCase()
      return `${count} ${label}`
    })
    .join(', ')
}

function describeThrottleError(code: string | undefined, scope: string | undefined): string {
  const reasonText = (code && AI_GRADING_THROTTLE_REASON_COPY[code]) || 'AI grading limit reached.'
  const scopeText = scope && AI_GRADING_THROTTLE_SCOPE_COPY[scope]
  return scopeText ? `${reasonText} ${scopeText}` : reasonText
}

function describeRetryError(code: string | undefined, fallback?: string | null): string {
  if (code && AI_GRADING_RETRY_REASON_COPY[code]) return AI_GRADING_RETRY_REASON_COPY[code]
  return fallback || 'The AI grading request did not finish. Try again when ready, or continue grading manually.'
}

export function AiGradingSuggestionCard({
  submission,
  suggestion,
  loadingInitial = false,
  excluded,
  hiddenReason = null,
  aiStaleBlocked = false,
  disabled,
  writesPaused = false,
  currentGrade,
  currentCriteria,
  currentFeedback,
  onSuggestionChange,
  onRefreshSuggestion,
  onUseGrade,
  onInsertFeedback,
  onDismissed,
}: AiGradingSuggestionCardProps) {
  const confirm = useConfirm()
  const excerptId = useId()
  const excerptConfirmId = useId()
  const previewConfirmId = useId()
  const draftFeedbackId = useId()

  const isLink = isLinkSubmissionType(submission.submission_type)
  const [attestedExcerpt, setAttestedExcerpt] = useState('')
  const [attestedExcerptConfirmed, setAttestedExcerptConfirmed] = useState(false)
  const [previewing, setPreviewing] = useState(false)
  const [previewData, setPreviewData] = useState<AiGradingPreviewData | null>(null)
  const [screenedReviewed, setScreenedReviewed] = useState(false)
  const [generating, setGenerating] = useState(false)
  const [dismissing, setDismissing] = useState(false)
  const [checkingPending, setCheckingPending] = useState(false)
  const [actionError, setActionError] = useState<ActionErrorState | null>(null)
  const [localInsufficientReason, setLocalInsufficientReason] = useState<string | null>(null)
  const [editableDraftFeedback, setEditableDraftFeedback] = useState('')
  const [composerOpen, setComposerOpen] = useState(false)

  // Synchronous ref guard prevents rapid double-clicks from dispatching two provider calls.
  const generatingRef = useRef(false)
  const mountedSubmissionId = useRef(submission.id)

  useEffect(() => {
    mountedSubmissionId.current = submission.id
    generatingRef.current = false
    setAttestedExcerpt('')
    setAttestedExcerptConfirmed(false)
    setPreviewing(false)
    setPreviewData(null)
    setScreenedReviewed(false)
    setGenerating(false)
    setDismissing(false)
    setCheckingPending(false)
    setActionError(null)
    setLocalInsufficientReason(null)
    setComposerOpen(false)
  }, [submission.id])

  useEffect(() => {
    if (!excluded) return
    generatingRef.current = false
    setPreviewData(null)
    setScreenedReviewed(false)
    setGenerating(false)
    setActionError(null)
    setLocalInsufficientReason(null)
    setComposerOpen(false)
  }, [excluded])

  useEffect(() => {
    setEditableDraftFeedback(suggestion?.draft_feedback || '')
  }, [suggestion?.id, suggestion?.draft_feedback])

  const trimmedExcerpt = attestedExcerpt.trim()
  const requiresExcerptAttestation = Boolean(
    previewData?.requires_excerpt_attestation || (isLink && trimmedExcerpt.length > 0),
  )

  const canPreview = !excluded && !disabled && !writesPaused && !previewing && !generating
  const canGenerate = Boolean(
    !excluded &&
      !disabled &&
      !writesPaused &&
      !generating &&
      previewData?.eligible_for_provider &&
      previewData.screened_payload_digest &&
      screenedReviewed &&
      (!requiresExcerptAttestation || attestedExcerptConfirmed),
  )

  async function handlePreview() {
    if (!canPreview) return
    const targetSubmissionId = submission.id
    setPreviewing(true)
    setActionError(null)
    setLocalInsufficientReason(null)
    setScreenedReviewed(false)
    try {
      const result = await previewAiGradingSuggestion(
        targetSubmissionId,
        isLink && trimmedExcerpt.length > 0 ? { attested_excerpt: attestedExcerpt } : undefined,
      )
      if (mountedSubmissionId.current !== targetSubmissionId) return
      if (!result.data || result.error) {
        const code = result.errorCode || result.safeReason
        if (result.status === 403 && code === 'learner_excluded') {
          setPreviewData(null)
          setScreenedReviewed(false)
          void onRefreshSuggestion()
          return
        }
        if (code === 'payload_blocked' || code === 'input_bound_exceeded') {
          setPreviewData(null)
          setActionError({
            kind: 'blocked',
            code,
            reasons: result.errorReasons,
            message:
              (code && AI_GRADING_BLOCK_REASON_COPY[code]) ||
              'This submission could not be screened safely for AI review. Manual grading remains available.',
          })
          return
        }
        if (code && AI_GRADING_INELIGIBLE_REASON_COPY[code]) {
          setPreviewData(null)
          setActionError({
            kind: 'ineligible',
            code,
            message: AI_GRADING_INELIGIBLE_REASON_COPY[code],
          })
          return
        }
        setPreviewData(null)
        setActionError({
          kind: 'generic',
          code,
          message: result.error || 'Could not preview screened text.',
        })
        return
      }

      setPreviewData(result.data)
      if (result.data.status === 'insufficient_evidence' || !result.data.eligible_for_provider) {
        setLocalInsufficientReason(result.data.safe_reason || 'incomplete_verified_rubric_evidence')
      }
    } catch {
      if (mountedSubmissionId.current === targetSubmissionId) {
        setActionError({
          kind: 'generic',
          message: 'Could not preview screened text. You can continue grading manually.',
        })
      }
    } finally {
      if (mountedSubmissionId.current === targetSubmissionId) {
        setPreviewing(false)
      }
    }
  }

  async function handleGenerate() {
    if (generatingRef.current || !canGenerate || !previewData?.screened_payload_digest) return
    const targetSubmissionId = submission.id
    generatingRef.current = true
    setGenerating(true)
    setActionError(null)
    setLocalInsufficientReason(null)
    try {
      const hasExcerpt = isLink && trimmedExcerpt.length > 0
      const result = await generateAiGradingSuggestion(targetSubmissionId, {
        screened_payload_reviewed: true,
        screened_payload_digest: previewData.screened_payload_digest,
        ...(hasExcerpt
          ? {
              attested_excerpt: attestedExcerpt,
              attested_excerpt_confirmed: true,
            }
          : {}),
      })
      if (mountedSubmissionId.current !== targetSubmissionId) return

      if (!result.data || result.error) {
        const code = result.errorCode || result.safeReason
        if (result.status === 403 && code === 'learner_excluded') {
          setPreviewData(null)
          setScreenedReviewed(false)
          void onRefreshSuggestion()
          return
        }
        if (result.status === 429) {
          setActionError({
            kind: 'throttle',
            code: code || 'rate_limited',
            resetsAt: result.resetsAt,
            throttleScope: result.throttleScope,
            message: describeThrottleError(code || 'rate_limited', result.throttleScope),
          })
          return
        }
        if (
          result.status === 503 ||
          result.errorKind === 'timeout' ||
          result.errorKind === 'network' ||
          result.aiGradingStatus === 'interrupted' ||
          result.aiGradingStatus === 'failed' ||
          code === 'process_busy'
        ) {
          const retryCode =
            code || (result.errorKind === 'timeout' ? 'provider_timeout' : 'provider_interrupted')
          setActionError({
            kind: 'retry',
            code: retryCode,
            message: describeRetryError(retryCode, result.error),
          })
          return
        }
        if (code === 'screened_payload_changed') {
          setPreviewData(null)
          setScreenedReviewed(false)
          setActionError({
            kind: 'ineligible',
            code,
            message: AI_GRADING_INELIGIBLE_REASON_COPY.screened_payload_changed,
          })
          return
        }
        if (code === 'payload_blocked' || code === 'input_bound_exceeded') {
          setPreviewData(null)
          setScreenedReviewed(false)
          setActionError({
            kind: 'blocked',
            code,
            reasons: result.errorReasons,
            message:
              AI_GRADING_BLOCK_REASON_COPY[code] ||
              'This submission could not be processed for AI review. Manual grading remains available.',
          })
          return
        }
        if (code && AI_GRADING_INELIGIBLE_REASON_COPY[code]) {
          setActionError({
            kind: 'ineligible',
            code,
            message: AI_GRADING_INELIGIBLE_REASON_COPY[code],
          })
          return
        }
        setActionError({
          kind: 'generic',
          code,
          message: result.error || 'Could not generate AI suggestion. Manual grading remains available.',
        })
        return
      }

      if (result.data.suggestion) {
        onSuggestionChange(result.data.suggestion)
        setPreviewData(null)
        setScreenedReviewed(false)
        setComposerOpen(false)
      } else if (result.data.status === 'insufficient_evidence') {
        setLocalInsufficientReason(result.data.safe_reason || 'incomplete_verified_rubric_evidence')
      } else if (result.data.status === 'pending') {
        setActionError({
          kind: 'retry',
          code: 'in_flight_coalesced',
          message: 'An AI suggestion is already generating for this submission. Check status in a moment, or continue grading manually.',
        })
      }
    } catch {
      if (mountedSubmissionId.current === targetSubmissionId) {
        setActionError({
          kind: 'retry',
          code: 'provider_interrupted',
          message: describeRetryError('provider_interrupted'),
        })
      }
    } finally {
      generatingRef.current = false
      if (mountedSubmissionId.current === targetSubmissionId) {
        setGenerating(false)
      }
    }
  }

  async function handleUseGradeClick() {
    if (!suggestion || !suggestion.recommended_grade || disabled) return

    const conflicts: string[] = []
    if (currentGrade && currentGrade !== suggestion.recommended_grade) {
      conflicts.push(
        `Grade: ${gradeLabel(currentGrade)} to ${gradeLabel(suggestion.recommended_grade)}`,
      )
    }
    for (const entry of suggestion.criterion_ratings) {
      const existingRating = currentCriteria[entry.criterion_id]?.rating
      if (existingRating && existingRating !== entry.rating) {
        conflicts.push(
          `${entry.criterion_title}: ${RATING_LABELS[existingRating]} to ${RATING_LABELS[entry.rating]}`,
        )
      }
    }

    if (suggestion.stale) {
      const conflictNote = conflicts.length > 0 ? ` This will replace: ${conflicts.join(' · ')}.` : ''
      const ok = await confirm({
        title: 'Copy out-of-date grade as manual review?',
        description:
          `This suggestion was generated before the submission, rubric, or exercise settings changed. Confirm to copy its grade and rubric ratings into your manual review.${conflictNote}`,
        confirmLabel: 'Copy as manual review',
        cancelLabel: 'Cancel',
      })
      if (!ok) return
      onUseGrade(suggestion, { staleConfirmed: true })
      return
    }

    if (conflicts.length > 0) {
      const ok = await confirm({
        title: 'Replace your current grade and rubric ratings?',
        description: `Applying this AI suggestion will replace: ${conflicts.join(' · ')}.`,
        confirmLabel: 'Replace with AI suggestion',
        cancelLabel: 'Keep my draft',
      })
      if (!ok) return
    }

    onUseGrade(suggestion)
  }

  async function handleInsertFeedbackClick() {
    if (!suggestion || !suggestion.draft_feedback || disabled) return
    const textToInsert = editableDraftFeedback.trim() || suggestion.draft_feedback.trim()
    if (!textToInsert) return

    if (suggestion.stale) {
      const ok = await confirm({
        title: 'Insert out-of-date feedback as manual review?',
        description:
          'This suggestion was generated before the submission, rubric, or exercise settings changed. Confirm to insert its feedback into your manual review.',
        confirmLabel: 'Insert as manual review',
        cancelLabel: 'Cancel',
      })
      if (!ok) return
      const nextFeedback = currentFeedback.trim()
        ? appendFeedbackSnippet(currentFeedback, textToInsert)
        : textToInsert
      onInsertFeedback(suggestion, nextFeedback, {
        staleConfirmed: true,
        insertedText: textToInsert,
        previousFeedback: currentFeedback,
      })
      return
    }

    const nextFeedback = currentFeedback.trim()
      ? appendFeedbackSnippet(currentFeedback, textToInsert)
      : textToInsert
    onInsertFeedback(suggestion, nextFeedback, {
      insertedText: textToInsert,
      previousFeedback: currentFeedback,
    })
  }

  async function handleDismissClick() {
    if (!suggestion || dismissing || disabled || writesPaused) return
    const targetSubmissionId = submission.id
    setDismissing(true)
    setActionError(null)
    try {
      const result = await dismissAiGradingSuggestion(targetSubmissionId, {
        suggestion_id: suggestion.id,
      })
      if (mountedSubmissionId.current !== targetSubmissionId) return
      if (!result.data || result.error) {
        setActionError({
          kind: 'generic',
          message: result.error || 'Could not dismiss AI suggestion.',
        })
        return
      }
      onSuggestionChange(result.data.suggestion)
      onDismissed(result.data.suggestion)
      setComposerOpen(false)
    } catch {
      if (mountedSubmissionId.current === targetSubmissionId) {
        setActionError({
          kind: 'generic',
          message: 'Could not dismiss AI suggestion.',
        })
      }
    } finally {
      if (mountedSubmissionId.current === targetSubmissionId) {
        setDismissing(false)
      }
    }
  }

  async function handleCheckPending() {
    if (checkingPending) return
    setCheckingPending(true)
    try {
      await onRefreshSuggestion()
    } finally {
      setCheckingPending(false)
    }
  }

  const cardStatus = excluded
    ? 'excluded'
    : generating || suggestion?.status === 'pending'
      ? 'generating'
      : suggestion?.status || (localInsufficientReason ? 'insufficient_evidence' : 'idle')

  const showActiveSuggestion =
    !excluded &&
    suggestion &&
    (suggestion.status === 'ready' ||
      suggestion.status === 'insufficient_evidence' ||
      suggestion.status === 'validation_failed')

  const isPendingSuggestion = !excluded && suggestion?.status === 'pending'
  const showDismissedBanner = !excluded && suggestion?.status === 'dismissed'
  const showGeneratorFlow =
    !excluded && !isPendingSuggestion && !showActiveSuggestion && (!showDismissedBanner || composerOpen)

  return (
    <section
      aria-label="AI-suggested review"
      data-ai-grading-card={cardStatus}
      data-ai-grading-stale={suggestion?.stale ? 'true' : 'false'}
      className="scroll-mt-20 space-y-3 rounded-2xl border border-info-line bg-surface-raised p-4 text-sm text-ink"
    >
      <div className="flex flex-col gap-2 sm:flex-row sm:items-start sm:justify-between">
        <div className="flex min-w-0 items-start gap-2.5">
          <Sparkles className="mt-0.5 h-4 w-4 shrink-0 text-info-ink" aria-hidden="true" />
          <div className="min-w-0 space-y-1">
            <div className="flex flex-wrap items-center gap-2">
              <h3 className="font-bold text-ink">AI-suggested review</h3>
              {suggestion?.stale && <Badge tone="warning">Out of date</Badge>}
            </div>
            <p className="text-xs text-ink-secondary">
              Optional draft review for staff. Separate from automated GitHub checks; you decide the final grade and feedback.
            </p>
          </div>
        </div>
        {showActiveSuggestion && !generating && (
          <Button
            variant="quiet"
            size="sm"
            className="w-full shrink-0 sm:w-auto"
            disabled={dismissing || disabled || writesPaused}
            onClick={() => void handleDismissClick()}
          >
            <X className="h-4 w-4" aria-hidden="true" />
            {dismissing ? 'Dismissing…' : 'Dismiss'}
          </Button>
        )}
      </div>

      {loadingInitial && !suggestion && !excluded && (
        <p role="status" className="text-xs text-ink-secondary">
          Checking saved AI suggestion…
        </p>
      )}

      {excluded && (
        <div
          role="status"
          data-ai-grading-excluded=""
          className="rounded-xl border border-warning-line bg-warning-soft px-3 py-2.5 text-xs text-warning-ink"
        >
          <p className="font-semibold">Manual grading only is active for this student.</p>
          <p className="mt-1">
            AI grading suggestions are hidden and turned off for this student at this school. Manual grading below remains available.
          </p>
        </div>
      )}

      {!excluded && hiddenReason === 'expired' && !suggestion && (
        <p role="status" className="rounded-xl border border-line bg-surface-sunken px-3 py-2 text-xs text-ink-secondary">
          A previous AI suggestion expired and was removed. Any manual edits in your draft were kept.
        </p>
      )}

      {!excluded && hiddenReason === 'suppressed' && !suggestion && (
        <p role="status" className="rounded-xl border border-line bg-surface-sunken px-3 py-2 text-xs text-ink-secondary">
          A previous AI suggestion is no longer available. Any manual edits in your draft were kept.
        </p>
      )}

      {!excluded && aiStaleBlocked && (
        <div
          role="status"
          data-ai-grading-stale-blocked=""
          className="flex items-start gap-2 rounded-xl border border-warning-line bg-warning-soft px-3 py-2 text-xs text-warning-ink"
        >
          <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
          <p className="min-w-0">
            Your restored draft referenced an AI suggestion that is now out of date. Unconfirmed AI-filled items were cleared while keeping your manual edits. Confirm explicitly below if you want to copy out-of-date content.
          </p>
        </div>
      )}

      {!excluded && (generating || suggestion?.status === 'pending') && (
        <div
          role="status"
          aria-live="polite"
          data-ai-grading-generating=""
          className="flex flex-col gap-2 rounded-xl border border-info-line bg-info-soft px-3 py-2.5 text-xs text-info-ink sm:flex-row sm:items-center sm:justify-between"
        >
          <div className="flex items-center gap-2">
            <RefreshCw className="h-4 w-4 shrink-0 animate-spin motion-reduce:animate-none" aria-hidden="true" />
            <span>Generating AI-suggested review… You can keep grading manually below.</span>
          </div>
          {!generating && suggestion?.status === 'pending' && (
            <Button
              variant="secondary"
              size="sm"
              className="w-full shrink-0 sm:w-auto"
              disabled={checkingPending}
              onClick={() => void handleCheckPending()}
            >
              {checkingPending ? 'Checking…' : 'Check status'}
            </Button>
          )}
        </div>
      )}

      {showDismissedBanner && (
        <div
          role="status"
          data-ai-grading-dismissed=""
          className="flex flex-col gap-2 rounded-xl border border-line bg-surface-sunken px-3 py-2.5 text-xs text-ink-secondary sm:flex-row sm:items-center sm:justify-between"
        >
          <span>AI suggestion dismissed. Manual grading below remains available.</span>
          {!composerOpen && !disabled && !writesPaused && (
            <Button
              variant="quiet"
              size="sm"
              className="w-full shrink-0 sm:w-auto"
              onClick={() => setComposerOpen(true)}
            >
              Start a new preview
            </Button>
          )}
        </div>
      )}

      {!excluded && actionError && (
        <div
          role="alert"
          data-ai-grading-error={actionError.kind}
          data-ai-grading-error-code={actionError.code}
          className={`space-y-2 rounded-xl border px-3 py-2.5 text-xs ${
            actionError.kind === 'throttle' || actionError.kind === 'retry'
              ? 'border-warning-line bg-warning-soft text-warning-ink'
              : 'border-danger-line bg-danger-soft text-danger-ink'
          }`}
        >
          <div className="flex items-start gap-2">
            {actionError.kind === 'throttle' ? (
              <Clock className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
            ) : (
              <CircleAlert className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
            )}
            <div className="min-w-0 flex-1 space-y-1">
              <p className="font-semibold">{actionError.message}</p>
              {actionError.kind === 'throttle' && actionError.resetsAt && (
                <p data-ai-grading-reset-at="" className="tabular-nums">
                  Resets {formatShortDateTime(actionError.resetsAt)}. Manual grading remains available.
                </p>
              )}
              {actionError.kind === 'throttle' && !actionError.resetsAt && (
                <p>Manual grading remains available.</p>
              )}
              {actionError.reasons && actionError.reasons.length > 0 && (
                <ul className="list-disc space-y-0.5 pl-4">
                  {actionError.reasons.map((reason) => (
                    <li key={reason}>
                      {AI_GRADING_BLOCK_REASON_COPY[reason] || humanize(reason)}
                    </li>
                  ))}
                </ul>
              )}
            </div>
          </div>
          {actionError.kind === 'retry' && previewData?.eligible_for_provider && previewData.screened_payload_digest && (
            <Button
              variant="secondary"
              size="sm"
              disabled={!canGenerate}
              onClick={() => void handleGenerate()}
            >
              <RefreshCw className="h-4 w-4" aria-hidden="true" />
              Try again
            </Button>
          )}
        </div>
      )}

      {!excluded && localInsufficientReason && !showActiveSuggestion && (
        <div
          role="status"
          data-ai-grading-insufficient=""
          className="flex items-start gap-2 rounded-xl border border-warning-line bg-warning-soft px-3 py-2.5 text-xs text-warning-ink"
        >
          <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
          <div className="min-w-0 space-y-1">
            <p className="font-semibold">Insufficient evidence</p>
            <p>
              {AI_GRADING_INSUFFICIENT_REASON_COPY[localInsufficientReason] ||
                'There is not enough verified evidence to suggest a grade. Manual grading and Redo remain available.'}
            </p>
          </div>
        </div>
      )}

      {showActiveSuggestion && suggestion && (
        <div className="space-y-4">
          {suggestion.stale && (
            <div
              role="status"
              data-ai-grading-stale-banner=""
              className="space-y-1 rounded-xl border border-warning-line bg-warning-soft px-3 py-2.5 text-xs text-warning-ink"
            >
              <p className="font-semibold">
                Out of date: review the current submission before using this suggestion.
              </p>
              {suggestion.stale_reasons.length > 0 && (
                <ul className="list-disc space-y-0.5 pl-4">
                  {suggestion.stale_reasons.map((reason) => (
                    <li key={reason}>
                      {AI_GRADING_STALE_REASON_LABELS[reason] || humanize(reason)}
                    </li>
                  ))}
                </ul>
              )}
              <p>
                Direct application is paused. Use the actions below only if you want to confirm copying this as your manual review.
              </p>
            </div>
          )}

          {suggestion.validation_outcome?.some_evidence_unverified && (
            <div
              role="status"
              data-ai-grading-unverified=""
              className="flex items-start gap-2 rounded-xl border border-warning-line bg-warning-soft px-3 py-2.5 text-xs text-warning-ink"
            >
              <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
              <div className="min-w-0 space-y-0.5">
                <p className="font-semibold">Some evidence could not be verified</p>
                <p>
                  Unverified claims or quotes were removed before display. Check each remaining quote in context before deciding.
                </p>
              </div>
            </div>
          )}

          {suggestion.status === 'insufficient_evidence' && (
            <div
              role="status"
              data-ai-grading-insufficient=""
              className="flex items-start gap-2 rounded-xl border border-warning-line bg-warning-soft px-3 py-2.5 text-xs text-warning-ink"
            >
              <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
              <div className="min-w-0 space-y-1">
                <p className="font-semibold">Insufficient evidence</p>
                <p>
                  {(suggestion.safe_reason && AI_GRADING_INSUFFICIENT_REASON_COPY[suggestion.safe_reason]) ||
                    'Not enough verified evidence was found across all rubric items to suggest a grade. Manual grading and Redo remain available.'}
                </p>
              </div>
            </div>
          )}

          {suggestion.status === 'validation_failed' && (
            <div
              role="alert"
              data-ai-grading-validation-failed=""
              className="space-y-2 rounded-xl border border-warning-line bg-warning-soft px-3 py-2.5 text-xs text-warning-ink"
            >
              <p className="font-semibold">
                The AI draft could not be verified against the student submission.
              </p>
              <p>Manual grading remains available below, or you can preview and try again.</p>
              {!disabled && !writesPaused && (
                <Button
                  variant="secondary"
                  size="sm"
                  onClick={() => {
                    onSuggestionChange(null)
                    setComposerOpen(true)
                  }}
                >
                  <RefreshCw className="h-4 w-4" aria-hidden="true" />
                  Try again
                </Button>
              )}
            </div>
          )}

          {suggestion.recommended_grade && (
            <div className="flex flex-col gap-3 rounded-xl border border-line bg-surface-sunken p-3 sm:flex-row sm:items-center sm:justify-between">
              <div className="space-y-0.5">
                <p className="text-xs font-semibold text-ink-secondary">Suggested grade</p>
                <p className="text-base font-bold text-ink" data-ai-recommended-grade={suggestion.recommended_grade}>
                  {gradeLabel(suggestion.recommended_grade)}
                </p>
              </div>
              <Button
                variant="primary"
                size="md"
                className="w-full sm:w-auto"
                disabled={disabled}
                onClick={() => void handleUseGradeClick()}
              >
                <CheckCircle2 className="h-4 w-4" aria-hidden="true" />
                Use grade
              </Button>
            </div>
          )}

          {suggestion.criterion_ratings.length > 0 && (
            <div className="space-y-2.5">
              <h4 className="text-xs font-semibold text-ink-secondary">
                Verified rubric evidence
              </h4>
              <ul className="space-y-2.5">
                {suggestion.criterion_ratings.map((entry) => {
                  const claims = suggestion.validated_claims.filter(
                    (claim) => claim.criterion_id === entry.criterion_id,
                  )
                  return (
                    <li
                      key={entry.criterion_id}
                      data-ai-criterion-id={entry.criterion_id}
                      className="space-y-2 rounded-xl border border-line bg-surface-sunken p-3"
                    >
                      <div className="flex items-center justify-between gap-2">
                        <span className="font-semibold text-ink">{entry.criterion_title}</span>
                        <Badge tone={entry.rating === 'redo' ? 'warning' : 'info'}>
                          {RATING_LABELS[entry.rating] || humanize(entry.rating)}
                        </Badge>
                      </div>
                      {claims.length > 0 && (
                        <ul className="space-y-1 text-xs text-ink-secondary">
                          {claims.map((claim, index) => (
                            <li key={`${entry.criterion_id}-claim-${index}`}>{claim.claim}</li>
                          ))}
                        </ul>
                      )}
                      {entry.quotes.length > 0 && (
                        <div className="space-y-1.5">
                          {entry.quotes.map((quote, index) => (
                            <div
                              key={`${entry.criterion_id}-quote-${index}-${quote.start}-${quote.end}`}
                              data-ai-verified-quote=""
                              className="grid gap-1.5 rounded-lg border border-line bg-surface-raised p-2.5 text-xs sm:grid-cols-[minmax(0,11rem)_minmax(0,1fr)] sm:items-start"
                            >
                              <span className="font-semibold text-ink-secondary">
                                {AI_GRADING_SEGMENT_LABELS[quote.segment_id] || quote.segment_label}
                              </span>
                              <blockquote className="m-0 whitespace-pre-wrap break-words border-l-2 border-info-line pl-2.5 text-ink">
                                {quote.quote}
                              </blockquote>
                            </div>
                          ))}
                        </div>
                      )}
                    </li>
                  )
                })}
              </ul>
            </div>
          )}

          {suggestion.draft_feedback && (
            <div className="space-y-2 rounded-xl border border-line bg-surface-sunken p-3">
              <div className="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
                <label htmlFor={draftFeedbackId} className="text-xs font-semibold text-ink-secondary">
                  Suggested draft feedback
                </label>
                <Button
                  variant="secondary"
                  size="sm"
                  className="w-full sm:w-auto"
                  disabled={disabled}
                  onClick={() => void handleInsertFeedbackClick()}
                >
                  <MessageSquarePlus className="h-4 w-4" aria-hidden="true" />
                  Insert feedback
                </Button>
              </div>
              <textarea
                id={draftFeedbackId}
                value={editableDraftFeedback}
                onChange={(event) => setEditableDraftFeedback(event.target.value)}
                disabled={disabled}
                rows={3}
                className="app-control min-h-20 w-full text-sm"
              />
            </div>
          )}
        </div>
      )}

      {showGeneratorFlow && (
        <div className="space-y-3">
          <div
            data-ai-instructor-disclosure=""
            className="flex items-start gap-2.5 rounded-xl border border-line bg-surface-sunken p-3 text-xs text-ink-secondary"
          >
            <Info className="mt-0.5 h-4 w-4 shrink-0 text-info-ink" aria-hidden="true" />
            <div className="min-w-0 space-y-1.5">
              <p className="font-semibold text-ink">Before you generate a suggestion</p>
              <p className="leading-5">
                Generating a suggestion sends the screened work shown here and related exercise and rubric information to Anthropic’s Claude API. Include only what you need to grade. If you paste an excerpt, confirm it came from the linked submission. Check the preview for personal details, credentials and private information before sending. Use{' '}
                <strong className="font-semibold text-ink">Manual grading only</strong> when a student asks to opt out.
              </p>
              <p className="leading-5">
                Check each quote in context and review the grade and feedback before saving. The student receives the grade and feedback you save. Hafa Class logs who requested the suggestion, evidence references, usage and cost, and which parts you kept or changed. See your school’s{' '}
                <Link
                  to="/privacy"
                  target="_blank"
                  rel="noopener noreferrer"
                  className="app-link font-semibold"
                >
                  privacy notice
                  <span className="sr-only"> (opens in a new tab)</span>
                </Link>{' '}
                for provider handling, retention and deletion.
              </p>
            </div>
          </div>

          {isLink && (
            <div className="space-y-2 rounded-xl border border-line bg-surface-sunken p-3">
              <label htmlFor={excerptId} className="block text-xs font-semibold text-ink">
                Instructor-provided excerpt
              </label>
              <p className="text-xs text-ink-secondary">
                Paste only the relevant lines from the linked submission needed to evaluate the rubric.
              </p>
              <textarea
                id={excerptId}
                value={attestedExcerpt}
                onChange={(event) => {
                  setAttestedExcerpt(event.target.value)
                  setAttestedExcerptConfirmed(false)
                  setPreviewData(null)
                  setScreenedReviewed(false)
                  setLocalInsufficientReason(null)
                  setActionError(null)
                }}
                disabled={disabled || generating || previewing}
                placeholder="Paste verbatim lines from the student's linked repository or site"
                rows={4}
                className="app-control min-h-24 w-full font-mono text-xs"
              />
              {trimmedExcerpt.length > 0 && (
                <label
                  htmlFor={excerptConfirmId}
                  className="flex min-h-11 cursor-pointer items-start gap-2.5 py-1.5 text-xs text-ink"
                >
                  <input
                    id={excerptConfirmId}
                    type="checkbox"
                    checked={attestedExcerptConfirmed}
                    disabled={disabled || generating}
                    onChange={(event) => setAttestedExcerptConfirmed(event.target.checked)}
                    className="mt-0.5 h-4 w-4 shrink-0 rounded border-line-strong"
                  />
                  <span>I confirm this pasted excerpt came verbatim from the linked submission.</span>
                </label>
              )}
            </div>
          )}

          {previewData?.eligible_for_provider && previewData.screened_payload_digest && (
            <div
              data-ai-screened-preview=""
              className="space-y-3 rounded-xl border border-info-line bg-surface-sunken p-3"
            >
              <div className="flex flex-col gap-1 sm:flex-row sm:items-center sm:justify-between">
                <h4 className="text-xs font-semibold text-ink">Screened text preview</h4>
                {previewData.preview.redaction_summary.total_count > 0 ? (
                  <Badge tone="warning">
                    {previewData.preview.redaction_summary.total_count} redacted
                  </Badge>
                ) : (
                  <Badge tone="neutral">No automatic redactions</Badge>
                )}
              </div>

              {previewData.preview.redaction_summary.total_count > 0 && (
                <p className="text-xs text-ink-secondary">
                  Automatically removed before sending:{' '}
                  {formatRedactionSummary(previewData.preview.redaction_summary.by_category)}.
                </p>
              )}

              <div className="space-y-2">
                {previewData.preview.segments.map((segment) => (
                  <div
                    key={segment.id}
                    data-ai-preview-segment={segment.id}
                    className="space-y-1 rounded-lg border border-line bg-surface-raised p-2.5"
                  >
                    <div className="flex items-center justify-between gap-2 text-xs">
                      <span className="font-semibold text-ink">
                        {AI_GRADING_SEGMENT_LABELS[segment.id] || segment.label}
                      </span>
                      {segment.redaction_count > 0 && (
                        <span className="text-warning-ink">
                          {segment.redaction_count} redacted
                        </span>
                      )}
                    </div>
                    <pre className="max-h-48 overflow-auto whitespace-pre-wrap break-words font-mono text-xs text-ink-secondary">
                      {segment.screened_text}
                    </pre>
                  </div>
                ))}
              </div>

              <label
                htmlFor={previewConfirmId}
                className="flex min-h-11 cursor-pointer items-start gap-2.5 py-1.5 text-xs text-ink"
              >
                <input
                  id={previewConfirmId}
                  type="checkbox"
                  checked={screenedReviewed}
                  disabled={disabled || generating}
                  onChange={(event) => setScreenedReviewed(event.target.checked)}
                  className="mt-0.5 h-4 w-4 shrink-0 rounded border-line-strong"
                />
                <span>I reviewed the screened text above for personal details and credentials.</span>
              </label>
            </div>
          )}

          <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
            <Button
              variant="secondary"
              size="md"
              className="w-full sm:w-auto"
              disabled={!canPreview}
              onClick={() => void handlePreview()}
            >
              <Eye className="h-4 w-4" aria-hidden="true" />
              {previewing ? 'Preparing preview…' : previewData ? 'Refresh preview' : 'Preview screened text'}
            </Button>
            <Button
              variant="primary"
              size="md"
              className="w-full sm:w-auto"
              disabled={!canGenerate}
              onClick={() => void handleGenerate()}
            >
              {generating ? (
                <>
                  <RefreshCw className="h-4 w-4 animate-spin motion-reduce:animate-none" aria-hidden="true" />
                  Generating…
                </>
              ) : (
                <>
                  <Sparkles className="h-4 w-4" aria-hidden="true" />
                  Generate suggestion
                </>
              )}
            </Button>
          </div>
        </div>
      )}
    </section>
  )
}
