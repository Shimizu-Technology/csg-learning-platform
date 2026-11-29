// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { withLeaveGuard } from '../../test/TestRouter'
import { SubmissionDetail } from './SubmissionDetail'
import { api } from '../../lib/api'
import { gradingDraftKey, readGradingDraft, writeGradingDraft } from '../../lib/gradingDrafts'
import type { Submission } from '../../types/api'

/*
 * GRD-01: an instructor's unsaved review survives a reload of this browser, for the attempt it was
 * written on only, and goes once it is saved or discarded.
 */
const confirm = vi.hoisted(() => vi.fn().mockResolvedValue(true))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ error: vi.fn(), success: vi.fn() }) }))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => confirm }))
const auth = vi.hoisted(() => ({ user: { id: 7, is_staff: true, is_admin: false } as { id: number; is_staff: boolean; is_admin: boolean } }))
vi.mock('../../contexts/AuthContext', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../contexts/AuthContext')>()
  return { ...actual, useAuthContext: () => ({ ...actual.useAuthContext(), user: auth.user as never }) }
})
vi.mock('../../components/admin/StudentContextDrawer', () => ({ StudentContextDrawer: () => null }))
vi.mock('../../components/shared/CodeRunner', () => ({ CodeRunner: () => null }))

const first: Submission = { grading_scale: 'letter_abc_redo', module_position: null, course_delivery: null, week_number: null, submission_type: null, pr_url: null, live_url: null, branch: null, notes: null, submission_config: {}, cohort_name: null,
  id: 42, latest_submission_id: 42, enrollment_id: 1, cohort_id: 4, user_id: 4, user_name: 'Learner', content_block_id: 8,
  text: 'my work', grade: null, feedback: null, graded_by: null, graded_at: null, num_submissions: 1,
  created_at: '2026-10-22T00:00:00Z', updated_at: '2026-10-22T00:00:00.123456Z',
  content_block_title: 'Checkpoint', content_block_type: 'exercise', lesson_title: 'Lesson', lesson_id: 3, module_id: 2, module_name: 'Functions',
  filename: null, language_hint: null, github_issue_url: null, github_code_url: null, repo_url: null, commit_sha: null,
  rubric: { id: 1, title: 'Quality', description: null, criteria: [{ objective_code: null, id: 10, title: 'Correctness', description: 'Works', position: 0, rating: null, feedback: null }] },
}
/** The learner's resubmission: a new attempt of the same work. */
const resubmitted: Submission = { ...first, id: 43, latest_submission_id: 43, num_submissions: 2, created_at: '2026-10-24T00:00:00Z', updated_at: '2026-10-24T00:00:00.000001Z' }

let served: Record<number, Submission>
let container: HTMLDivElement
let root: Root
beforeEach(() => {
  auth.user = { id: 7, is_staff: true, is_admin: false }
  confirm.mockReset().mockResolvedValue(true)
  window.localStorage.setItem('csg-editor-preferences:7', JSON.stringify({ mode: 'markdown', enterSends: true }))
  window.localStorage.setItem('csg-editor-preferences:8', JSON.stringify({ mode: 'markdown', enterSends: true }))
  served = { 42: first, 43: resubmitted }
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
  vi.spyOn(api, 'getSubmissions').mockResolvedValue({ data: { submissions: [first] }, error: null })
  vi.spyOn(api, 'getCohorts').mockResolvedValue({ data: { cohorts: [] }, error: null })
  vi.spyOn(api, 'getSubmission').mockImplementation(async (id) => ({ data: { submission: served[id] }, error: null }))
  vi.spyOn(api, 'getFeedbackSnippets').mockResolvedValue({ data: { feedback_snippets: [] }, error: null } as never)
  vi.spyOn(api, 'getStudentProgress').mockResolvedValue({ data: { cohort: { id: 4, name: 'Python pilot' }, modules: [] }, error: null } as never)
  vi.spyOn(api, 'gradeSubmission').mockImplementation(async (id, payload) => ({
    data: { submission: { ...served[id], grade: payload.grade, feedback: payload.feedback || null, updated_at: '2026-10-30T00:00:00.000000Z' } },
    error: null,
  }))
  vi.spyOn(window, 'scrollTo').mockImplementation(() => {})
  window.matchMedia = vi.fn().mockReturnValue({ matches: true, addEventListener: vi.fn(), removeEventListener: vi.fn() })
})
afterEach(() => {
  act(() => root.unmount())
  container.remove()
  window.localStorage.clear()
  vi.restoreAllMocks()
})

async function render(id = 42) {
  const router = createMemoryRouter(
    withLeaveGuard([
      { path: '/admin/submissions/:id', element: <SubmissionDetail /> },
      { path: '*', element: <p>Another page</p> },
    ]),
    { initialEntries: [`/admin/submissions/${id}`] },
  )
  await act(async () => root.render(<RouterProvider router={router} />))
  await act(async () => new Promise<void>((resolve) => requestAnimationFrame(() => resolve())))
  return router
}
/** A reload: the page goes away (writing any draft still waiting) and loads again. */
async function reload(id = 42) {
  act(() => {
    window.dispatchEvent(new Event('pagehide'))
    root.unmount()
  })
  root = createRoot(container)
  return render(id)
}
const buttons = () => [...container.querySelectorAll('button')]
async function click(text: string) {
  const button = buttons().find((item) => item.textContent?.trim() === text)
  expect(button, text).toBeTruthy()
  await act(async () => button!.click())
}
const overall = () => container.querySelector<HTMLTextAreaElement>('textarea[id]')!
async function type(textarea: HTMLTextAreaElement, value: string) {
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(textarea, value)
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
  })
}
const pressed = (text: string) => buttons().find((item) => item.textContent?.trim() === text)?.getAttribute('aria-pressed')
async function draftAReview() {
  await click('Meets')
  await type(container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Feedback for Correctness"]')!, 'Cases pass.')
  await type(overall(), 'Nice loop. Try an empty list next.')
  await click('A')
}

describe('grading drafts across a reload (GRD-01)', () => {
  it('restores ratings, feedback and the chosen grade for the same attempt, and saves exactly that', async () => {
    await render()
    await draftAReview()
    await reload()
    expect(overall().value).toBe('Nice loop. Try an empty list next.')
    expect(container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Feedback for Correctness"]')!.value).toBe('Cases pass.')
    expect(pressed('Meets')).toBe('true')
    expect(container.querySelector('[data-grading-draft="restored"]')?.textContent).toContain('Restored your unsaved review')
    await click('Save grade')
    expect(api.gradeSubmission).toHaveBeenCalledExactlyOnceWith(42, {
      grade: 'A',
      feedback: 'Nice loop. Try an empty list next.',
      base_submission_updated_at: first.updated_at,
      criterion_results: [{ rubric_criterion_id: 10, rating: 'meets', feedback: 'Cases pass.' }],
    })
    expect(window.localStorage.getItem(gradingDraftKey(7, 42))).toBeNull()
    expect(container.querySelector('[data-grading-draft]')).toBeNull()
  })

  it('writes the draft once typing settles, without waiting for the page to close', async () => {
    await render()
    await type(overall(), 'Partial thought')
    expect(readGradingDraft(7, 42)).toBeNull()
    await act(async () => new Promise((resolve) => setTimeout(resolve, 350)))
    expect(readGradingDraft(7, 42)).toMatchObject({ feedback: 'Partial thought', baseUpdatedAt: first.updated_at, attemptKey: 'e1:8', attemptNumber: 1 })
  })

  it('forgets the draft when the restored review is discarded', async () => {
    await render()
    await draftAReview()
    await reload()
    await click('Discard draft')
    expect(confirm).toHaveBeenCalledWith(expect.objectContaining({ title: 'Discard your unsaved review?' }))
    expect(overall().value).toBe('')
    expect(pressed('Meets')).toBe('false')
    expect(window.localStorage.getItem(gradingDraftKey(7, 42))).toBeNull()
    await reload()
    expect(overall().value).toBe('')
  })

  it('keeps the draft when the discard question is answered Keep editing', async () => {
    await render()
    await draftAReview()
    await reload()
    confirm.mockResolvedValueOnce(false)
    await click('Discard draft')
    expect(overall().value).toBe('Nice loop. Try an empty list next.')
    expect(readGradingDraft(7, 42)).not.toBeNull()
  })

  it('forgets the draft when leaving through the discard confirmation', async () => {
    const router = await render()
    await draftAReview()
    act(() => window.dispatchEvent(new Event('pagehide')))
    expect(readGradingDraft(7, 42)).not.toBeNull()
    await act(async () => { await router.navigate('/elsewhere') })
    await act(async () => { await Promise.resolve() })
    expect(confirm).toHaveBeenCalledWith(expect.objectContaining({ title: 'Discard your unsaved review?' }))
    expect(container.textContent).toContain('Another page')
    expect(readGradingDraft(7, 42)).toBeNull()
  })

  it('does not carry a review onto the learner’s new attempt, and says it was set aside', async () => {
    await render()
    await draftAReview()
    act(() => window.dispatchEvent(new Event('pagehide')))
    served[42] = { ...first, latest_submission_id: 43 }
    await reload(43)
    expect(overall().value).toBe('')
    expect(pressed('Meets')).toBe('false')
    const notice = container.querySelector('[data-grading-draft="set-aside"]')!
    expect(notice.getAttribute('data-reason')).toBe('new_attempt')
    expect(notice.textContent).toContain('Learner submitted again since you started reviewing attempt 1')
    expect(notice.textContent).toContain('Nice loop. Try an empty list next.')
    expect(buttons().some((item) => item.textContent?.trim() === 'Use my draft on this version')).toBe(false)
    // The older attempt is read-only now: its draft is set aside there too, never put back.
    await reload(42)
    expect(container.querySelector('[data-grading-draft="set-aside"]')?.getAttribute('data-reason')).toBe('previous_attempt')
    expect(overall().value).toBe('')
    await click('Delete draft')
    expect(readGradingDraft(7, 42)).toBeNull()
    expect(container.querySelector('[data-grading-draft]')).toBeNull()
  })

  it('sets a draft aside when the submission changed since, and saving it then uses the version on screen', async () => {
    await render()
    await draftAReview()
    act(() => window.dispatchEvent(new Event('pagehide')))
    served[42] = { ...first, text: 'edited work', updated_at: '2026-10-23T00:00:00.000000Z' }
    await reload()
    expect(overall().value).toBe('')
    expect(container.querySelector('[data-grading-draft="set-aside"]')?.getAttribute('data-reason')).toBe('changed')
    // Still stored while the instructor decides.
    expect(readGradingDraft(7, 42)).not.toBeNull()
    await click('Use my draft on this version')
    expect(overall().value).toBe('Nice loop. Try an empty list next.')
    await click('Save grade')
    expect(api.gradeSubmission).toHaveBeenCalledWith(42, expect.objectContaining({ grade: 'A', base_submission_updated_at: '2026-10-23T00:00:00.000000Z' }))
    expect(readGradingDraft(7, 42)).toBeNull()
  })

  it('never restores another staff member’s draft', async () => {
    writeGradingDraft(8, { submissionId: 42, baseUpdatedAt: first.updated_at, attemptKey: 'e1:8', attemptNumber: 1, feedback: 'Someone else', criteria: {}, selectedGrade: 'B', gradeSource: 'manual', overrideReason: '' })
    await render()
    expect(overall().value).toBe('')
    expect(container.querySelector('[data-grading-draft]')).toBeNull()
    expect(readGradingDraft(8, 42)?.feedback).toBe('Someone else')
  })

  it('keeps the draft through a conflict instead of saving over the newer grade', async () => {
    vi.mocked(api.gradeSubmission).mockResolvedValueOnce({ data: null, error: 'This submission changed after you opened it.', status: 409 } as never)
    await render()
    await draftAReview()
    await click('Save grade')
    expect(container.textContent).toContain('Reload saved version — keep draft')
    act(() => window.dispatchEvent(new Event('pagehide')))
    expect(readGradingDraft(7, 42)).toMatchObject({ baseUpdatedAt: first.updated_at, selectedGrade: 'A' })
    // After a reload the newer version is what's on screen, so the draft waits to be used deliberately.
    served[42] = { ...first, grade: 'C', feedback: 'Graded elsewhere', updated_at: '2026-10-25T00:00:00.000000Z' }
    await reload()
    expect(container.querySelector('[data-grading-draft="set-aside"]')?.getAttribute('data-reason')).toBe('changed')
    expect(api.gradeSubmission).toHaveBeenCalledTimes(1)
  })

  it('still grades when this browser cannot store drafts', async () => {
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new DOMException('Quota exceeded', 'QuotaExceededError')
    })
    await render()
    await draftAReview()
    act(() => window.dispatchEvent(new Event('pagehide')))
    await click('Save grade')
    expect(api.gradeSubmission).toHaveBeenCalledWith(42, expect.objectContaining({ grade: 'A', feedback: 'Nice loop. Try an empty list next.' }))
  })

  it('keeps the draft when a save fails for another reason', async () => {
    vi.mocked(api.gradeSubmission).mockResolvedValueOnce({ data: null, error: 'Server unavailable', status: 503 } as never)
    await render()
    await draftAReview()
    await click('Save grade')
    expect(container.textContent).toContain('Server unavailable')
    act(() => window.dispatchEvent(new Event('pagehide')))
    expect(readGradingDraft(7, 42)).toMatchObject({ feedback: 'Nice loop. Try an empty list next.', selectedGrade: 'A' })
  })

  it('never writes the draft back after a save that lands before typing settles', async () => {
    await render()
    await click('Meets')
    await type(overall(), 'Quick and done')
    await click('A')
    await click('Save grade')
    expect(api.gradeSubmission).toHaveBeenCalledOnce()
    act(() => window.dispatchEvent(new Event('pagehide')))
    await act(async () => new Promise((resolve) => setTimeout(resolve, 350)))
    expect(readGradingDraft(7, 42)).toBeNull()
  })

  it('writes the latest typing before an answer that this attempt was superseded', async () => {
    vi.mocked(api.gradeSubmission).mockResolvedValueOnce({ data: null, error: 'This is a previous attempt.', status: 409, latestSubmissionId: 43 } as never)
    await render()
    await draftAReview()
    await click('Save grade')
    expect(readGradingDraft(7, 42)).toMatchObject({ feedback: 'Nice loop. Try an empty list next.', selectedGrade: 'A' })
  })

  it('keeps a set-aside draft when a clean review is left', async () => {
    writeGradingDraft(7, { submissionId: 42, baseUpdatedAt: '2026-10-21T00:00:00.000000Z', attemptKey: 'e1:8', attemptNumber: 1, feedback: 'Older review', criteria: {}, selectedGrade: 'B', gradeSource: 'manual', overrideReason: '' })
    await render()
    expect(container.querySelector('[data-grading-draft="set-aside"]')?.getAttribute('data-reason')).toBe('changed')
    // The record's Back link asks the review first (confirmLeave), then leaves.
    const back = [...container.querySelectorAll('a')].find((link) => link.textContent?.trim().startsWith('Back to'))!
    expect(back).toBeTruthy()
    await act(async () => { back.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, button: 0 })) })
    await act(async () => { await Promise.resolve() })
    expect(container.textContent).toContain('Another page')
    expect(confirm).not.toHaveBeenCalled()
    expect(readGradingDraft(7, 42)?.feedback).toBe('Older review')
  })

  it('lets the first edit on the new version supersede a set-aside draft, and undoing it leaves nothing to resurrect', async () => {
    writeGradingDraft(7, { submissionId: 42, baseUpdatedAt: '2026-10-21T00:00:00.000000Z', attemptKey: 'e1:8', attemptNumber: 1, feedback: 'Older review', criteria: {}, selectedGrade: 'B', gradeSource: 'manual', overrideReason: '' })
    await render()
    await type(overall(), 'New thought')
    act(() => window.dispatchEvent(new Event('pagehide')))
    expect(readGradingDraft(7, 42)).toMatchObject({ feedback: 'New thought', baseUpdatedAt: first.updated_at })
    const notice = container.querySelector('[data-grading-draft="set-aside"]')!
    expect(notice.textContent).toContain('It is no longer stored in this browser')
    expect(notice.textContent).toContain('Older review')
    // Hiding the notice never deletes the new review.
    await click('Hide')
    expect(confirm).not.toHaveBeenCalled()
    expect(readGradingDraft(7, 42)?.feedback).toBe('New thought')
    await type(overall(), '')
    await act(async () => new Promise((resolve) => setTimeout(resolve, 50)))
    expect(readGradingDraft(7, 42)).toBeNull()
    await reload()
    expect(overall().value).toBe('')
    expect(container.querySelector('[data-grading-draft]')).toBeNull()
  })

  it('keeps a superseded set-aside draft on screen to copy, while undoing the edit clears storage', async () => {
    writeGradingDraft(7, { submissionId: 42, baseUpdatedAt: '2026-10-21T00:00:00.000000Z', attemptKey: 'e1:8', attemptNumber: 1, feedback: 'Older review', criteria: {}, selectedGrade: 'B', gradeSource: 'manual', overrideReason: '' })
    await render()
    await type(overall(), 'x')
    await type(overall(), '')
    await act(async () => new Promise((resolve) => setTimeout(resolve, 50)))
    expect(readGradingDraft(7, 42)).toBeNull()
    expect(container.querySelector('[data-grading-draft="set-aside"]')?.textContent).toContain('Older review')
    // Copy only from here: it can't be put back as a review once superseded.
    expect(buttons().some((item) => item.textContent?.trim() === 'Use my draft on this version')).toBe(false)
    expect(buttons().some((item) => item.textContent?.trim() === 'Copy text')).toBe(true)
  })

  it('lets a rubric-picked grade follow the restored ratings', async () => {
    writeGradingDraft(7, { submissionId: 42, baseUpdatedAt: first.updated_at, attemptKey: 'e1:8', attemptNumber: 1, feedback: '', criteria: { 10: { rating: 'exceeds', feedback: '' } }, selectedGrade: 'C', gradeSource: 'rubric', overrideReason: '' })
    await render()
    expect(pressed('Exceeds')).toBe('true')
    expect(pressed('C')).toBe('false')
    expect(pressed('A')).toBe('true')
  })

  it('drops the restored notice once the review is back to what is saved', async () => {
    writeGradingDraft(7, { submissionId: 42, baseUpdatedAt: first.updated_at, attemptKey: 'e1:8', attemptNumber: 1, feedback: 'Typed', criteria: {}, selectedGrade: null, gradeSource: null, overrideReason: '' })
    await render()
    expect(container.querySelector('[data-grading-draft="restored"]')).not.toBeNull()
    await type(overall(), '')
    expect(container.querySelector('[data-grading-draft]')).toBeNull()
    await type(overall(), 'Typed again')
    expect(container.querySelector('[data-grading-draft]')).toBeNull()
  })
})
