// @vitest-environment jsdom
import { act, type ReactNode } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { ConfirmProvider } from '../../contexts/ConfirmContext'
import type { CourseReviewContext } from '../../lib/reviewCopy'
import { StudentExperienceProvider } from '../../lib/studentExperience'
import { LessonStillToDo } from '../student/LessonStillToDo'
import { ContentBlockRenderer } from './ContentBlockRenderer'
import type { ContentBlock } from './contentBlockTypes'

const viewer = vi.hoisted(() => ({
  user: { id: 12 } as { id: number } | null,
  enrollments: [
    { cohort: { id: 101, review_response_time: 'usually reviewed within 2 days' } },
    { cohort: { id: 202, review_response_time: 'usually reviewed within 2 days' } },
  ],
}))
const toastMock = vi.hoisted(() => ({ success: vi.fn(), error: vi.fn() }))
const apiMock = vi.hoisted(() => ({
  createSubmission: vi.fn(),
  updateSubmission: vi.fn(),
  updateProgress: vi.fn(),
}))

vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => viewer }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => toastMock }))
vi.mock('../../lib/api', () => ({ api: apiMock }))
vi.mock('./LazyMarkdownEditor', async () => ({ LazyMarkdownEditor: (await import('./MarkdownEditor')).MarkdownEditor }))
vi.mock('./MarkdownRenderer', () => ({ MarkdownRenderer: ({ content }: { content?: string }) => <div>{content}</div> }))
vi.mock('./CodeEditor', () => ({
  CodeEditor: ({ value, onChange }: { value: string; onChange?: (value: string) => void }) => (
    <textarea aria-label="Your code" value={value} onChange={(e) => onChange?.(e.target.value)} />
  ),
  detectLanguage: () => 'python',
}))
vi.mock('./FeedbackBody', () => ({ FeedbackBody: ({ feedback }: { feedback: string }) => <div data-feedback="">{feedback}</div> }))
vi.mock('./CodeRunner', () => ({ CodeRunner: () => null }))

const mounted: Array<{ host: HTMLDivElement; root: ReturnType<typeof createRoot> }> = []

afterEach(() => {
  while (mounted.length > 0) {
    const next = mounted.pop()!
    act(() => next.root.unmount())
    next.host.remove()
  }
  localStorage.clear()
  vi.clearAllMocks()
})

async function renderNode(node: ReactNode) {
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  mounted.push({ host, root })
  await act(async () => root.render(<MemoryRouter><ConfirmProvider>{node}</ConfirmProvider></MemoryRouter>))
  return host
}

function makeBlock(overrides: Partial<ContentBlock> = {}): ContentBlock {
  return {
    id: 40,
    block_type: 'exercise',
    position: 0,
    title: 'Build a counter',
    body: 'Complete the exercise.',
    video_url: null,
    filename: 'counter.py',
    submission_type: 'text_submission',
    metadata: {},
    ...overrides,
  }
}

function makeSubmission(overrides: Partial<NonNullable<ContentBlock['submissions']>[number]> = {}) {
  return {
    id: 77,
    submission_type: 'text_submission',
    text: 'print("hello")',
    grade: null,
    feedback: null,
    graded_at: null,
    num_submissions: 1,
    created_at: '2026-12-10T10:00:00Z',
    updated_at: '2026-12-10T10:00:00Z',
    ...overrides,
  }
}

function typeCode(host: HTMLDivElement, value: string) {
  const textarea = host.querySelector<HTMLTextAreaElement>('textarea[aria-label="Your code"]')!
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
  setter.call(textarea, value)
  textarea.dispatchEvent(new Event('input', { bubbles: true }))
}

describe('lesson review copy by offer, mark, and state', () => {
  it('shows marked project review before submitting, while waiting, and after feedback with cohort-own reply time and instructor name', async () => {
    const courseReview: CourseReviewContext = {
      review_offer: 'project',
      instructor_response_target: 'within 5 Guam business days',
    }

    // Before submitting (v2 with named instructor)
    const before = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ course_review_included: true })}
          cohortId={101}
          reviewerName="Jordan Example"
          courseReview={courseReview}
          aiGradingNoticeActive
        />
      </StudentExperienceProvider>,
    )
    expect(before.querySelector('[data-testid="course-review-notice"]')?.textContent)
      .toBe('Jordan Example will review your project within 5 Guam business days.')
    expect(before.querySelector('[data-testid="ai-grading-disclosure"]')).not.toBeNull()
    expect(before.textContent).not.toContain('2 days')

    // While waiting (v2)
    const waiting = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ course_review_included: true, learner_state: 'submitted', submissions: [makeSubmission()] })}
          cohortId={101}
          reviewerName="Jordan Example"
          courseReview={courseReview}
        />
      </StudentExperienceProvider>,
    )
    expect(waiting.querySelector('[role="status"]')?.textContent)
      .toBe('Waiting for review. Jordan Example will review your project within 5 Guam business days. Feedback will appear here. You can still update this submission before they review it.')

    // After graded feedback (v2)
    const graded = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({
            course_review_included: true,
            learner_state: 'complete',
            submissions: [makeSubmission({ grade: 'P', feedback: 'Solid counter logic.', graded_at: '2026-12-12T10:00:00Z' })],
          })}
          cohortId={101}
          reviewerName="Jordan Example"
          courseReview={courseReview}
        />
      </StudentExperienceProvider>,
    )
    expect(graded.textContent).toContain('Reviewed by your instructor · Passed')
    expect(graded.textContent).toContain('Solid counter logic.')
    expect(graded.textContent).toContain('Exercise reviewed. Your work and feedback are above.')
  })

  it('shows marked check_card review before and after submitting using cohort-own reply time (never school default)', async () => {
    const courseReview: CourseReviewContext = {
      review_offer: 'check_card',
      instructor_response_target: 'within 3 Guam business days',
    }
    const before = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ course_review_included: true })}
          cohortId={101}
          reviewerName="Jordan Example"
          courseReview={courseReview}
        />
      </StudentExperienceProvider>,
    )
    expect(before.querySelector('[data-testid="course-review-notice"]')?.textContent)
      .toBe('One written reply to your check card within 3 Guam business days. Jordan Example will reply here.')

    const waiting = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ course_review_included: true, learner_state: 'submitted', submissions: [makeSubmission()] })}
          cohortId={101}
          reviewerName="Jordan Example"
          courseReview={courseReview}
        />
      </StudentExperienceProvider>,
    )
    expect(waiting.querySelector('[role="status"]')?.textContent)
      .toBe('Waiting for review. One written reply to your check card within 3 Guam business days. Jordan Example will reply here. You can still update this submission before they review it.')

    // Blank reply time on check_card must NEVER fall back to school default ("within 2 days")
    const blankTime = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ course_review_included: true })}
          cohortId={101}
          courseReview={{ review_offer: 'check_card', instructor_response_target: null }}
        />
      </StudentExperienceProvider>,
    )
    expect(blankTime.querySelector('[data-testid="course-review-notice"]')?.textContent)
      .toBe('One written reply to your check card. Your instructor will reply here.')
    expect(blankTime.textContent).not.toContain('2 days')
  })

  it('shows "Submitted." with no review promise on unmarked work in a project or check_card course', async () => {
    for (const offer of ['project', 'check_card'] as const) {
      const courseReview: CourseReviewContext = { review_offer: offer, instructor_response_target: 'within 5 Guam business days' }

      // Before submitting: no review promise and no AI review disclosure
      const before = await renderNode(
        <StudentExperienceProvider v2>
          <ContentBlockRenderer
            block={makeBlock({ id: 41, course_review_included: false })}
            cohortId={101}
            reviewerName="Jordan Example"
            courseReview={courseReview}
            aiGradingNoticeActive
          />
        </StudentExperienceProvider>,
      )
      expect(before.querySelector('[data-testid="course-review-notice"]')).toBeNull()
      // The AI notice stays whenever it's active, without promising a review.
      expect(before.querySelector('[data-testid="ai-grading-disclosure"]')?.textContent).toContain('If your instructor looks at this work, they may use AI assistance.')
      expect(before.textContent).not.toMatch(/review|within 5|2 days/i)

      // Waiting state: says Submitted, promises nothing
      const submitted = await renderNode(
        <StudentExperienceProvider v2>
          <ContentBlockRenderer
            block={makeBlock({ id: 42, course_review_included: false, learner_state: 'submitted', submissions: [makeSubmission()] })}
            cohortId={101}
            reviewerName="Jordan Example"
            courseReview={courseReview}
          />
        </StudentExperienceProvider>,
      )
      expect(submitted.querySelector('[role="status"]')?.textContent)
        .toBe('Submitted. You can still update this submission.')
      expect(submitted.textContent).not.toMatch(/review|within 5|2 days|feedback/i)
    }

    // Legacy submit confirmation toast/inline on unmarked block promises nothing
    apiMock.createSubmission.mockResolvedValue({ data: { submission: makeSubmission() }, error: null })
    const legacyUnmarked = await renderNode(
      <StudentExperienceProvider v2={false}>
        <ContentBlockRenderer
          block={makeBlock({ id: 43, course_review_included: false })}
          cohortId={101}
          courseReview={{ review_offer: 'project', instructor_response_target: 'within 5 Guam business days' }}
        />
      </StudentExperienceProvider>,
    )
    await act(async () => typeCode(legacyUnmarked, 'print(1)'))
    const submitBtn = [...legacyUnmarked.querySelectorAll('button')].find((b) => b.textContent?.includes('Submit'))!
    await act(async () => submitBtn.click())
    expect(toastMock.success).toHaveBeenCalledWith('Submitted.')
    expect(legacyUnmarked.textContent).not.toMatch(/review|within 5|2 days/i)
  })

  it('never mentions a review or reply time in a course with review_offer: none, across all states including LessonStillToDo', async () => {
    const noneReview: CourseReviewContext = { review_offer: 'none', instructor_response_target: null }

    // Text submission before submitting
    const textBefore = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ id: 50, course_review_included: false })}
          cohortId={202}
          reviewerName="Jordan Example"
          courseReview={noneReview}
          aiGradingNoticeActive
        />
      </StudentExperienceProvider>,
    )
    expect(textBefore.textContent).not.toMatch(/review|reply|within \d|2 days/i)

    // Repo submission before submitting
    const repoBefore = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ id: 51, submission_type: 'repo_and_live_url_submission', course_review_included: false })}
          cohortId={202}
          courseReview={noneReview}
        />
      </StudentExperienceProvider>,
    )
    expect(repoBefore.textContent).toContain('Share your repository and deployed app links.')
    expect(repoBefore.textContent).not.toMatch(/review|reply|within \d|2 days/i)

    // Submitted waiting state (v2 + legacy)
    for (const v2 of [true, false]) {
      const submitted = await renderNode(
        <StudentExperienceProvider v2={v2}>
          <ContentBlockRenderer
            block={makeBlock({ id: v2 ? 52 : 53, course_review_included: false, learner_state: 'submitted', submissions: [makeSubmission()] })}
            cohortId={202}
            reviewerName="Jordan Example"
            courseReview={noneReview}
          />
        </StudentExperienceProvider>,
      )
      expect(submitted.querySelector('[role="status"]')?.textContent).toBe('Submitted. You can still update this submission.')
      expect(submitted.textContent).not.toMatch(/review|reply|within \d|2 days/i)
    }

    // After feedback in a none course
    const graded = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({
            id: 54,
            course_review_included: false,
            learner_state: 'complete',
            submissions: [makeSubmission({ grade: 'P', feedback: 'Nice work.', graded_at: '2026-12-12T10:00:00Z' })],
          })}
          cohortId={202}
          courseReview={noneReview}
        />
      </StudentExperienceProvider>,
    )
    expect(graded.textContent).toContain('Instructor feedback · Passed')
    expect(graded.textContent).toContain('Your work and feedback are above.')
    expect(graded.textContent).not.toMatch(/review|reply|within \d|2 days/i)

    // LessonStillToDo when all work is submitted in a none / unreviewed lesson
    const stillToDoHost = await renderNode(
      <LessonStillToDo
        blocks={[{ id: 52, block_type: 'exercise', title: 'Warmup', completion_required: true, learner_state: 'submitted' }]}
        status="awaiting_review"
        onJump={vi.fn()}
        showFinished
        reviewExpected={false}
      />,
    )
    expect(stillToDoHost.querySelector('[data-testid="lesson-finished"]')?.textContent)
      .toBe('Submitted. Nothing left to do in this lesson.')
    expect(stillToDoHost.textContent).not.toMatch(/review|reply|within \d/i)
  })

  it('keeps existing unset cohorts word for word identical to before', async () => {
    const unsetReview: CourseReviewContext = { review_offer: null, instructor_response_target: 'usually reviewed within 2 days' }

    const v2Waiting = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ id: 60, learner_state: 'submitted', submissions: [makeSubmission()] })}
          cohortId={101}
          reviewerName="Jordan Example"
          courseReview={unsetReview}
        />
      </StudentExperienceProvider>,
    )
    expect(v2Waiting.querySelector('[role="status"]')?.textContent)
      .toBe('Waiting for review. Jordan Example will review it — usually within 2 days. Feedback will appear here. You can still update this submission before they review it.')

    const legacyWaiting = await renderNode(
      <StudentExperienceProvider v2={false}>
        <ContentBlockRenderer
          block={makeBlock({ id: 61, submissions: [makeSubmission()] })}
          cohortId={101}
          courseReview={unsetReview}
        />
      </StudentExperienceProvider>,
    )
    expect(legacyWaiting.querySelector('[role="status"]')?.textContent)
      .toBe('Submitted · waiting for review. Your instructor will review it — usually within 2 days. Feedback will appear here. You can still update this submission before they review it.')

    apiMock.createSubmission.mockResolvedValue({ data: { submission: makeSubmission() }, error: null })
    const legacySubmit = await renderNode(
      <StudentExperienceProvider v2={false}>
        <ContentBlockRenderer block={makeBlock({ id: 62 })} cohortId={101} courseReview={unsetReview} />
      </StudentExperienceProvider>,
    )
    await act(async () => typeCode(legacySubmit, 'print(2)'))
    const submitBtn = [...legacySubmit.querySelectorAll('button')].find((b) => b.textContent?.includes('Submit'))!
    await act(async () => submitBtn.click())
    expect(toastMock.success)
      .toHaveBeenCalledWith('Submitted. Your instructor will review it — usually within 2 days. Feedback will appear here.')
  })

  it('tells the student what to do next and preserves their draft when a submission fails', async () => {
    apiMock.createSubmission.mockResolvedValue({
      data: null,
      error: 'Failed to fetch',
      errorKind: 'network',
      status: 0,
    })
    const host = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ id: 70, course_review_included: true })}
          cohortId={101}
          courseReview={{ review_offer: 'project', instructor_response_target: 'within 5 Guam business days' }}
        />
      </StudentExperienceProvider>,
    )
    await act(async () => typeCode(host, 'def total(xs): return sum(xs)'))
    const submitBtn = [...host.querySelectorAll('button')].find((b) => b.textContent?.includes('Submit'))!
    await act(async () => submitBtn.click())

    const alert = host.querySelector('[role="alert"]')
    expect(alert?.textContent).toContain('Check your connection and try again')
    expect(alert?.textContent).toContain('your draft is saved on this device')
    expect([...host.querySelectorAll('button')].some((b) => b.textContent?.includes('Try again'))).toBe(true)
    expect(host.querySelector<HTMLTextAreaElement>('textarea[aria-label="Your code"]')?.value)
      .toBe('def total(xs): return sum(xs)')
  })

  it('shows the right line for the same block in two different courses for one student', async () => {
    const projectHost = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ id: 80, course_review_included: true })}
          cohortId={101}
          reviewerName="Jordan Example"
          courseReview={{ review_offer: 'project', instructor_response_target: 'within 5 Guam business days' }}
        />
      </StudentExperienceProvider>,
    )
    const noneHost = await renderNode(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={makeBlock({ id: 80, course_review_included: false })}
          cohortId={202}
          reviewerName="Jordan Example"
          courseReview={{ review_offer: 'none', instructor_response_target: null }}
        />
      </StudentExperienceProvider>,
    )
    expect(projectHost.querySelector('[data-testid="course-review-notice"]')?.textContent)
      .toBe('Jordan Example will review your project within 5 Guam business days.')
    expect(noneHost.querySelector('[data-testid="course-review-notice"]')).toBeNull()
    expect(noneHost.textContent).not.toMatch(/review|within 5|2 days/i)
  })
})

describe('closed submissions and staff previews', () => {
  const courseReview: CourseReviewContext = { review_offer: 'project', instructor_response_target: 'within 5 Guam business days' }
  const open = (props: Record<string, unknown>, v2 = true, block: Partial<ContentBlock> = {}) => renderNode(
    <StudentExperienceProvider v2={v2}>
      <ContentBlockRenderer block={makeBlock({ course_review_included: true, ...block })} cohortId={101} courseReview={courseReview} {...props} />
    </StudentExperienceProvider>,
  )

  it.each([true, false])('promises no review for work that can no longer be sent, and keeps it for work already in (v2 %s)', async (v2) => {
    const closed = await open({ submissionsLocked: true }, v2)
    expect(closed.querySelector('[data-testid="course-review-notice"]')).toBeNull()
    expect(closed.textContent).not.toContain('within 5 Guam business days')

    const sent = await open({ submissionsLocked: true }, v2, { learner_state: 'submitted', submissions: [makeSubmission()] })
    expect(sent.textContent).toContain('will review your project within 5 Guam business days')
  })

  it('shows staff the promise the student sees, but not to a student whose access ended', async () => {
    const preview = await open({ readOnly: true, studentPreview: true })
    expect(preview.querySelector('[data-testid="course-review-notice"]')?.textContent).toContain('within 5 Guam business days')
    const ended = await open({ readOnly: true })
    expect(ended.querySelector('[data-testid="course-review-notice"]')).toBeNull()
  })
})
