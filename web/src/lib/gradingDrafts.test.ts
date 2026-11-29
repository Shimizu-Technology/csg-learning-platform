// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  GRADING_DRAFT_MAX_AGE_MS,
  GRADING_DRAFT_MAX_BYTES,
  GRADING_DRAFT_MAX_COUNT,
  clearViewerGradingDrafts,
  forgetAllGradingDrafts,
  gradingDraftGeneration,
  gradingDraftKey,
  gradingDraftText,
  otherAttemptDrafts,
  readBatchGradingDraft,
  readGradingDraft,
  resetGradingDraftViewerForTests,
  setGradingDraftViewer,
  submissionAttemptKey,
  writeBatchGradingDraft,
  writeGradingDraft,
} from './gradingDrafts'
import { signOutViewer } from './signOutViewer'

const draft = (submissionId = 42, overrides = {}) => ({
  submissionId,
  baseUpdatedAt: '2026-10-22T00:00:00.123456Z',
  attemptKey: 'e1:8',
  attemptNumber: 1,
  feedback: 'Nice loop.',
  criteria: { 10: { rating: 'meets' as const, feedback: 'Cases pass.' } },
  selectedGrade: 'B' as const,
  gradeSource: 'manual' as const,
  overrideReason: '',
  ...overrides,
})

afterEach(() => {
  resetGradingDraftViewerForTests()
  window.localStorage.clear()
  vi.restoreAllMocks()
})

describe('grading drafts in this browser', () => {
  it('keys a draft by staff member and submission', () => {
    expect(writeGradingDraft(7, draft())).toBe(true)
    expect(window.localStorage.getItem(gradingDraftKey(7, 42))).toContain('Nice loop.')
    expect(readGradingDraft(7, 42)?.feedback).toBe('Nice loop.')
    expect(readGradingDraft(8, 42)).toBeNull()
    expect(readGradingDraft(7, 43)).toBeNull()
  })

  it('names the attempt chain by enrollment, or by learner for older work', () => {
    expect(submissionAttemptKey({ enrollment_id: 1, user_id: 4, content_block_id: 8 })).toBe('e1:8')
    expect(submissionAttemptKey({ enrollment_id: null, user_id: 4, content_block_id: 8 })).toBe('u4:8')
  })

  it('drops a draft older than 14 days, and an invalid one', () => {
    const now = Date.now()
    writeGradingDraft(7, draft(), undefined, now - GRADING_DRAFT_MAX_AGE_MS - 1)
    expect(readGradingDraft(7, 42, now)).toBeNull()
    expect(window.localStorage.getItem(gradingDraftKey(7, 42))).toBeNull()
    window.localStorage.setItem(gradingDraftKey(7, 42), JSON.stringify({ savedAt: now, submissionId: 42 }))
    expect(readGradingDraft(7, 42, now)).toBeNull()
    window.localStorage.setItem(gradingDraftKey(7, 42), '{not json')
    expect(readGradingDraft(7, 42, now)).toBeNull()
  })

  it('never stores a draft over the size cap, and drops the older copy', () => {
    writeGradingDraft(7, draft())
    expect(writeGradingDraft(7, draft(42, { feedback: 'x'.repeat(GRADING_DRAFT_MAX_BYTES) }))).toBe(false)
    expect(readGradingDraft(7, 42)).toBeNull()
  })

  it('keeps at most the newest drafts per staff member', () => {
    const now = Date.now()
    for (let index = 0; index < GRADING_DRAFT_MAX_COUNT + 2; index += 1) writeGradingDraft(7, draft(100 + index), undefined, now - 1000 + index)
    writeGradingDraft(8, draft(1), undefined, now - 5000)
    expect(readGradingDraft(7, 100)).toBeNull()
    expect(readGradingDraft(7, 101)).toBeNull()
    expect(readGradingDraft(7, 102)).not.toBeNull()
    expect(readGradingDraft(7, 100 + GRADING_DRAFT_MAX_COUNT + 1)).not.toBeNull()
    expect(readGradingDraft(8, 1)).not.toBeNull()
  })

  it('finds drafts left on other attempts of the same work only', () => {
    writeGradingDraft(7, draft(42))
    writeGradingDraft(7, draft(50, { attemptKey: 'e1:9' }))
    writeGradingDraft(8, draft(44))
    expect(otherAttemptDrafts(7, 'e1:8', 43).map((item) => item.submissionId)).toEqual([42])
    expect(otherAttemptDrafts(7, 'e1:8', 42)).toEqual([])
  })

  it('works without storage: reads are empty and writes report failure', () => {
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new DOMException('Quota exceeded', 'QuotaExceededError')
    })
    expect(writeGradingDraft(7, draft())).toBe(false)
    vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new DOMException('Blocked', 'SecurityError')
    })
    expect(readGradingDraft(7, 42)).toBeNull()
    expect(() => clearViewerGradingDrafts(7)).not.toThrow()
  })

  it('clears a viewer on sign-out and cancels writes scheduled before it', () => {
    writeGradingDraft(7, draft())
    writeBatchGradingDraft(7, 'scope', { feedback: 'All good', choices: {} })
    writeGradingDraft(8, draft())
    window.localStorage.setItem('csg:lesson-editor-draft:v1:7:3', 'kept')
    const scheduled = gradingDraftGeneration()
    clearViewerGradingDrafts(7)
    expect(readGradingDraft(7, 42)).toBeNull()
    expect(readBatchGradingDraft(7, 'scope')).toBeNull()
    expect(readGradingDraft(8, 42)).not.toBeNull()
    expect(window.localStorage.getItem('csg:lesson-editor-draft:v1:7:3')).toBe('kept')
    expect(writeGradingDraft(7, draft(), scheduled)).toBe(false)
    expect(readGradingDraft(7, 42)).toBeNull()
    clearViewerGradingDrafts(null)
    expect(readGradingDraft(8, 42)).toBeNull()
  })

  it('reads a draft back as plain text to copy', () => {
    expect(gradingDraftText({ ...draft(), savedAt: 0 }, { 10: 'Correctness' })).toBe(
      'Grade: B\n\nCorrectness: meets\nCases pass.\n\nFeedback:\nNice loop.',
    )
  })

  it('removes the older copy when a newer draft cannot be stored (quota)', () => {
    writeGradingDraft(7, draft())
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new DOMException('Quota exceeded', 'QuotaExceededError')
    })
    expect(writeGradingDraft(7, draft(42, { feedback: 'Newer text' }))).toBe(false)
    expect(readGradingDraft(7, 42)).toBeNull()
  })

  it('writes only for the session\'s staff member, and nobody between sign-out and the next session', () => {
    writeGradingDraft(7, draft())
    writeGradingDraft(8, draft())
    setGradingDraftViewer(8)
    expect(readGradingDraft(7, 42)).toBeNull()
    expect(readGradingDraft(8, 42)).not.toBeNull()
    expect(writeGradingDraft(7, draft(43))).toBe(false)
    forgetAllGradingDrafts()
    expect(readGradingDraft(8, 42)).toBeNull()
    expect(writeGradingDraft(8, draft(43))).toBe(false)
    setGradingDraftViewer(8)
    expect(writeGradingDraft(8, draft(43))).toBe(true)
  })

  it('signs out only after every draft is gone', async () => {
    writeGradingDraft(7, draft())
    writeBatchGradingDraft(7, 'scope', { feedback: 'All good', choices: {} })
    const clerkSignOut = vi.fn(async () => Object.keys(window.localStorage).filter((key) => key.startsWith('csg:grading-draft:')))
    await signOutViewer(clerkSignOut)
    expect(clerkSignOut).toHaveBeenCalledWith({ redirectUrl: '/sign-in' })
    await expect(clerkSignOut.mock.results[0].value).resolves.toEqual([])
  })
})
