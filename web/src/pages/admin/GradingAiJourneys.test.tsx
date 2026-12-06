// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { withLeaveGuard } from '../../test/TestRouter'
import { api } from '../../lib/api'
import type { AiGradingPreviewData, AiGradingSuggestion, AiLearnerExclusion } from '../../lib/aiGradingApi'
import {
  gradingDraftKey,
  readGradingDraft,
  resetGradingDraftViewerForTests,
  setGradingDraftViewer,
} from '../../lib/gradingDrafts'
import { signOutViewer } from '../../lib/signOutViewer'
import type { Submission, SubmissionGradeSuggestion } from '../../types/api'
import { Grading } from './Grading'
import { SubmissionReviewPanel } from '../../components/admin/SubmissionReviewPanel'

const toast = vi.hoisted(() => ({ error: vi.fn(), success: vi.fn() }))
const confirm = vi.hoisted(() => vi.fn().mockResolvedValue(true))
const authState = vi.hoisted(() => ({
  user: { id: 7, is_staff: true, is_admin: false, role: 'instructor' } as {
    id: number
    is_staff: boolean
    is_admin: boolean
    role: string
  },
  // Mirrors real /api/v1/session where FeatureSwitches::SERVER_ONLY omits ai_grading_assistant.
  schoolFeatures: {} as Record<string, boolean>,
}))

vi.mock('../../contexts/ToastContext', () => ({ useToast: () => toast }))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => confirm }))
vi.mock('../../contexts/AuthContext', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../contexts/AuthContext')>()
  return {
    ...actual,
    useAuthContext: () => ({
      ...actual.useAuthContext(),
      user: authState.user as never,
      schoolFeatures: authState.schoolFeatures,
    }),
  }
})
vi.mock('../../components/admin/StudentContextDrawer', () => ({ StudentContextDrawer: () => null }))
vi.mock('../../components/shared/CodeRunner', () => ({ CodeRunner: () => null }))

function makeSubmission(overrides: Partial<Submission> = {}): Submission {
  return {
    id: 501,
    latest_submission_id: 501,
    enrollment_id: 11,
    cohort_id: 4,
    cohort_name: 'CSG Pilot Cohort',
    user_id: 20,
    user_name: 'Alex Rivera',
    content_block_id: 88,
    submission_type: 'text_submission',
    text: 'if (age < 12) return 8; else return 15;',
    grade: null,
    grading_scale: 'letter_abc_redo',
    feedback: null,
    graded_by: null,
    graded_at: null,
    num_submissions: 1,
    created_at: '2026-12-06T00:00:00Z',
    updated_at: '2026-12-06T00:00:00.123456Z',
    content_block_title: 'Ticket prices',
    content_block_type: 'exercise',
    lesson_id: 30,
    lesson_title: 'Make Decisions',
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
      id: 9,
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
    screened_payload_digest: 'sha256:journey-digest-1',
    preview: {
      blocked: false,
      block_reasons: [],
      screened_payload_digest: 'sha256:journey-digest-1',
      segments: [
        {
          id: 'written_answer',
          label: 'Written answer',
          screened_text: 'if (age < 12) return 8; else return 15;',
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
    ...overrides,
  }
}

function makeSuggestion(overrides: Partial<AiGradingSuggestion> = {}): AiGradingSuggestion {
  return {
    id: 901,
    submission_id: 501,
    attempt_number: 1,
    status: 'ready',
    safe_reason: null,
    stale: false,
    stale_reasons: [],
    recommended_grade: 'B',
    draft_feedback: 'Clean branching for child fares. Add a check for senior discounts.',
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
    validated_claims: [],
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

function makeExclusion(overrides: Partial<AiLearnerExclusion> = {}): AiLearnerExclusion {
  return {
    id: 301,
    school_id: 1,
    feature_key: 'grading',
    user_id: 20,
    active: true,
    set_by_user_id: 7,
    set_at: '2026-12-06T01:00:00Z',
    cleared_by_user_id: null,
    cleared_at: null,
    created_at: '2026-12-06T01:00:00Z',
    updated_at: '2026-12-06T01:00:00Z',
    ...overrides,
  }
}

let container: HTMLDivElement
let root: Root

const settle = () => act(async () => new Promise<void>((resolve) => setTimeout(resolve, 0)))
const buttonNamed = (name: string) =>
  [...container.querySelectorAll('button')].find((button) => button.textContent?.trim() === name)

function setTextareaValue(textarea: HTMLTextAreaElement, value: string) {
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')?.set
  setter?.call(textarea, value)
  textarea.dispatchEvent(new Event('input', { bubbles: true }))
}

beforeEach(() => {
  authState.user = { id: 7, is_staff: true, is_admin: false, role: 'instructor' }
  authState.schoolFeatures = {}
  setGradingDraftViewer(7)
  confirm.mockReset().mockResolvedValue(true)
  toast.success.mockClear()
  toast.error.mockClear()
  window.localStorage.setItem('csg-editor-preferences:7', JSON.stringify({ mode: 'markdown', enterSends: true }))
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
  vi.spyOn(api, 'getFeedbackSnippets').mockResolvedValue({ data: { feedback_snippets: [] }, error: null } as never)
  Element.prototype.scrollIntoView = vi.fn()
  window.matchMedia = vi.fn().mockReturnValue({ matches: true, addEventListener: vi.fn(), removeEventListener: vi.fn() })
})

afterEach(() => {
  act(() => root.unmount())
  container.remove()
  resetGradingDraftViewerForTests()
  window.localStorage.clear()
  vi.restoreAllMocks()
})

async function renderPanel(submission: Submission) {
  vi.spyOn(api, 'getSubmission').mockResolvedValue({ data: { submission }, error: null })
  const router = createMemoryRouter(
    withLeaveGuard([
      {
        path: '/admin/submissions/:id',
        element: <SubmissionReviewPanel submissionId={submission.id} navigationContext={{ returnTo: '/admin/grading' }} />,
      },
      { path: '/privacy', element: <p>Privacy page</p> },
    ]),
    { initialEntries: [`/admin/submissions/${submission.id}`] },
  )
  await act(async () => root.render(<RouterProvider router={router} />))
  await settle()
  return router
}

describe('Phase 1 responsive-web AI grading journeys (Issue #665)', () => {
  it('Journey 1: zero auto-generation on load, preview -> confirm -> generate -> separate Use grade & Insert feedback -> Save grade attribution', async () => {
    const submission = makeSubmission()
    const showSpy = vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: { suggestion: null },
      error: null,
      status: 200,
    })
    const previewSpy = vi.spyOn(api, 'previewAiGradingSuggestion').mockResolvedValue({
      data: makePreview(),
      error: null,
      status: 200,
    })
    const generateSpy = vi.spyOn(api, 'generateAiGradingSuggestion').mockResolvedValue({
      data: { status: 'ready', safe_reason: null, coalesced: false, suggestion: makeSuggestion() },
      error: null,
      status: 200,
    })
    const gradeSpy = vi.spyOn(api, 'gradeSubmission').mockImplementation(async (_id, payload) => ({
      data: { submission: { ...submission, grade: payload.grade, feedback: payload.feedback || null } },
      error: null,
    }))

    await renderPanel(submission)

    // Only GET show runs on open; zero auto-generation.
    expect(showSpy).toHaveBeenCalledTimes(1)
    expect(previewSpy).not.toHaveBeenCalled()
    expect(generateSpy).not.toHaveBeenCalled()
    expect(container.querySelector('[data-ai-grading-card="idle"]')).not.toBeNull()

    // Preview -> confirm -> Generate suggestion.
    await act(async () => {
      buttonNamed('Preview screened text')!.click()
    })
    await settle()
    await act(async () => {
      container.querySelector<HTMLInputElement>('[data-ai-screened-preview] input[type="checkbox"]')!.click()
    })
    await act(async () => {
      buttonNamed('Generate suggestion')!.click()
    })
    await settle()
    expect(generateSpy).toHaveBeenCalledTimes(1)
    expect(container.querySelector('[data-ai-recommended-grade="B"]')).not.toBeNull()

    // Use grade populates rubric + grade, then instructor edits one rubric criterion -> grade_disposition: 'edited'.
    await act(async () => {
      buttonNamed('Use grade')!.click()
    })
    const branchRow = container.querySelector('#rubric [data-criterion-id="10"]')!
    const exceedsBtn = [...branchRow.querySelectorAll('button')].find((btn) => btn.textContent?.trim() === 'Exceeds')!
    await act(async () => {
      exceedsBtn.click()
    })

    // Insert feedback independently -> feedback_disposition: 'adopted'.
    await act(async () => {
      buttonNamed('Insert feedback')!.click()
    })

    await act(async () => {
      buttonNamed('Save grade')!.click()
    })
    await settle()

    expect(gradeSpy).toHaveBeenCalledWith(
      501,
      expect.objectContaining({
        grade: 'B',
        feedback: 'Clean branching for child fares. Add a check for senior discounts.',
        ai_grading_attribution: {
          suggestion_id: 901,
          grade_disposition: 'edited',
          feedback_disposition: 'adopted',
          stale_confirmed: false,
        },
      }),
    )
  })

  it('Journey 1 (workbench Save and next + manual grading stays usable during Generating)', async () => {
    const first = makeSubmission({ id: 501, latest_submission_id: 501, user_name: 'Alex Rivera' })
    const second = makeSubmission({ id: 502, latest_submission_id: 502, user_id: 21, user_name: 'Blair Cruz' })
    let store = [first, second]

    vi.spyOn(api, 'getSubmissions').mockImplementation(async () => ({
      data: { submissions: store.map((item) => ({ ...item })) },
      error: null,
    }))
    vi.spyOn(api, 'getSubmission').mockImplementation(async (id) => ({
      data: { submission: { ...store.find((item) => item.id === id)! } },
      error: null,
    }))
    vi.spyOn(api, 'getCohorts').mockResolvedValue({
      data: { cohorts: [{ id: 4, name: 'CSG Pilot Cohort', curriculum_name: 'Web' }] },
      error: null,
    } as never)
    vi.spyOn(api, 'getRecordRelated').mockResolvedValue({
      data: { related: { type: 'submission', id: 501, context: { cohort: { id: 4, name: 'CSG Pilot Cohort' } }, items: [] } },
      error: null,
    } as never)
    vi.spyOn(api, 'getAiGradingSuggestion').mockImplementation(async (id) => ({
      data: { suggestion: id === 501 ? makeSuggestion({ id: 901, submission_id: 501 }) : null },
      error: null,
      status: 200,
    }))
    vi.spyOn(api, 'previewAiGradingSuggestion').mockResolvedValue({
      data: makePreview(),
      error: null,
      status: 200,
    })
    // Keep generate in flight on second submission to prove manual grading remains usable during Generating.
    vi.spyOn(api, 'generateAiGradingSuggestion').mockImplementation(
      () => new Promise(() => {}),
    )
    const gradeSpy = vi.spyOn(api, 'gradeSubmission').mockImplementation(async (id, payload) => {
      store = store.map((item) => (item.id === id ? { ...item, grade: payload.grade, feedback: payload.feedback || null } : item))
      return { data: { submission: { ...store.find((item) => item.id === id)! } }, error: null }
    })

    const router = createMemoryRouter(
      withLeaveGuard([{ path: '/admin/grading', element: <Grading /> }]),
      { initialEntries: ['/admin/grading?submission=501'] },
    )
    await act(async () => root.render(<RouterProvider router={router} />))
    await settle()

    // On first submission: click Use grade only (no Insert feedback) and click Save and next.
    await act(async () => {
      buttonNamed('Use grade')!.click()
    })
    await act(async () => {
      buttonNamed('Save and next')!.click()
    })
    await settle()

    expect(gradeSpy).toHaveBeenCalledWith(
      501,
      expect.objectContaining({
        grade: 'B',
        ai_grading_attribution: {
          suggestion_id: 901,
          grade_disposition: 'adopted',
          feedback_disposition: 'unused',
          stale_confirmed: false,
        },
      }),
    )

    // Now on second submission (502): start Generating (stays in flight) and still grade manually + Save grade!
    await act(async () => {
      buttonNamed('Preview screened text')!.click()
    })
    await settle()
    await act(async () => {
      container.querySelector<HTMLInputElement>('[data-ai-screened-preview] input[type="checkbox"]')!.click()
    })
    await act(async () => {
      buttonNamed('Generate suggestion')!.click()
    })
    expect(container.querySelector('[data-ai-grading-generating]')).not.toBeNull()

    // Rate both criteria manually and choose A while AI is still generating.
    const row10 = container.querySelector('#rubric [data-criterion-id="10"]')!
    const row11 = container.querySelector('#rubric [data-criterion-id="11"]')!
    await act(async () => {
      ;[...row10.querySelectorAll('button')].find((btn) => btn.textContent?.trim() === 'Exceeds')!.click()
    })
    await act(async () => {
      ;[...row11.querySelectorAll('button')].find((btn) => btn.textContent?.trim() === 'Exceeds')!.click()
    })
    await act(async () => {
      buttonNamed('Save grade')!.click()
    })
    await settle()
    expect(gradeSpy).toHaveBeenCalledWith(502, expect.objectContaining({ grade: 'A' }))
  })

  it('Journey 2: link submission handles bare-link insufficient evidence, then Instructor-provided excerpt + origin confirmation', async () => {
    const linkSubmission = makeSubmission({
      id: 601,
      latest_submission_id: 601,
      submission_type: 'repo_url_submission',
      text: null,
      repo_url: 'https://github.com/student/ticket-app',
    })
    vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: { suggestion: null },
      error: null,
      status: 200,
    })
    const previewSpy = vi
      .spyOn(api, 'previewAiGradingSuggestion')
      .mockResolvedValueOnce({
        data: makePreview({
          status: 'insufficient_evidence',
          safe_reason: 'bare_link_insufficient_evidence',
          eligible_for_provider: false,
          submission_type: 'repo_url_submission',
          screened_payload_digest: null,
        }),
        error: null,
        status: 200,
      })
      .mockResolvedValueOnce({
        data: makePreview({
          submission_type: 'repo_url_submission',
          requires_excerpt_attestation: true,
          screened_payload_digest: 'sha256:link-digest-2',
        }),
        error: null,
        status: 200,
      })
    const generateSpy = vi.spyOn(api, 'generateAiGradingSuggestion').mockResolvedValue({
      data: {
        status: 'ready',
        safe_reason: null,
        coalesced: false,
        suggestion: makeSuggestion({ id: 902, submission_id: 601 }),
      },
      error: null,
      status: 200,
    })

    await renderPanel(linkSubmission)

    // Bare link preview shows insufficient evidence and keeps manual Redo available.
    await act(async () => {
      buttonNamed('Preview screened text')!.click()
    })
    await settle()
    expect(container.querySelector('[data-ai-grading-insufficient]')?.textContent).toContain('Redo remains available')

    // Paste excerpt, re-preview, confirm BOTH origin + screened review, then generate.
    const excerptBox = container.querySelector<HTMLTextAreaElement>('[data-ai-grading-card] textarea')!
    await act(async () => {
      setTextareaValue(excerptBox, 'function price(age) { return age < 12 ? 8 : 15; }')
    })
    await act(async () => {
      buttonNamed('Preview screened text')!.click()
    })
    await settle()
    expect(previewSpy).toHaveBeenLastCalledWith(601, {
      attested_excerpt: 'function price(age) { return age < 12 ? 8 : 15; }',
    })

    const boxes = [...container.querySelectorAll<HTMLInputElement>('[data-ai-grading-card] input[type="checkbox"]')]
    expect(boxes).toHaveLength(2)
    await act(async () => {
      boxes[0].click()
      boxes[1].click()
    })
    await act(async () => {
      buttonNamed('Generate suggestion')!.click()
    })
    await settle()

    expect(generateSpy).toHaveBeenCalledWith(601, {
      screened_payload_reviewed: true,
      screened_payload_digest: 'sha256:link-digest-2',
      attested_excerpt: 'function price(age) { return age < 12 ? 8 : 15; }',
      attested_excerpt_confirmed: true,
    })
    expect(container.querySelector('[data-ai-recommended-grade="B"]')).not.toBeNull()
  })

  it('Journey 3: Manual grading only sets/clears school-scoped exclusion and hides/disables AI immediately, while observers and unauthorized graders see nothing', async () => {
    const submission = makeSubmission()
    vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: { suggestion: makeSuggestion() },
      error: null,
      status: 200,
    })
    const setExclSpy = vi.spyOn(api, 'setAiLearnerExclusion').mockResolvedValue({
      data: { exclusion: makeExclusion() },
      error: null,
      status: 201,
    })
    const clearExclSpy = vi.spyOn(api, 'clearAiLearnerExclusion').mockResolvedValue({
      data: { exclusion: makeExclusion({ active: false }) },
      error: null,
      status: 200,
    })

    await renderPanel(submission)

    // Suggestion is initially visible; apply Use grade AND type independent manual feedback.
    expect(container.querySelector('[data-ai-recommended-grade="B"]')).not.toBeNull()
    await act(async () => {
      buttonNamed('Use grade')!.click()
    })
    const feedbackBox = container.querySelector<HTMLTextAreaElement>('textarea[placeholder^="Feedback for"]')!
    await act(async () => {
      setTextareaValue(feedbackBox, 'Manual teacher comment.')
    })

    // Turn on Manual grading only -> sets school-scoped exclusion, hides suggestion, strips AI-only grade while preserving manual feedback.
    await act(async () => {
      buttonNamed('Turn on manual grading only')!.click()
    })
    await settle()

    expect(setExclSpy).toHaveBeenCalledWith({
      user_id: 20,
      cohort_id: 4,
      feature_key: 'grading',
    })
    expect(container.querySelector('[data-manual-grading-only="active"]')).not.toBeNull()
    expect(container.querySelector('[data-ai-grading-excluded]')).not.toBeNull()
    expect(container.querySelector('[data-ai-recommended-grade]')).toBeNull()
    expect(buttonNamed('Generate suggestion')).toBeUndefined()
    // Independent manual feedback survived!
    expect(feedbackBox.value).toBe('Manual teacher comment.')

    // Turn off Manual grading only -> clears exclusion and refreshes suggestion.
    await act(async () => {
      buttonNamed('Turn off manual grading only')!.click()
    })
    await settle()
    expect(clearExclSpy).toHaveBeenCalledWith(301)
    expect(container.querySelector('[data-manual-grading-only="inactive"]')).not.toBeNull()
    expect(container.querySelector('[data-ai-recommended-grade="B"]')).not.toBeNull()

    // Reload when already excluded (403 learner_excluded -> fetches active exclusion).
    act(() => root.unmount())
    root = createRoot(container)
    vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: null,
      error: 'AI grading suggestion is not available for this submission',
      errorCode: 'learner_excluded',
      status: 403,
      errorKind: 'forbidden',
    })
    const listExclSpy = vi.spyOn(api, 'listAiLearnerExclusions').mockResolvedValue({
      data: { exclusions: [makeExclusion()] },
      error: null,
      status: 200,
    })
    await renderPanel(submission)
    expect(listExclSpy).toHaveBeenCalledWith({ feature_key: 'grading', user_id: 20 })
    expect(container.querySelector('[data-manual-grading-only="active"]')).not.toBeNull()
    expect(container.querySelector('[data-ai-grading-excluded]')).not.toBeNull()

    // Observer: zero AI endpoints called, nothing rendered.
    act(() => root.unmount())
    root = createRoot(container)
    authState.user = { id: 99, is_staff: false, is_admin: false, role: 'observer' }
    const observerShowSpy = vi.spyOn(api, 'getAiGradingSuggestion').mockClear()
    const observerExclSpy = vi.spyOn(api, 'listAiLearnerExclusions').mockClear()
    await renderPanel(submission)
    expect(observerShowSpy).not.toHaveBeenCalled()
    expect(observerExclSpy).not.toHaveBeenCalled()
    expect(container.querySelector('[data-ai-grading-region]')).toBeNull()

    // Unassigned instructor (403 grader_not_authorized): neither toggle nor card rendered, no exclusions call.
    act(() => root.unmount())
    root = createRoot(container)
    authState.user = { id: 8, is_staff: true, is_admin: false, role: 'instructor' }
    vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: null,
      error: 'Not authorized',
      errorCode: 'grader_not_authorized',
      status: 403,
      errorKind: 'forbidden',
    })
    const unauthExclSpy = vi.spyOn(api, 'listAiLearnerExclusions').mockClear()
    await renderPanel(submission)
    expect(unauthExclSpy).not.toHaveBeenCalled()
    expect(container.querySelector('[data-ai-grading-region]')).toBeNull()
  })

  it('Journey 5: persists AI provenance across reloads, strips stale/expired AI content without losing manual edits, clears on sign-out, and keeps GitHub suggestions separate', async () => {
    const githubSuggestion: SubmissionGradeSuggestion = {
      id: 10,
      submission_id: 501,
      enrollment_id: 11,
      content_block_id: 88,
      exercise_check_policy_id: 3,
      policy_version: 2,
      commit_sha: 'a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2',
      outcome: 'suggest_b',
      suggested_grade: 'B',
      reason_code: 'all_required_checks_passed',
      reason_summary: 'All 1 required exercise check(s) passed.',
      evidence: {
        required_checks: ['checks/111.rb'],
        runs: [],
        missing_checks: [],
        untrusted_checks: [],
      },
      evaluated_at: '2026-12-06T00:00:00Z',
      stale_for_current_policy: false,
      stale: false,
      decision: null,
      override_reason: null,
      decided_by_id: null,
      decided_at: null,
      updated_at: '2026-12-06T00:00:00Z',
    }
    const submission = makeSubmission({ grade_suggestion: githubSuggestion })

    vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: { suggestion: makeSuggestion() },
      error: null,
      status: 200,
    })

    await renderPanel(submission)

    // Deterministic GitHub suggestion and AI-suggested review both render independently.
    expect(container.textContent).toContain('All 1 required exercise check(s) passed.')
    expect(container.querySelector('[data-ai-grading-card="ready"]')).not.toBeNull()

    // Apply AI grade + type manual feedback -> wait for 300ms browser draft write.
    await act(async () => {
      buttonNamed('Use grade')!.click()
    })
    const feedbackBox = container.querySelector<HTMLTextAreaElement>('textarea[placeholder^="Feedback for"]')!
    await act(async () => {
      setTextareaValue(feedbackBox, 'Keep this manual feedback across reload.')
    })
    await act(async () => new Promise<void>((resolve) => setTimeout(resolve, 380)))

    const storedBeforeReload = readGradingDraft(7, 501)
    expect(storedBeforeReload?.aiProvenance?.suggestionId).toBe(901)
    expect(storedBeforeReload?.aiProvenance?.gradeSource).toBe('ai_adopted')

    // Reload when server now marks the suggestion stale -> strips AI-adopted grade/ratings while keeping manual feedback!
    act(() => root.unmount())
    root = createRoot(container)
    vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: {
        suggestion: makeSuggestion({
          stale: true,
          stale_reasons: ['fingerprint_changed'],
        }),
      },
      error: null,
      status: 200,
    })

    await renderPanel(submission)

    expect(container.querySelector('[data-ai-grading-stale-blocked]')).not.toBeNull()
    const feedbackAfterReload = container.querySelector<HTMLTextAreaElement>('textarea[placeholder^="Feedback for"]')!
    expect(feedbackAfterReload.value).toBe('Keep this manual feedback across reload.')
    // Unconfirmed stale AI grade was stripped (not left silently selected).
    expect(
      container.querySelector('button[aria-pressed="true"][data-grade-choice="B"]'),
    ).toBeNull()

    // Sign-out clears the stored browser draft and AI provenance completely.
    await signOutViewer(vi.fn().mockResolvedValue(undefined))
    expect(window.localStorage.getItem(gradingDraftKey(7, 501))).toBeNull()
  })

  it('S2 + N3: Dismiss after Use grade/Insert feedback strips untouched AI content, preserves manual text, and save omits ai_grading_attribution', async () => {
    const submission = makeSubmission()
    const readySuggestion = makeSuggestion()
    vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: { suggestion: readySuggestion },
      error: null,
      status: 200,
    })
    const dismissSpy = vi.spyOn(api, 'dismissAiGradingSuggestion').mockResolvedValue({
      data: {
        suggestion: { ...readySuggestion, status: 'dismissed' },
        decision_event: {
          id: 400,
          ai_grading_suggestion_id: readySuggestion.id,
          attempt_number: 1,
          grade_disposition: 'dismissed',
          feedback_disposition: 'dismissed',
          created_at: '2026-12-06T00:05:00Z',
        },
      },
      error: null,
      status: 200,
    })
    const gradeSpy = vi.spyOn(api, 'gradeSubmission').mockImplementation(async (_id, payload) => ({
      data: { submission: { ...submission, grade: payload.grade, feedback: payload.feedback || null } },
      error: null,
    }))

    await renderPanel(submission)

    // Type manual feedback, click Use grade, click Insert feedback (appending AI draft to manual prefix).
    const feedbackBox = container.querySelector<HTMLTextAreaElement>('textarea[placeholder^="Feedback for"]')!
    await act(async () => {
      setTextareaValue(feedbackBox, 'Manual opening note.')
    })
    await act(async () => {
      buttonNamed('Use grade')!.click()
    })
    await act(async () => {
      buttonNamed('Insert feedback')!.click()
    })
    expect(feedbackBox.value).toBe(
      `Manual opening note.\n\n${readySuggestion.draft_feedback!}`,
    )

    // Now click Dismiss: untouched AI grade, ratings, and appended AI feedback are stripped cleanly.
    await act(async () => {
      buttonNamed('Dismiss')!.click()
    })
    await settle()
    expect(dismissSpy).toHaveBeenCalledWith(501, { suggestion_id: 901 })
    expect(container.querySelector('[data-ai-grading-dismissed]')).not.toBeNull()
    expect(feedbackBox.value).toBe('Manual opening note.')
    expect(container.querySelector('button[aria-pressed="true"][data-key="B"]')).toBeNull()

    // Rate manually and Save grade -> ai_grading_attribution MUST be omitted (no duplicate dismiss event!).
    const row10 = container.querySelector('#rubric [data-criterion-id="10"]')!
    const row11 = container.querySelector('#rubric [data-criterion-id="11"]')!
    await act(async () => {
      ;[...row10.querySelectorAll('button')].find((btn) => btn.textContent?.trim() === 'Exceeds')!.click()
    })
    await act(async () => {
      ;[...row11.querySelectorAll('button')].find((btn) => btn.textContent?.trim() === 'Exceeds')!.click()
    })
    await act(async () => {
      buttonNamed('Save grade')!.click()
    })
    await settle()

    expect(gradeSpy).toHaveBeenCalledTimes(1)
    const sentPayload = gradeSpy.mock.calls[0][1]
    expect(sentPayload.grade).toBe('A')
    expect(sentPayload.ai_grading_attribution).toBeUndefined()
  })

  it('S4: manual Save grade during an in-flight Generating request keeps AI card mounted and preserves the response', async () => {
    const submission = makeSubmission()
    const showSpy = vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: { suggestion: null },
      error: null,
      status: 200,
    })
    vi.spyOn(api, 'previewAiGradingSuggestion').mockResolvedValue({
      data: makePreview(),
      error: null,
      status: 200,
    })
    let resolveGenerate!: (value: Awaited<ReturnType<typeof api.generateAiGradingSuggestion>>) => void
    vi.spyOn(api, 'generateAiGradingSuggestion').mockImplementation(
      () => new Promise((resolve) => { resolveGenerate = resolve }),
    )
    const gradeSpy = vi.spyOn(api, 'gradeSubmission').mockImplementation(async (_id, payload) => ({
      data: {
        submission: {
          ...submission,
          grade: payload.grade,
          feedback: payload.feedback || null,
          updated_at: '2026-12-06T00:09:00.000000Z',
        },
      },
      error: null,
    }))

    await renderPanel(submission)
    expect(showSpy).toHaveBeenCalledTimes(1)

    // Start preview -> confirm -> Generate (remains in-flight).
    await act(async () => {
      buttonNamed('Preview screened text')!.click()
    })
    await settle()
    await act(async () => {
      container.querySelector<HTMLInputElement>('[data-ai-screened-preview] input[type="checkbox"]')!.click()
    })
    await act(async () => {
      buttonNamed('Generate suggestion')!.click()
    })
    expect(container.querySelector('[data-ai-grading-generating]')).not.toBeNull()

    // Save a manual grade while AI generation is still in flight.
    const row10 = container.querySelector('#rubric [data-criterion-id="10"]')!
    const row11 = container.querySelector('#rubric [data-criterion-id="11"]')!
    await act(async () => {
      ;[...row10.querySelectorAll('button')].find((btn) => btn.textContent?.trim() === 'Exceeds')!.click()
    })
    await act(async () => {
      ;[...row11.querySelectorAll('button')].find((btn) => btn.textContent?.trim() === 'Exceeds')!.click()
    })
    await act(async () => {
      buttonNamed('Save grade')!.click()
    })
    await settle()

    expect(gradeSpy).toHaveBeenCalledTimes(1)
    // AI card stayed mounted, did NOT re-fetch GET show, and is STILL in Generating state!
    expect(showSpy).toHaveBeenCalledTimes(1)
    expect(container.querySelector('[data-ai-grading-generating]')).not.toBeNull()

    // In-flight generate response arrives and renders cleanly.
    await act(async () => {
      resolveGenerate({
        data: { status: 'ready', safe_reason: null, coalesced: false, suggestion: makeSuggestion() },
        error: null,
        status: 200,
      })
    })
    await settle()

    expect(container.querySelector('[data-ai-grading-card="ready"]')).not.toBeNull()
    expect(container.querySelector('[data-ai-recommended-grade="B"]')).not.toBeNull()
  })

  it('N2 + N5: keeps Manual grading only toggle in active state with Retry when exclusions list fails, and omits conflicting aria-pressed', async () => {
    const submission = makeSubmission()
    vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: null,
      error: 'AI grading suggestion is not available for this submission',
      errorCode: 'learner_excluded',
      status: 403,
      errorKind: 'forbidden',
    })
    const listExclSpy = vi
      .spyOn(api, 'listAiLearnerExclusions')
      .mockResolvedValueOnce({
        data: null,
        error: 'Temporary server error loading exclusions.',
        status: 500,
        errorKind: 'server',
      })
      .mockResolvedValueOnce({
        data: { exclusions: [makeExclusion()] },
        error: null,
        status: 200,
      })

    await renderPanel(submission)

    // Both the toggle AND the card agree that manual grading only is active, with a retryable error alert.
    const toggle = container.querySelector('[data-manual-grading-only="active"]')
    expect(toggle).not.toBeNull()
    expect(container.querySelector('[data-ai-grading-excluded]')).not.toBeNull()
    expect(toggle?.textContent).toContain('Temporary server error loading exclusions.')
    expect(buttonNamed('Turn on manual grading only')).toBeUndefined()
    expect(buttonNamed('Retry')).toBeDefined()

    // Clicking Retry reloads the exclusion and renders the Turn off button without aria-pressed.
    await act(async () => {
      buttonNamed('Retry')!.click()
    })
    await settle()

    expect(listExclSpy).toHaveBeenCalledTimes(2)
    const turnOffBtn = buttonNamed('Turn off manual grading only')
    expect(turnOffBtn).toBeDefined()
    expect(turnOffBtn?.hasAttribute('aria-pressed')).toBe(false)
  })
})
