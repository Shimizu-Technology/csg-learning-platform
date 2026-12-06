// @vitest-environment jsdom
;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { StudentExperienceProvider } from '../../lib/studentExperience'
import { ContentBlockRenderer } from './ContentBlockRenderer'

vi.mock('../../lib/useMediaQuery', () => ({ useMediaQuery: () => false }))
vi.mock('@monaco-editor/react', () => ({ default: () => <div data-monaco="true" /> }))
vi.mock('../../lib/monacoLoader', () => ({ PHONE_CODE_EDITOR_QUERY: '(max-width: 639px)', getMonacoLoadStatus: () => 'ready', ensureMonacoLoaded: vi.fn() }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 7 }, enrollments: [] }) }))
vi.mock('../student/SubmissionDraftGuard', () => ({ SubmissionDraftGuard: () => null }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn(), error: vi.fn() }) }))

const textExerciseBlock = {
  id: 101,
  position: 0,
  block_type: 'exercise',
  title: 'Hello world',
  body: 'Write a greeting function.',
  video_url: null,
  filename: 'hello.rb',
  submission_type: 'text_submission',
  metadata: {},
  submissions: [],
}

const repoExerciseBlock = {
  ...textExerciseBlock,
  id: 102,
  filename: null,
  submission_type: 'repo_url_submission',
}

const githubSyncBlock = {
  ...textExerciseBlock,
  id: 103,
  submission_type: 'prework_github_sync',
}

const manualCompleteBlock = {
  ...textExerciseBlock,
  id: 104,
  submission_type: 'manual_complete',
}

describe('SubmissionBlock AI grading privacy disclosure', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(async () => {
    await act(async () => {
      root.unmount()
    })
    container.remove()
    localStorage.clear()
  })

  it.each([
    ['text submission (v2)', textExerciseBlock, true],
    ['text submission (v1)', textExerciseBlock, false],
    ['repo artifact submission', repoExerciseBlock, true],
    ['GitHub sync submission', githubSyncBlock, true],
  ])('renders disclosure link to /privacy#ai-feature-disclosures before first submission for %s when active', async (_label, block, v2) => {
    await act(async () => {
      root.render(
        <StudentExperienceProvider v2={v2}>
          <ContentBlockRenderer block={block} cohortId={1} aiGradingNoticeActive />
        </StudentExperienceProvider>,
      )
    })

    const disclosure = container.querySelector('[data-testid="ai-grading-disclosure"]')
    expect(disclosure).not.toBeNull()
    expect(disclosure?.textContent).toContain('Your instructor may use AI assistance when reviewing submissions.')

    const link = disclosure?.querySelector('a[href="/privacy#ai-feature-disclosures"]')
    expect(link).not.toBeNull()
    expect(link?.textContent).toBe('Read the privacy disclosure')
    expect(link?.getAttribute('target')).toBe('_blank')
    expect(link?.getAttribute('rel')).toContain('noopener')
  })

  it.each([
    ['false', { aiGradingNoticeActive: false }],
    ['omitted', {}],
    ['staff viewer', { aiGradingNoticeActive: true, isStaff: true }],
    ['read-only viewer', { aiGradingNoticeActive: true, readOnly: true }],
  ])('renders nothing and no placeholder when %s', async (_label, extraProps) => {
    await act(async () => {
      root.render(
        <StudentExperienceProvider v2>
          <ContentBlockRenderer block={textExerciseBlock} cohortId={1} {...extraProps} />
        </StudentExperienceProvider>,
      )
    })

    expect(container.querySelector('[data-testid="ai-grading-disclosure"]')).toBeNull()
    expect(container.querySelector('a[href="/privacy#ai-feature-disclosures"]')).toBeNull()
    expect(container.textContent).not.toContain('AI assistance')
  })

  it('renders nothing for manual_complete exercises even when aiGradingNoticeActive is true', async () => {
    await act(async () => {
      root.render(
        <StudentExperienceProvider v2>
          <ContentBlockRenderer block={manualCompleteBlock} cohortId={1} aiGradingNoticeActive />
        </StudentExperienceProvider>,
      )
    })

    expect(container.querySelector('[data-testid="ai-grading-disclosure"]')).toBeNull()
    expect(container.querySelector('a[href="/privacy#ai-feature-disclosures"]')).toBeNull()
  })
})
