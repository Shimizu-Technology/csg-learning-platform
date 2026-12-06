// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api } from '../../lib/api'
import type { AiGradingPreviewData, AiGradingSuggestion } from '../../lib/aiGradingApi'
import type { Submission } from '../../types/api'
import { AiGradingSuggestionCard, type AiGradingSuggestionCardProps } from './AiGradingSuggestionCard'

const confirm = vi.hoisted(() => vi.fn().mockResolvedValue(true))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => confirm }))

function makeSubmission(overrides: Partial<Submission> = {}): Submission {
  return {
    id: 101,
    latest_submission_id: 101,
    enrollment_id: 10,
    cohort_id: 4,
    cohort_name: 'CSG Pilot Cohort',
    user_id: 20,
    user_name: 'Alex Rivera',
    content_block_id: 8,
    submission_type: 'text_submission',
    text: 'if (age < 12) return 8; else return 15;',
    grade: null,
    grading_scale: 'letter_abc_redo',
    feedback: null,
    graded_by: null,
    graded_at: null,
    num_submissions: 1,
    created_at: '2026-12-06T00:00:00Z',
    updated_at: '2026-12-06T00:00:00.000000Z',
    content_block_title: 'Ticket prices',
    content_block_type: 'exercise',
    lesson_id: 30,
    lesson_title: 'Conditionals',
    module_id: 2,
    module_name: 'JavaScript',
    module_position: 1,
    course_delivery: 'program',
    week_number: 2,
    filename: null,
    language_hint: null,
    github_issue_url: null,
    github_code_url: null,
    repo_url: null,
    pr_url: null,
    live_url: null,
    branch: null,
    commit_sha: null,
    notes: null,
    submission_config: {},
    rubric: {
      id: 5,
      title: 'Conditionals rubric',
      description: null,
      criteria: [
        { id: 10, title: 'Branch logic', description: '', objective_code: null, rating: null, feedback: null },
        { id: 11, title: 'Edge cases', description: '', objective_code: null, rating: null, feedback: null },
      ],
    },
    ...overrides,
  }
}

function makePreview(overrides: Partial<AiGradingPreviewData> = {}): AiGradingPreviewData {
  return {
    status: 'ok',
    safe_reason: null,
    eligible_for_provider: true,
    submission_type: 'text_submission',
    requires_excerpt_attestation: false,
    screened_payload_digest: 'sha256:screened-digest-1',
    preview: {
      blocked: false,
      block_reasons: [],
      screened_payload_digest: 'sha256:screened-digest-1',
      segments: [
        {
          id: 'written_answer',
          label: 'Written answer',
          screened_text: 'if (age < 12) return 8; // contact [REDACTED:email]',
          redaction_count: 1,
          redaction_categories: { email: 1 },
        },
      ],
      redaction_summary: {
        total_count: 1,
        evidence_count: 1,
        instructional_context_count: 0,
        by_category: { email: 1 },
        by_segment: { written_answer: 1 },
      },
    },
    ...overrides,
  }
}

function makeSuggestion(overrides: Partial<AiGradingSuggestion> = {}): AiGradingSuggestion {
  return {
    id: 555,
    submission_id: 101,
    attempt_number: 1,
    status: 'ready',
    safe_reason: null,
    stale: false,
    stale_reasons: [],
    recommended_grade: 'B',
    draft_feedback: 'Clear conditional logic. Check age 65 boundary.',
    criterion_ratings: [
      {
        criterion_id: 10,
        criterion_title: 'Branch logic',
        rating: 'meets',
        evidence_kind: 'written_answer',
        quotes: [
          {
            segment_id: 'written_answer',
            segment_label: 'Written answer',
            quote: 'if (age < 12) return 8',
            start: 0,
            end: 22,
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
            start: 24,
            end: 38,
          },
        ],
      },
    ],
    validated_claims: [
      {
        criterion_id: 10,
        claim: 'Handles the child fare branch accurately.',
        quotes: [],
      },
    ],
    evidence_segments: [],
    validation_outcome: null,
    exercise_config_version: 2,
    model: 'claude-sonnet',
    prompt_version: 'v1',
    teaching_guide_version: 'tg-1',
    content_expires_at: '2026-12-20T00:00:00Z',
    created_at: '2026-12-06T00:00:00Z',
    updated_at: '2026-12-06T00:00:00Z',
    ...overrides,
  }
}

let container: HTMLDivElement
let root: Root

beforeEach(() => {
  confirm.mockReset().mockResolvedValue(true)
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
})

afterEach(() => {
  act(() => root.unmount())
  container.remove()
  vi.restoreAllMocks()
})

function renderCard(overrides: Partial<AiGradingSuggestionCardProps> = {}) {
  const props: AiGradingSuggestionCardProps = {
    submission: makeSubmission(),
    suggestion: null,
    excluded: false,
    disabled: false,
    currentGrade: null,
    currentCriteria: {
      10: { rating: null, feedback: '' },
      11: { rating: null, feedback: '' },
    },
    currentFeedback: '',
    onSuggestionChange: vi.fn(),
    onRefreshSuggestion: vi.fn().mockResolvedValue(undefined),
    onUseGrade: vi.fn(),
    onInsertFeedback: vi.fn(),
    onDismissed: vi.fn(),
    ...overrides,
  }
  act(() => {
    root.render(
      <MemoryRouter>
        <AiGradingSuggestionCard {...props} />
      </MemoryRouter>,
    )
  })
  return props
}

const buttonNamed = (text: string) =>
  [...container.querySelectorAll('button')].find((button) => button.textContent?.trim() === text)

function setTextareaValue(textarea: HTMLTextAreaElement, value: string) {
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')?.set
  setter?.call(textarea, value)
  textarea.dispatchEvent(new Event('input', { bubbles: true }))
}

describe('AiGradingSuggestionCard', () => {
  it('shows instructor disclosure, enforces preview + review confirmation before generating, and blocks double-clicks', async () => {
    const previewSpy = vi.spyOn(api, 'previewAiGradingSuggestion').mockResolvedValue({
      data: makePreview(),
      error: null,
      status: 200,
    })
    let resolveGenerate!: (value: Awaited<ReturnType<typeof api.generateAiGradingSuggestion>>) => void
    const generateSpy = vi.spyOn(api, 'generateAiGradingSuggestion').mockImplementation(
      () => new Promise((resolve) => { resolveGenerate = resolve }),
    )

    const props = renderCard()

    // Instructor notice aligns with spec copy, uses "student" terminology, and opens privacy notice in a new tab.
    const disclosure = container.querySelector('[data-ai-instructor-disclosure]')
    expect(disclosure?.textContent).toContain('Anthropic’s Claude API')
    expect(disclosure?.textContent).toContain('when a student asks to opt out')
    expect(disclosure?.textContent).toContain('Hafa Class logs who requested the suggestion')
    const privacyLink = disclosure?.querySelector<HTMLAnchorElement>('a[href="/privacy"]')
    expect(privacyLink?.textContent).toContain('privacy notice')
    expect(privacyLink?.textContent).toContain('(opens in a new tab)')
    expect(privacyLink?.getAttribute('target')).toBe('_blank')
    expect(privacyLink?.getAttribute('rel')).toContain('noopener')

    // N6: Header does not duplicate an "AI-suggested" badge next to the "AI-suggested review" heading.
    const headerBadges = [...container.querySelectorAll('h3 + span, h3 ~ span')].map((el) => el.textContent?.trim())
    expect(headerBadges).not.toContain('AI-suggested')

    // Generate is disabled until preview + confirmation.
    const generateBtn = buttonNamed('Generate suggestion')!
    expect(generateBtn.disabled).toBe(true)

    // Step 1: Preview screened text.
    await act(async () => {
      buttonNamed('Preview screened text')!.click()
    })
    expect(previewSpy).toHaveBeenCalledWith(101, undefined)
    expect(container.querySelector('[data-ai-screened-preview]')?.textContent).toContain('1 redacted')
    expect(container.querySelector('[data-ai-screened-preview]')?.textContent).toContain('1 email addresses')
    expect(container.querySelector('[data-ai-preview-segment="written_answer"]')?.textContent).toContain('[REDACTED:email]')

    // Still disabled before checking screened payload review box.
    expect(buttonNamed('Generate suggestion')!.disabled).toBe(true)

    const reviewCheckbox = container.querySelector<HTMLInputElement>('input[type="checkbox"]')!
    await act(async () => {
      reviewCheckbox.click()
    })
    expect(buttonNamed('Generate suggestion')!.disabled).toBe(false)

    // Double-click guard: two rapid clicks dispatch only one request and show Generating state.
    await act(async () => {
      const btn = buttonNamed('Generate suggestion')!
      btn.click()
      btn.click()
    })
    expect(generateSpy).toHaveBeenCalledTimes(1)
    expect(generateSpy).toHaveBeenCalledWith(101, {
      screened_payload_reviewed: true,
      screened_payload_digest: 'sha256:screened-digest-1',
    })
    expect(container.querySelector('[data-ai-grading-generating]')?.textContent).toContain(
      'You can keep grading manually below.',
    )
    expect(buttonNamed('Generating…')?.disabled).toBe(true)

    const readySuggestion = makeSuggestion()
    await act(async () => {
      resolveGenerate({
        data: { status: 'ready', safe_reason: null, coalesced: false, suggestion: readySuggestion },
        error: null,
        status: 200,
      })
    })
    expect(props.onSuggestionChange).toHaveBeenCalledWith(readySuggestion)
  })

  it('requires Instructor-provided excerpt origin confirmation on link submissions and resets confirmation when excerpt changes', async () => {
    const previewSpy = vi.spyOn(api, 'previewAiGradingSuggestion').mockResolvedValue({
      data: makePreview({
        submission_type: 'repo_url_submission',
        requires_excerpt_attestation: true,
        screened_payload_digest: 'sha256:link-digest',
        preview: {
          blocked: false,
          block_reasons: [],
          screened_payload_digest: 'sha256:link-digest',
          segments: [
            {
              id: 'attested_excerpt',
              label: 'Instructor-provided excerpt',
              screened_text: 'export function price(age) { return age < 12 ? 8 : 15 }',
              redaction_count: 0,
              redaction_categories: {},
            },
          ],
          redaction_summary: {
            total_count: 0,
            evidence_count: 0,
            instructional_context_count: 0,
            by_category: {},
            by_segment: {},
          },
        },
      }),
      error: null,
      status: 200,
    })
    const generateSpy = vi.spyOn(api, 'generateAiGradingSuggestion').mockResolvedValue({
      data: { status: 'ready', safe_reason: null, coalesced: false, suggestion: makeSuggestion() },
      error: null,
      status: 200,
    })

    renderCard({
      submission: makeSubmission({
        submission_type: 'repo_url_submission',
        repo_url: 'https://github.com/student/ticket-prices',
        text: null,
      }),
    })

    const excerptInput = container.querySelector('textarea')!
    expect(container.textContent).toContain('Instructor-provided excerpt')

    await act(async () => {
      setTextareaValue(excerptInput, 'export function price(age) { return age < 12 ? 8 : 15 }')
    })

    await act(async () => {
      buttonNamed('Preview screened text')!.click()
    })
    expect(previewSpy).toHaveBeenCalledWith(101, {
      attested_excerpt: 'export function price(age) { return age < 12 ? 8 : 15 }',
    })

    const checkboxes = [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
    expect(checkboxes).toHaveLength(2)

    // Checking only preview confirmation still leaves Generate disabled until origin attestation is checked.
    await act(async () => {
      checkboxes[1].click()
    })
    expect(buttonNamed('Generate suggestion')!.disabled).toBe(true)

    await act(async () => {
      checkboxes[0].click()
    })
    expect(buttonNamed('Generate suggestion')!.disabled).toBe(false)

    // Editing the excerpt invalidates preview AND origin confirmation.
    await act(async () => {
      setTextareaValue(excerptInput, 'export function price(age) { return age <= 12 ? 8 : 15 }')
    })
    expect(container.querySelector('[data-ai-screened-preview]')).toBeNull()
    expect(buttonNamed('Generate suggestion')!.disabled).toBe(true)
    const originBoxAfterEdit = container.querySelector<HTMLInputElement>('input[type="checkbox"]')!
    expect(originBoxAfterEdit.checked).toBe(false)

    // Re-preview and check both confirmations to generate with attested_excerpt_confirmed: true.
    await act(async () => {
      buttonNamed('Preview screened text')!.click()
    })
    const reBoxes = [...container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
    await act(async () => {
      reBoxes[0].click()
      reBoxes[1].click()
    })
    await act(async () => {
      buttonNamed('Generate suggestion')!.click()
    })
    expect(generateSpy).toHaveBeenCalledWith(101, {
      screened_payload_reviewed: true,
      screened_payload_digest: 'sha256:link-digest',
      attested_excerpt: 'export function price(age) { return age <= 12 ? 8 : 15 }',
      attested_excerpt_confirmed: true,
    })
  })

  it('renders 429 budget denial with server code and school-local resets_at, and 503/timeout with Try again', async () => {
    vi.spyOn(api, 'previewAiGradingSuggestion').mockResolvedValue({
      data: makePreview(),
      error: null,
      status: 200,
    })
    const generateSpy = vi
      .spyOn(api, 'generateAiGradingSuggestion')
      .mockResolvedValueOnce({
        data: null,
        error: 'AI grading limit reached; try again later',
        errorCode: 'budget_exceeded',
        resetsAt: '2026-12-07T14:00:00Z',
        status: 429,
        errorKind: 'unknown',
      })
      .mockResolvedValueOnce({
        data: null,
        error: 'Busy',
        safeReason: 'process_busy',
        status: 503,
        errorKind: 'server',
      })
      .mockResolvedValueOnce({
        data: null,
        error: 'Request timed out.',
        errorKind: 'timeout',
      })

    renderCard()

    await act(async () => {
      buttonNamed('Preview screened text')!.click()
    })
    await act(async () => {
      container.querySelector<HTMLInputElement>('input[type="checkbox"]')!.click()
    })

    // 429 budget denial
    await act(async () => {
      buttonNamed('Generate suggestion')!.click()
    })
    const throttleAlert = container.querySelector('[data-ai-grading-error="throttle"]')
    expect(throttleAlert?.getAttribute('data-ai-grading-error-code')).toBe('budget_exceeded')
    expect(throttleAlert?.textContent).toContain('school AI grading budget')
    expect(container.querySelector('[data-ai-grading-reset-at]')?.textContent).toContain('ChST')
    expect(throttleAlert?.textContent).toContain('Manual grading remains available.')

    // 503 busy -> Try again button
    await act(async () => {
      buttonNamed('Generate suggestion')!.click()
    })
    expect(container.querySelector('[data-ai-grading-error="retry"]')?.textContent).toContain('busy right now')
    expect(buttonNamed('Try again')).toBeDefined()

    // Clicking Try again -> timeout error keeps Try again available
    await act(async () => {
      buttonNamed('Try again')!.click()
    })
    expect(generateSpy).toHaveBeenCalledTimes(3)
    expect(container.querySelector('[data-ai-grading-error="retry"]')?.textContent).toContain('timed out')
    expect(buttonNamed('Try again')).toBeDefined()
  })

  it('asks explicit confirmation before overwriting conflicting manual grade/rubric ratings and supports independent Insert feedback and Dismiss', async () => {
    const suggestion = makeSuggestion({
      validation_outcome: { some_evidence_unverified: true },
    })
    const dismissSpy = vi.spyOn(api, 'dismissAiGradingSuggestion').mockResolvedValue({
      data: {
        suggestion: { ...suggestion, status: 'dismissed' },
        decision_event: null,
      },
      error: null,
      status: 200,
    })

    confirm.mockResolvedValueOnce(false).mockResolvedValueOnce(true)
    const props = renderCard({
      suggestion,
      currentGrade: 'A',
      currentCriteria: {
        10: { rating: 'exceeds', feedback: '' },
        11: { rating: 'developing', feedback: '' },
      },
      currentFeedback: 'Good variable names.',
    })

    expect(container.querySelector('[data-ai-grading-unverified]')?.textContent).toContain(
      'Some evidence could not be verified',
    )

    // First click cancelled -> does not overwrite manual grade/ratings.
    await act(async () => {
      buttonNamed('Use grade')!.click()
    })
    expect(confirm).toHaveBeenCalledTimes(1)
    expect(confirm.mock.calls[0][0].description).toContain('Grade: A to B')
    expect(confirm.mock.calls[0][0].description).toContain('Branch logic: Exceeds to Meets')
    expect(props.onUseGrade).not.toHaveBeenCalled()

    // Second click confirmed -> populates grade/ratings.
    await act(async () => {
      buttonNamed('Use grade')!.click()
    })
    expect(props.onUseGrade).toHaveBeenCalledWith(suggestion)

    // Insert feedback works independently and appends to existing manual feedback.
    await act(async () => {
      buttonNamed('Insert feedback')!.click()
    })
    expect(props.onInsertFeedback).toHaveBeenCalledWith(
      suggestion,
      'Good variable names.\n\nClear conditional logic. Check age 65 boundary.',
      {
        insertedText: 'Clear conditional logic. Check age 65 boundary.',
        previousFeedback: 'Good variable names.',
      },
    )

    // Dismiss calls dismiss endpoint independently.
    await act(async () => {
      buttonNamed('Dismiss')!.click()
    })
    expect(dismissSpy).toHaveBeenCalledWith(101, { suggestion_id: 555 })
    expect(props.onDismissed).toHaveBeenCalled()
  })

  it('requires explicit confirmation before copying a stale suggestion and hides controls when excluded', async () => {
    const staleSuggestion = makeSuggestion({
      stale: true,
      stale_reasons: ['fingerprint_changed'],
    })
    confirm.mockResolvedValueOnce(false).mockResolvedValueOnce(true)
    const props = renderCard({
      suggestion: staleSuggestion,
      aiStaleBlocked: true,
    })

    expect(container.querySelector('[data-ai-grading-stale-banner]')?.textContent).toContain('Out of date')
    expect(container.querySelector('[data-ai-grading-stale-blocked]')?.textContent).toContain(
      'Unconfirmed AI-filled items were cleared while keeping your manual edits.',
    )

    // Cancel stale copy -> does nothing.
    await act(async () => {
      buttonNamed('Use grade')!.click()
    })
    expect(props.onUseGrade).not.toHaveBeenCalled()

    // Confirm stale copy -> passes staleConfirmed: true.
    await act(async () => {
      buttonNamed('Use grade')!.click()
    })
    expect(props.onUseGrade).toHaveBeenCalledWith(staleSuggestion, { staleConfirmed: true })

    // Excluded hides unpublished suggestion and removes Preview/Generate controls.
    renderCard({
      suggestion: null,
      excluded: true,
    })
    expect(container.querySelector('[data-ai-grading-excluded]')?.textContent).toContain(
      'Manual grading only is active for this student.',
    )
    expect(buttonNamed('Preview screened text')).toBeUndefined()
    expect(buttonNamed('Generate suggestion')).toBeUndefined()
  })

  it('hides the Preview/Generate form while suggestion status is pending', async () => {
    const props = renderCard({
      suggestion: makeSuggestion({
        status: 'pending',
        recommended_grade: null,
        draft_feedback: null,
        criterion_ratings: [],
        validated_claims: [],
      }),
    })

    expect(container.querySelector('[data-ai-grading-card="generating"]')).not.toBeNull()
    expect(container.querySelector('[data-ai-grading-generating]')?.textContent).toContain(
      'Generating AI-suggested review…',
    )
    expect(buttonNamed('Check status')).toBeDefined()
    expect(buttonNamed('Preview screened text')).toBeUndefined()
    expect(buttonNamed('Generate suggestion')).toBeUndefined()

    await act(async () => {
      buttonNamed('Check status')!.click()
    })
    expect(props.onRefreshSuggestion).toHaveBeenCalledTimes(1)
  })
})
