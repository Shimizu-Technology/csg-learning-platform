import { api, AI_GRADING_GENERATE_TIMEOUT_MS } from './api'
import type { GradeChoice } from './gradingScale'
import type { RubricRating } from '../types/api'

export { AI_GRADING_GENERATE_TIMEOUT_MS }

export type AiGradingDisposition = 'adopted' | 'edited' | 'overridden' | 'dismissed' | 'unused'

export type AiGradingAttributionInput = {
  suggestion_id: number
  grade_disposition: AiGradingDisposition
  feedback_disposition: AiGradingDisposition
  stale_confirmed?: boolean
}

export type AiGradingQuote = {
  segment_id: string
  segment_label: string
  quote: string
  start: number
  end: number
}

export type AiGradingCriterionRating = {
  criterion_id: number
  criterion_title: string
  rating: RubricRating
  evidence_kind: string
  quotes: AiGradingQuote[]
}

export type AiGradingValidatedClaim = {
  criterion_id: number
  claim: string
  quotes: AiGradingQuote[]
}

export type AiGradingEvidenceSegment = {
  id: string
  label: string
  text: string
  screened_text: string
  redaction_count: number
  redaction_categories: Record<string, number>
}

export type AiGradingValidationOutcome = {
  some_evidence_unverified?: boolean
  verified_criterion_count?: number
  total_criterion_count?: number
  missing_criterion_ids?: number[]
  verified_claim_count?: number
  dropped_claim_count?: number
  dropped_quote_count?: number
  dropped_rating_count?: number
  dropped_feedback_sentence_count?: number
  rejection_reasons?: string[]
  dismissed_at?: string
}

export type AiGradingSuggestionStatus =
  | 'pending'
  | 'ready'
  | 'insufficient_evidence'
  | 'validation_failed'
  | 'dismissed'
  | 'interrupted'
  | 'failed'
  | 'suppressed'

export type AiGradingSuggestion = {
  id: number
  submission_id: number
  attempt_number: number
  status: AiGradingSuggestionStatus
  safe_reason: string | null
  stale: boolean
  stale_reasons: string[]
  recommended_grade: GradeChoice | null
  draft_feedback: string | null
  criterion_ratings: AiGradingCriterionRating[]
  validated_claims: AiGradingValidatedClaim[]
  evidence_segments: AiGradingEvidenceSegment[]
  validation_outcome: AiGradingValidationOutcome | null
  exercise_config_version: number | null
  model: string | null
  prompt_version: string | null
  teaching_guide_version: string | null
  content_expires_at: string | null
  created_at: string | null
  updated_at: string | null
}

export type AiGradingShowData = {
  suggestion: AiGradingSuggestion | null
  hidden_reason?: 'suppressed' | 'expired'
}

export type AiGradingPreviewSegment = {
  id: string
  label: string
  screened_text: string
  redaction_count: number
  redaction_categories: Record<string, number>
}

export type AiGradingRedactionSummary = {
  total_count: number
  evidence_count: number
  instructional_context_count: number
  by_category: Record<string, number>
  by_segment: Record<string, number>
}

export type AiGradingPreviewBlock = {
  blocked: boolean
  block_reasons: string[]
  screened_payload_digest: string | null
  segments: AiGradingPreviewSegment[]
  redaction_summary: AiGradingRedactionSummary
}

export type AiGradingPreviewData = {
  status: 'ok' | 'insufficient_evidence'
  safe_reason: string | null
  eligible_for_provider: boolean
  submission_type: string
  requires_excerpt_attestation: boolean
  screened_payload_digest: string | null
  preview: AiGradingPreviewBlock
}

export type AiGradingGenerateInput = {
  screened_payload_reviewed: boolean
  screened_payload_digest: string
  attested_excerpt?: string
  attested_excerpt_confirmed?: boolean
}

export type AiGradingGenerateData = {
  status: string
  safe_reason: string | null
  coalesced: boolean
  suggestion: AiGradingSuggestion | null
  resets_at?: string
  throttle_scope?: string
  block_reasons?: string[]
}

export type AiGradingDecisionEvent = {
  id: number
  ai_grading_suggestion_id: number
  attempt_number: number
  grade_disposition: AiGradingDisposition
  feedback_disposition: AiGradingDisposition
  created_at: string
}

export type AiGradingDismissData = {
  suggestion: AiGradingSuggestion
  decision_event: AiGradingDecisionEvent | null
}

export type AiLearnerExclusion = {
  id: number
  school_id: number
  feature_key: 'grading' | 'study_helper'
  user_id: number
  active: boolean
  set_by_user_id: number | null
  set_at: string
  cleared_by_user_id: number | null
  cleared_at: string | null
  created_at: string
  updated_at: string
}

export type AiLearnerExclusionsData = {
  exclusions: AiLearnerExclusion[]
}

export type AiLearnerExclusionData = {
  exclusion: AiLearnerExclusion
}

export function getAiGradingSuggestion(submissionId: number) {
  return api.getAiGradingSuggestion(submissionId)
}

export function previewAiGradingSuggestion(submissionId: number, input?: { attested_excerpt?: string }) {
  return api.previewAiGradingSuggestion(submissionId, input)
}

export function generateAiGradingSuggestion(submissionId: number, input: AiGradingGenerateInput) {
  return api.generateAiGradingSuggestion(submissionId, input)
}

export function dismissAiGradingSuggestion(submissionId: number, input?: { suggestion_id?: number }) {
  return api.dismissAiGradingSuggestion(submissionId, input)
}

export function listAiLearnerExclusions(params?: {
  feature_key?: 'grading' | 'study_helper'
  user_id?: number
  include_cleared?: boolean
}) {
  return api.listAiLearnerExclusions(params)
}

export function setAiLearnerExclusion(input: {
  user_id: number
  cohort_id?: number | null
  feature_key?: 'grading' | 'study_helper'
}) {
  return api.setAiLearnerExclusion(input)
}

export function clearAiLearnerExclusion(exclusionId: number) {
  return api.clearAiLearnerExclusion(exclusionId)
}

export function isLinkSubmissionType(submissionType: string | null | undefined): boolean {
  return submissionType === 'repo_url_submission' || submissionType === 'repo_and_live_url_submission'
}

export const AI_GRADING_SEGMENT_LABELS: Record<string, string> = {
  written_answer: 'Written answer',
  reflection_notes: 'Reflection notes',
  attested_excerpt: 'Instructor-provided excerpt',
}

export const AI_GRADING_STALE_REASON_LABELS: Record<string, string> = {
  not_latest_attempt: 'The student submitted a newer attempt.',
  exercise_not_approved: 'This exercise is no longer approved for AI grading.',
  code_runner_enabled: 'In-browser code checks were enabled for this exercise.',
  exercise_format_changed: 'The exercise submission format changed.',
  fingerprint_changed: 'The submission, rubric, grading scale, or exercise settings changed.',
}

export const AI_GRADING_INSUFFICIENT_REASON_COPY: Record<string, string> = {
  empty_written_submission: 'The written submission has no text to review. You can still grade manually or request Redo.',
  bare_link_insufficient_evidence: 'This link submission has no notes or excerpt yet. Paste an excerpt from the linked work to preview, or grade manually (Redo remains available).',
  external_artifact_excerpt_required: 'One or more rubric items require evidence from the linked work itself, not reflection notes alone. Paste an excerpt from the linked work, or grade manually (Redo remains available).',
  incomplete_verified_rubric_evidence: 'Not every rubric item had verified supporting quotes, so no grade was suggested. You can still grade manually or request Redo.',
}

export const AI_GRADING_REDACTION_CATEGORY_LABELS: Record<string, string> = {
  email: 'email addresses',
  phone: 'phone numbers',
  secret: 'credentials or keys',
  api_key: 'API keys',
  token: 'access tokens',
  password: 'passwords',
  ssn: 'identification numbers',
  learner_name: 'student names',
  learner_handle: 'student handles',
  learner_id: 'account identifiers',
  url: 'links',
  ip_address: 'network addresses',
}

export const AI_GRADING_BLOCK_REASON_COPY: Record<string, string> = {
  secret_detected: 'Possible credentials or API keys were detected.',
  private_key_detected: 'A private key was detected.',
  sensitive_data_detected: 'Sensitive personal details could not be safely removed.',
  invalid_encoding: 'The text contains unreadable characters.',
  input_bound_exceeded: 'The text exceeds the size limit for AI review. Include a shorter excerpt or grade manually.',
}

export const AI_GRADING_INELIGIBLE_REASON_COPY: Record<string, string> = {
  exercise_not_approved: 'AI grading assistance is not turned on for this exercise.',
  code_runner_enabled: 'This exercise uses in-browser code checks instead of AI grading suggestions.',
  disallowed_submission_type: 'AI grading assistance is not available for this submission format.',
  exercise_format_changed: 'This exercise format changed after approval. An admin needs to review its settings.',
  missing_rubric: 'This exercise needs an active rubric before AI grading suggestions can run.',
  missing_rubric_criteria: 'This exercise rubric needs criteria before AI grading suggestions can run.',
  not_latest_attempt: 'AI grading suggestions are only available for the latest attempt.',
  excerpt_attestation_required: 'Confirm that the pasted excerpt came verbatim from the linked submission before generating.',
  screened_payload_review_required: 'Preview and confirm the screened text before generating a suggestion.',
  screened_payload_changed: 'The text changed after your last preview. Preview again before generating.',
}

export const AI_GRADING_THROTTLE_REASON_COPY: Record<string, string> = {
  budget_exceeded: 'The school AI grading budget for this period has been reached.',
  rollover_budget_exceeded: 'The monthly AI grading budget has been reached.',
  rate_limited: 'The AI grading request limit has been reached.',
}

export const AI_GRADING_THROTTLE_SCOPE_COPY: Record<string, string> = {
  actor_minute: 'Per-minute instructor limit reached.',
  actor_day: 'Daily instructor limit reached.',
  school_minute: 'School-wide per-minute limit reached.',
  attempt_dispatch: 'Maximum AI suggestion requests reached for this submission attempt.',
}

export const AI_GRADING_RETRY_REASON_COPY: Record<string, string> = {
  process_busy: 'The AI grading service is busy right now. Try again in a moment, or continue grading manually.',
  provider_timeout: 'The AI request timed out before finishing. Try again when ready, or continue grading manually.',
  provider_transport_error: 'The connection was interrupted before a suggestion arrived. Try again, or continue grading manually.',
  provider_error: 'The AI provider could not complete this request. Try again, or continue grading manually.',
  provider_interrupted: 'The AI request was interrupted before finishing. Try again, or continue grading manually.',
}

export const AI_GRADING_SCOPE_DENY_CODES = new Set([
  'inactive_school_context',
  'observer_not_allowed',
  'actor_school_context_mismatch',
  'school_not_found',
  'school_scope_mismatch',
  'non_csg_school_outside_phase1_scope',
  'cohort_outside_phase1_pilot_scope',
  'grader_not_authorized',
  'missing_feature_approval',
  'school_switch_disabled',
  'cohort_not_opted_in',
  'unapproved',
  'switches_disabled',
  'permission_revoked',
  'inactive_school',
  'school_mismatch',
])

export const AI_GRADING_PERMISSION_DENY_CODES = new Set([
  'observer_not_allowed',
  'grader_not_authorized',
  'inactive_school_context',
  'actor_school_context_mismatch',
  'permission_revoked',
])
