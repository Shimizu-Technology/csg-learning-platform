// @vitest-environment jsdom
import { MemoryRouter } from 'react-router-dom'
import { ConfirmProvider } from '../../contexts/ConfirmContext'
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { renderToStaticMarkup } from 'react-dom/server'
import { afterEach, describe, expect, it, vi } from 'vitest'

const viewer = vi.hoisted(() => ({ user: null as { id: number } | null }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => viewer }))
vi.mock('./LazyMarkdownEditor', async () => ({ LazyMarkdownEditor: (await import('./MarkdownEditor')).MarkdownEditor }))
vi.mock('../../contexts/ToastContext', () => ({
  useToast: () => ({ success: vi.fn(), error: vi.fn() }),
}))
vi.mock('./MarkdownRenderer', () => ({ MarkdownRenderer: ({ starterLinks, content, variant }: { content?: string; variant?: string; starterLinks?: { lessonReturn: { url: string; label?: string | null }; hint: string; newTab?: boolean } }) => (starterLinks ? <div data-starter-hint={starterLinks.hint} data-starter-return={starterLinks.lessonReturn.url} data-starter-label={starterLinks.lessonReturn.label ?? ''} data-starter-new-tab={String(Boolean(starterLinks.newTab))} /> : <div data-markdown-variant={variant}>{content}</div>) }))
vi.mock('./CodeEditor', () => ({ CodeEditor: ({ value, readOnly, busy, onChange }: { value: string; readOnly?: boolean; busy?: boolean; onChange?: (value: string) => void }) => <pre data-editor={readOnly || busy ? 'readonly' : 'editable'} onClick={() => onChange?.(`${value}\n# edited`)}>{value}</pre>, detectLanguage: () => 'python' }))
vi.mock('./FeedbackBody', () => ({ FeedbackBody: ({ feedback }: { feedback: string }) => <div data-feedback="">{feedback}</div> }))
vi.mock('./CodeRunner', () => ({ CodeRunner: () => null }))
const mockedVideoPlayer = vi.hoisted(() => ({
  lastProps: null as null | {
    initialPosition?: number
    onPlaybackStateChange?: (state: { currentTime: number; playing: boolean }) => void
    onUserSeek?: (seconds: number) => void
    stopAtSeconds?: number | null
  },
}))
vi.mock('./VideoPlayer', () => ({ VideoPlayer: ({ trackProgress, onSaveProgress, initialPosition, onPlaybackStateChange, onUserSeek, stopAtSeconds }: { trackProgress?: boolean; onSaveProgress: (data: object) => void; initialPosition?: number; onPlaybackStateChange?: (state: { currentTime: number; playing: boolean }) => void; onUserSeek?: (seconds: number) => void; stopAtSeconds?: number | null }) => {
  mockedVideoPlayer.lastProps = { initialPosition, onPlaybackStateChange, onUserSeek, stopAtSeconds }
  return <div data-video="playable" data-tracking={String(trackProgress)}><button onClick={(event) => {
    const position = Number(event.currentTarget.dataset.position ?? 9) + 1
    event.currentTarget.dataset.position = String(position)
    onSaveProgress({ last_position_seconds: position, total_watched_seconds: position, duration_seconds: 20 })
  }}>Simulate video progress</button></div>
} }))
vi.mock('./GradeDisplay', () => ({ GradeDisplay: () => null }))
const vimeo = vi.hoisted(() => ({
  create: vi.fn(),
  handlers: new Map<string, (event: { seconds: number; duration: number; playbackRate: number }) => void>(),
  pause: vi.fn(async () => undefined),
  setPlaybackRate: vi.fn(async (rate: number) => rate),
  destroy: vi.fn(async () => undefined),
}))
vi.mock('@vimeo/player', () => ({
  default: class {
    constructor(_element: HTMLElement, options: { url: string }) { vimeo.create(options.url) }
    on(event: string, callback: (event: { seconds: number; duration: number; playbackRate: number }) => void) { vimeo.handlers.set(event, callback) }
    getDuration = async () => 60
    setCurrentTime = async () => undefined
    ready = async () => undefined
    play = async () => undefined
    setPlaybackRate = vimeo.setPlaybackRate
    pause = vimeo.pause
    destroy = vimeo.destroy
  },
}))

import { ContentBlockRenderer } from './ContentBlockRenderer'
import { readPlaybackRate, rememberPlaybackRate } from '../../lib/playbackRate'
import { api } from '../../lib/api'
import { StudentExperienceProvider } from '../../lib/studentExperience'

function renderExercise(submissionType: string, isStaff: boolean) {
  return renderToStaticMarkup(
    <ContentBlockRenderer
      isStaff={isStaff}
      block={{
        id: 1,
        block_type: 'exercise',
        position: 0,
        title: 'Practice',
        body: null,
        video_url: null,
        filename: null,
        submission_type: submissionType,
        metadata: {},
      }}
    />,
  )
}

describe('staff lesson preview', () => {
  it('does not render manual completion controls for staff', () => {
    const staffMarkup = renderExercise('manual_complete', true)

    expect(staffMarkup).not.toContain('Mark complete')
    expect(renderExercise('manual_complete', false)).toContain('Mark complete')
  })

  it('does not render submission controls for staff', () => {
    const staffMarkup = renderExercise('text_submission', true)

    expect(staffMarkup).not.toContain('Write your solution')
    expect(staffMarkup).not.toContain('>Submit<')
    expect(renderExercise('text_submission', false)).toContain('Write your solution')
  })
})

describe('manual exercise completion (S-14)', () => {
  const manual = { id: 7, block_type: 'exercise', position: 0, title: 'Reflect', body: null, video_url: null, filename: null, submission_type: 'manual_complete', metadata: {} } as const
  const render = (v2: boolean) => renderToStaticMarkup(<StudentExperienceProvider v2={v2}><ContentBlockRenderer block={manual} cohortId={2} /></StudentExperienceProvider>)

  it('has one completion control with the new student experience on', () => {
    const html = render(true)
    expect(html.match(/<button/g)).toHaveLength(1)
    expect(html.match(/Mark complete/g)).toHaveLength(1)
    expect(html).toContain('aria-label="Exercise not complete yet"')
    expect(html).not.toContain('aria-label="Mark exercise complete"')
    expect(html).not.toMatch(/practice/i)
  })

  it('keeps both of today’s controls and copy when the switch is off', () => {
    const html = render(false)
    expect(html.match(/<button/g)).toHaveLength(2)
    expect(html).toContain('aria-label="Mark exercise complete"')
    expect(html).toContain('For practice exercises that don&#x27;t need a submission.')
  })
})

type Block = Parameters<typeof ContentBlockRenderer>[0]['block']

function checkpoint(overrides: Partial<Block> = {}): Block {
  return {
    id: 138,
    block_type: 'checkpoint',
    position: 0,
    title: 'Budget decision',
    body: null,
    video_url: null,
    filename: 'budget_decision.py',
    submission_type: 'text_submission',
    metadata: {},
    ...overrides,
  }
}

function submission(overrides: Partial<NonNullable<Block['submissions']>[number]> = {}) {
  return { submission_type: 'text_submission', repo_url: null, pr_url: null, live_url: null, branch: null, commit_sha: null, notes: null, updated_at: '2026-10-16T00:00:00Z', github_issue_url: null, github_code_url: null, id: 1, text: 'print("hi")', grade: null, feedback: null, graded_at: null, num_submissions: 1, created_at: '2026-10-16T00:00:00Z', ...overrides }
}

describe('checkpoint submissions', () => {
  it('gives a text-submission checkpoint the editor and a Submit button instead of a bare circle', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint()} cohortId={2} />)
    expect(html).toContain('Write your solution')
    expect(html).toContain('Submit checkpoint')
    expect(html).toContain('data-editor="editable"')
    expect(html).not.toContain('Mark complete')
  })

  it('does not repeat "Checkpoint" when the title already starts with it', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ title: 'Checkpoint 1 — budget decision' })} cohortId={2} />)
    expect(html).toContain('Checkpoint 1 — budget decision')
    expect(html).not.toMatch(/Checkpoint<\/span>.{0,80}· /)
    expect(renderExercise('text_submission', false)).toMatch(/Exercise<\/span><span[^>]*> · <\/span><span[^>]*>Practice/)
  })

  it('keeps a labeled toggle for checkpoints that do not take submissions', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ submission_type: 'manual_complete' })} cohortId={2} />)
    expect(html).toContain('Mark complete')
    expect(html).not.toContain('Submit checkpoint')
  })

  it('shows submitted work as waiting for review in a neutral pending tone', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ submissions: [submission()] })} cohortId={2} />)
    expect(html).toContain('Submitted · waiting for review')
    expect(html).toContain('bg-surface-sunken')
    expect(html).not.toContain('bg-primary-soft')
    expect(html).toContain('Update submission')
  })

  it('keeps passing reviewed work inspectable without creating another attempt', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ submissions: [submission({ grade: 'A' })] })} cohortId={2} />)
    expect(html).toContain('Exercise reviewed.')
    expect(html).toContain('Your submission')
    expect(html).not.toContain('data-editor="editable"')
    expect(html).not.toContain('Update submission</button>')
  })

  it('shows the latest feedback exactly once and earlier feedback in history', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ submissions: [
      submission({ id: 2, num_submissions: 2, grade: 'R', feedback: 'Latest: explain **why**', graded_at: '2026-10-17T00:00:00Z' }),
      submission({ id: 1, grade: 'R', feedback: 'First try feedback', graded_at: '2026-10-16T00:00:00Z' }),
    ] })} cohortId={2} />)
    expect(html.match(/Latest: explain \*\*why\*\*/g)).toHaveLength(1)
    expect(html.match(/First try feedback/g)).toHaveLength(1)
    expect(html).toContain('Redo requested')
    expect(html).toContain('Earlier feedback')
  })
})

describe('submission drafts', () => {
  afterEach(() => {
    localStorage.clear()
    document.body.innerHTML = ''
  })

  it('labels the five-row Python explanation and describes its character count only near the limit', async () => {
    const block = checkpoint({ submission_config: { runner: { enabled: true, language: 'python' } } })
    const container = document.createElement('div')
    const root = createRoot(container)
    await act(async () => root.render(<ContentBlockRenderer block={block} cohortId={2} />))
    const field = container.querySelector<HTMLTextAreaElement>('[data-testid="code-workspace-explanation"]')!
    expect(field.rows).toBe(5)
    expect(field.maxLength).toBe(5000)
    for (const length of [4499, 4500, 5000, 0]) {
      await act(async () => {
        Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(field, 'a'.repeat(length))
        field.dispatchEvent(new Event('input', { bubbles: true }))
      })
      expect(field.closest('label')?.querySelector('span')?.textContent).toBe('Your explanation')
      const counter = field.getAttribute('aria-describedby')
      if (length < 4500) expect(counter).toBeNull()
      else expect(container.querySelector(`[id="${counter}"]`)?.textContent).toBe(`${length.toLocaleString('en-US')} / 5,000 characters`)
    }
    act(() => root.unmount())
  })

  it('restores an explanation-only edit, retains it after a failed PATCH and discards both fields together', async () => {
    const key = 'csg-learn:submission-draft:v1:me:2:138'
    const notes = 'The answer is seven.\n\nI counted twice.'
    const text = 'print(7)'
    const block = checkpoint({
      submission_config: { runner: { enabled: true, language: 'python' } },
      submissions: [submission({ text, notes: 'Previous explanation' })],
    })
    const update = vi.spyOn(api, 'updateSubmission').mockResolvedValue({ data: null, error: 'Offline', status: 503 })
    const container = document.createElement('div')
    document.body.appendChild(container)
    const form = <ContentBlockRenderer block={block} cohortId={2} />
    const explanation = () => container.querySelector<HTMLTextAreaElement>('[data-testid="code-workspace-explanation"]')!
    let root = createRoot(container)
    await act(async () => root.render(form))
    expect(explanation().value).toBe('Previous explanation')
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(explanation(), notes)
      explanation().dispatchEvent(new Event('input', { bubbles: true }))
    })
    window.dispatchEvent(new Event('pagehide'))
    expect(JSON.parse(localStorage.getItem(key)!)).toMatchObject({ text, notes })
    act(() => root.unmount())
    root = createRoot(container)
    await act(async () => root.render(form))
    expect(explanation().value).toBe(notes)
    await act(async () => container.querySelector<HTMLButtonElement>('[data-testid="code-workspace-submit"]')!.click())
    expect(update).toHaveBeenCalledWith(1, { cohort_id: 2, text, notes })
    expect(JSON.parse(localStorage.getItem(key)!)).toMatchObject({ text, notes })
    expect(explanation().value).toBe(notes)
    act(() => root.unmount())
    root = createRoot(container)
    await act(async () => root.render(form))
    const discard = Array.from(container.querySelectorAll('button')).find(button => button.textContent === 'Discard draft')!
    await act(async () => discard.click())
    expect(explanation().value).toBe('Previous explanation')
    expect(container.querySelector('[data-editor]')?.textContent).toBe(text)
    expect(localStorage.getItem(key)).toBeNull()
    act(() => root.unmount())
    update.mockRestore()
  })

  it('prefills a Python redo, accepts an empty explanation and keeps existing notes with older code-only drafts', async () => {
    const key = 'csg-learn:submission-draft:v1:me:2:138'
    const text = 'print(7)'
    const block = checkpoint({
      submission_config: { runner: { enabled: true, language: 'python' } },
      submissions: [submission({ text, grade: 'R', notes: 'Previous explanation' })],
    })
    const create = vi.spyOn(api, 'createSubmission').mockResolvedValue({ data: null, error: 'Offline', status: 503 })
    localStorage.setItem(key, JSON.stringify({ version: 1, text: 'print(8)', savedAt: '2026-10-18T07:00:00Z' }))
    const container = document.createElement('div')
    const root = createRoot(container)
    await act(async () => root.render(<ContentBlockRenderer block={block} cohortId={2} />))
    const explanation = container.querySelector<HTMLTextAreaElement>('[data-testid="code-workspace-explanation"]')!
    expect(explanation.value).toBe('Previous explanation')
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(explanation, '')
      explanation.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => container.querySelector<HTMLButtonElement>('[data-testid="code-workspace-submit"]')!.click())
    expect(create).toHaveBeenCalledWith({ cohort_id: 2, content_block_id: 138, text: 'print(8)', notes: '' })
    act(() => root.unmount())
    create.mockRestore()
  })

  it('sends the checks revision the page loaded on a Python create and edit, and leaves it out when the page has none', async () => {
    const revision = `sha256:${'a'.repeat(64)}`
    const python = { runner: { enabled: true, language: 'python' } }
    const create = vi.spyOn(api, 'createSubmission').mockResolvedValue({ data: null, error: 'Offline', status: 503 })
    const update = vi.spyOn(api, 'updateSubmission').mockResolvedValue({ data: null, error: 'Offline', status: 503 })
    const submit = async (block: Block) => {
      const container = document.createElement('div')
      document.body.appendChild(container)
      const root = createRoot(container)
      await act(async () => root.render(<ContentBlockRenderer block={block} cohortId={2} />))
      await act(async () => container.querySelector<HTMLButtonElement>('[data-testid="code-workspace-submit"]')!.click())
      act(() => root.unmount())
      localStorage.clear()
    }

    await submit(checkpoint({ submission_config: python, runner_checks_revision: revision, submissions: [submission({ grade: 'R' })] }))
    expect(create).toHaveBeenLastCalledWith(expect.objectContaining({ content_block_id: 138, loaded_checks_revision: revision }))
    await submit(checkpoint({ submission_config: python, runner_checks_revision: revision, submissions: [submission()] }))
    expect(update).toHaveBeenLastCalledWith(1, expect.objectContaining({ text: 'print("hi")', loaded_checks_revision: revision }))

    // No revision on the page (an older API response): nothing is sent, and the server records "not known".
    await submit(checkpoint({ submission_config: python, submissions: [submission({ grade: 'R' })] }))
    expect(create).toHaveBeenCalledTimes(2)
    expect(create.mock.lastCall![0]).not.toHaveProperty('loaded_checks_revision')
    await submit(checkpoint({ submission_config: python, runner_checks_revision: null, submissions: [submission()] }))
    expect(update).toHaveBeenCalledTimes(2)
    expect(update.mock.lastCall![1]).not.toHaveProperty('loaded_checks_revision')
    create.mockRestore()
    update.mockRestore()
  })

  it('restores an unsent draft for the block with a discard option', async () => {
    localStorage.setItem('csg-learn:submission-draft:v1:me:2:138', JSON.stringify({ version: 1, text: 'if x:\n    print(x)', savedAt: '2026-10-18T07:00:00Z' }))
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => { root.render(<ContentBlockRenderer block={checkpoint({ submissions: [submission()] })} cohortId={2} />) })

    expect(container.querySelector('[data-editor="editable"]')?.textContent).toBe('if x:\n    print(x)')
    expect(container.textContent).toContain('Restored your unsent draft')

    const discard = Array.from(container.querySelectorAll('button')).find((button) => button.textContent === 'Discard draft')!
    await act(async () => { discard.click() })
    expect(localStorage.getItem('csg-learn:submission-draft:v1:me:2:138')).toBeNull()
    expect(container.querySelector('[data-editor="editable"]')?.textContent).toBe('print("hi")')
    act(() => root.unmount())
  })

  it('PATCHes the ungraded attempt and preserves the edited draft and API validation error', async () => {
    const create = vi.spyOn(api, 'createSubmission')
    const update = vi.spyOn(api, 'updateSubmission').mockResolvedValue({ data: null, error: 'Submission text is required', status: 422 })
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => { root.render(<ContentBlockRenderer block={checkpoint({ submissions: [submission()] })} cohortId={2} />) })
    await act(async () => { (container.querySelector('[data-editor="editable"]') as HTMLElement).click() })
    await act(async () => { Array.from(container.querySelectorAll('button')).find((button) => button.textContent === 'Update submission')!.click() })
    expect(update).toHaveBeenCalledWith(1, { cohort_id: 2, text: 'print("hi")\n# edited' })
    expect(create).not.toHaveBeenCalled()
    expect(container.textContent).toContain('Submission text is required')
    expect(container.querySelector('[data-editor="editable"]')?.textContent).toContain('# edited')
    expect(localStorage.getItem('csg-learn:submission-draft:v1:me:2:138')).toContain('# edited')
    act(() => root.unmount())
    update.mockRestore()
    create.mockRestore()
  })

  it('keeps the saved edit visible while the parent still has the previous version of the same attempt', async () => {
    const saved = { grading_scale: 'letter_abc_redo' as const, module_position: null, course_delivery: null, week_number: null, cohort_id: 2, enrollment_id: 1, latest_submission_id: 1, submission_config: {}, rubric: null, cohort_name: null, ...submission(), content_block_id: 138, user_id: 4, user_name: 'Learner', text: 'print("hi")\n# edited', updated_at: '2026-10-22T00:00:00Z', graded_by: null, github_issue_url: null, github_code_url: null, content_block_title: 'Checkpoint', content_block_type: 'checkpoint', lesson_title: 'Lesson', lesson_id: 3, module_id: 2, module_name: 'Module', filename: null, language_hint: null }
    const update = vi.spyOn(api, 'updateSubmission').mockResolvedValue({ data: { submission: saved }, error: null })
    const container = document.createElement('div')
    const root = createRoot(container)
    await act(async () => { root.render(<ContentBlockRenderer block={checkpoint({ submissions: [submission()] })} cohortId={2} />) })
    await act(async () => { (container.querySelector('[data-editor="editable"]') as HTMLElement).click() })
    await act(async () => { Array.from(container.querySelectorAll('button')).find((button) => button.textContent === 'Update submission')!.click() })
    expect(container.querySelector('[data-editor="editable"]')?.textContent).toBe(saved.text)
    expect(container.textContent).toContain('Updated. Your instructor will review it')
    expect(container.textContent).toContain('Your submission')
    expect(localStorage.getItem('csg-learn:submission-draft:v1:me:2:138')).toBeNull()
    await act(async () => { root.render(<ContentBlockRenderer block={checkpoint({ submissions: [submission({ text: 'Other cohort work' })] })} cohortId={3} />) })
    expect(container.querySelector('[data-editor="editable"]')?.textContent).toBe('Other cohort work')
    act(() => root.unmount())
    update.mockRestore()
  })

  it('creates a new attempt after a redo', async () => {
    const create = vi.spyOn(api, 'createSubmission').mockResolvedValue({ data: null, error: 'Try later' })
    const update = vi.spyOn(api, 'updateSubmission')
    const container = document.createElement('div')
    const root = createRoot(container)
    await act(async () => { root.render(<ContentBlockRenderer block={checkpoint({ submissions: [submission({ grade: 'R' })] })} cohortId={2} />) })
    await act(async () => { Array.from(container.querySelectorAll('button')).find((button) => button.textContent === 'Resubmit checkpoint')!.click() })
    expect(create).toHaveBeenCalledWith({ content_block_id: 138, cohort_id: 2, text: 'print("hi")' })
    expect(update).not.toHaveBeenCalled()
    act(() => root.unmount())
    update.mockRestore()
    create.mockRestore()
  })

  it('saves an edit made right before leaving the lesson', async () => {
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => { root.render(<ContentBlockRenderer block={checkpoint()} cohortId={2} />) })
    await act(async () => { (container.querySelector('[data-editor="editable"]') as HTMLElement).click() })
    act(() => root.unmount())
    expect(JSON.parse(localStorage.getItem('csg-learn:submission-draft:v1:me:2:138') || '{}').text).toBe('\n# edited')
  })

  it('ignores a draft older than the latest saved submission', async () => {
    localStorage.setItem('csg-learn:submission-draft:v1:me:2:138', JSON.stringify({ version: 1, text: 'old draft', savedAt: '2026-10-15T00:00:00Z' }))
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => { root.render(<ContentBlockRenderer block={checkpoint({ submissions: [submission()] })} cohortId={2} />) })
    expect(container.querySelector('[data-editor="editable"]')?.textContent).toBe('print("hi")')
    expect(container.textContent).not.toContain('Restored your unsent draft')
    expect(localStorage.getItem('csg-learn:submission-draft:v1:me:2:138')).toBeNull()
    act(() => root.unmount())
  })

  it('locks the editor while a submission is in flight and unlocks it after a failure', async () => {
    let finish: (value: Awaited<ReturnType<typeof api.createSubmission>>) => void = () => {}
    const spy = vi.spyOn(api, 'createSubmission').mockReturnValue(new Promise((resolve) => { finish = resolve }))
    localStorage.setItem('csg-learn:submission-draft:v1:me:2:138', JSON.stringify({ version: 1, text: 'print(1)', savedAt: '2026-10-18T07:00:00Z' }))
    const container = document.createElement('div')
    document.body.appendChild(container)
    const root = createRoot(container)
    await act(async () => { root.render(<ContentBlockRenderer block={checkpoint()} cohortId={2} />) })
    const submit = Array.from(container.querySelectorAll('button')).find((button) => button.textContent?.includes('Submit checkpoint'))!
    await act(async () => { submit.click() })
    expect(container.querySelector('[data-editor]')?.getAttribute('data-editor')).toBe('readonly')
    await act(async () => { finish({ data: null, error: 'Failed to fetch', errorKind: 'network' }) })
    expect(container.querySelector('[data-editor]')?.getAttribute('data-editor')).toBe('editable')
    expect(container.textContent).toContain("couldn't reach CSG Learn")
    expect(localStorage.getItem('csg-learn:submission-draft:v1:me:2:138')).toContain('print(1)')
    spy.mockRestore()
    act(() => root.unmount())
  })
})

describe('feedback block (one warning card, neutral history, one badge)', () => {
  const redoBlock = {
    id: 7,
    block_type: 'exercise',
    position: 0,
    title: 'Repair two errors',
    body: null,
    video_url: null,
    filename: 'exercise_02.py',
    submission_type: 'text_submission',
    metadata: {},
    submissions: [
      { id: 3, text: 'print(name)', grade: 'R', feedback: 'Define the name first.', graded_at: '2026-10-16T00:00:00Z', num_submissions: 2, created_at: '2026-10-16T00:00:00Z' },
      { id: 2, text: 'print(nme)', grade: 'R', feedback: 'Look at the spelling.', graded_at: '2026-10-14T00:00:00Z', num_submissions: 1, created_at: '2026-10-14T00:00:00Z' },
    ],
  }

  it('shows the latest feedback once, inside a single warning card', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={redoBlock} cohortId={2} />)
    const warningCards = html.match(/border-warning-line bg-warning-soft/g) || []
    // One status badge (header) + one feedback card.
    expect(warningCards.length).toBe(2)
    expect(html.match(/Redo requested<\/span>/g)?.length).toBe(1)
    expect(html).toContain('aria-label="Instructor feedback: redo requested"')
    expect(html.match(/Define the name first\./g)?.length).toBe(1)
  })

  it('keeps submission history neutral', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={redoBlock} cohortId={2} />)
    const history = html.slice(html.indexOf('Your submissions'))
    // The Copy button's own failure state is the only status colour allowed in the history.
    expect(history.replace(/data-\[state=failed\]:[\w-]+/g, '')).not.toMatch(/warning-|danger-|red-/)
    expect(history).toContain('Earlier feedback · redo requested')
  })

  it('has exactly one primary action in the exercise (Resubmit)', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={redoBlock} cohortId={2} />)
    expect(html.match(/data-variant="primary"/g)?.length).toBe(1)
    expect(html).toContain('Resubmit')
  })
})

describe('Hafa Code starter link context', () => {
  const lessonReturn = { url: 'https://learn.codeschoolofguam.com/lessons/419?cohort_id=5#block-138', label: 'Orientation — your first run' }

  it('tells learners to paste into a text submission and only to practice elsewhere', () => {
    const submit = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ body: 'Open the starter.' })} cohortId={2} lessonReturn={lessonReturn} />)
    expect(submit).toContain('data-starter-hint="submit"')
    expect(submit).toContain('data-starter-return="https://learn.codeschoolofguam.com/lessons/419?cohort_id=5#block-138"')
    expect(submit).toContain('data-starter-label="Orientation — your first run"')

    const reading = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ block_type: 'text', submission_type: 'manual_complete', body: 'Worked example.' })} cohortId={2} lessonReturn={lessonReturn} />)
    expect(reading).toContain('data-starter-hint="practice"')

    const repo = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ block_type: 'exercise', submission_type: 'repo_url_submission', body: 'Open the starter.' })} cohortId={2} lessonReturn={lessonReturn} />)
    expect(repo).toContain('data-starter-hint="practice"')
  })

  it('does not point staff or a closed submission at a paste box', () => {
    const staff = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ body: 'Open the starter.' })} cohortId={2} isStaff lessonReturn={lessonReturn} />)
    expect(staff).toContain('data-starter-hint="practice"')
    const closed = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ body: 'Open the starter.' })} cohortId={2} submissionsLocked submissionsCloseAt="2026-10-01T00:00:00Z" lessonReturn={lessonReturn} />)
    expect(closed).toContain('data-starter-hint="practice"')
  })

  it('lets the editor preview force a new tab', () => {
    expect(renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ body: 'x' })} lessonReturn={lessonReturn} starterOpensNewTab />)).toContain('data-starter-new-tab="true"')
    expect(renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ body: 'x' })} lessonReturn={lessonReturn} />)).toContain('data-starter-new-tab="false"')
  })

  it('passes no starter context outside a lesson', () => {
    expect(renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ body: 'Open the starter.' })} cohortId={2} />)).not.toContain('data-starter-hint')
  })
})


describe('past-course review', () => {
  it('keeps submitted code and feedback readable with disabled submission controls', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer readOnly cohortId={2} block={checkpoint({ submissions: [submission({ grade: 'R', feedback: 'Explain the loop.' })] })} />)
    expect(html).toContain('Review only')
    expect(html).toContain('Explain the loop.')
    // Submitted code is read in the shared code block, with line numbers.
    expect(html).toContain('class="code-block')
    expect(html).toContain('data-line-numbers')
    expect(html).toContain('print(&quot;hi&quot;)')
    expect(html).not.toContain('Revise and resubmit')
    expect(html).not.toContain('resubmit below')
    expect(html).not.toContain('Closed the close time')
  })

  it.each(['text', 'exercise', 'checkpoint', 'video'] as const)('prevents %s writes, including reopening completed practice', async (blockType) => {
    const update = vi.spyOn(api, 'updateProgress')
    const video = vi.spyOn(api, 'updateContentBlockVideoProgress')
    const attempt = vi.spyOn(api, 'attemptKnowledgeCheck')
    const container = document.createElement('div')
    const root = createRoot(container)
    const block = checkpoint({ block_type: blockType, submission_type: 'manual_complete', progress: { status: 'completed', completed_at: '2026-10-01T00:00:00Z' },
      ...(blockType === 'video' ? { s3_video_key: 'lesson.mp4' } : {}),
      ...(blockType === 'checkpoint' ? { knowledge_check: { objective_code: null, id: 6, prompt: 'Which value?', options: ['One', 'Two'], attempt_count: 0, latest_attempt: null } } : {}),
    })
    await act(async () => { root.render(<ContentBlockRenderer block={block} cohortId={2} readOnly />) })
    if (blockType === 'video') {
      expect(container.querySelector('[data-video]')?.getAttribute('data-tracking')).toBe('false')
      await act(async () => { Array.from(container.querySelectorAll('button')).filter((button) => button.textContent?.startsWith('Simulate')).forEach((button) => button.click()) })
    } else {
      const controls = Array.from(container.querySelectorAll('button'))
      const writeControls = controls.filter((button) => /Mark|Done|answer|One|Two/i.test(`${button.textContent} ${button.getAttribute('aria-label')}`))
      if (blockType === 'checkpoint') expect(writeControls.length).toBeGreaterThan(0)
      else expect(writeControls).toHaveLength(0)
      expect(writeControls.every((button) => button.disabled)).toBe(true)
      await act(async () => { writeControls.forEach((button) => button.click()) })
    }
    expect(update).not.toHaveBeenCalled()
    expect(video).not.toHaveBeenCalled()
    expect(attempt).not.toHaveBeenCalled()
    act(() => root.unmount())
  })
})

describe('hosted video completion', () => {
  afterEach(() => vi.restoreAllMocks())

  it('refreshes the lesson once when the video becomes complete, not on every later save', async () => {
    const save = vi.spyOn(api, 'updateContentBlockVideoProgress').mockResolvedValue({ data: { video_progress: { content_block_id: 1, last_position: 10, total_watched: 10, duration: 20, status: 'completed', completed: true } } } as Awaited<ReturnType<typeof api.updateContentBlockVideoProgress>>)
    const refresh = vi.fn()
    const container = document.createElement('div')
    const root = createRoot(container)
    const block = checkpoint({ block_type: 'video', submission_type: null, s3_video_key: 'lesson.mp4' })
    await act(async () => { root.render(<ContentBlockRenderer block={block} cohortId={2} onProgressUpdate={refresh} />) })
    const progress = Array.from(container.querySelectorAll('button')).find((button) => button.textContent === 'Simulate video progress')!
    for (let i = 0; i < 3; i += 1) await act(async () => { progress.click() })
    expect(save).toHaveBeenCalledTimes(3)
    expect(refresh).toHaveBeenCalledOnce()
    act(() => root.unmount())
  })
})

describe('hosted video completion in flight', () => {
  afterEach(() => vi.restoreAllMocks())

  it('refreshes the lesson once when two queued saves both report completion', async () => {
    const resolvers: Array<(value: Awaited<ReturnType<typeof api.updateContentBlockVideoProgress>>) => void> = []
    vi.spyOn(api, 'updateContentBlockVideoProgress').mockImplementation(() => new Promise((resolve) => { resolvers.push(resolve) }))
    const refresh = vi.fn()
    const container = document.createElement('div')
    const root = createRoot(container)
    await act(async () => { root.render(<ContentBlockRenderer block={checkpoint({ block_type: 'video', submission_type: null, s3_video_key: 'lesson.mp4' })} cohortId={2} onProgressUpdate={refresh} />) })
    const progress = Array.from(container.querySelectorAll('button')).find((button) => button.textContent === 'Simulate video progress')!
    await act(async () => { progress.click(); progress.click() })
    const completed = { data: { video_progress: { content_block_id: 1, last_position: 10, total_watched: 10, duration: 20, status: 'completed', completed: true } } } as Awaited<ReturnType<typeof api.updateContentBlockVideoProgress>>
    expect(resolvers).toHaveLength(1)
    await act(async () => { resolvers[0](completed) })
    expect(resolvers).toHaveLength(2)
    await act(async () => { resolvers[1](completed) })
    expect(refresh).toHaveBeenCalledOnce()
    act(() => root.unmount())
  })
})

describe('linked recording compatibility and recovery', () => {
  const segments = [
    { label: 'Core', start_seconds: 5, end_seconds: 7, required: true },
    { label: 'Edited', start_seconds: 1, end_seconds: 3, required: true },
  ]
  const emit = (event: string, seconds = 0) => vimeo.handlers.get(event)?.({ seconds, duration: 60, playbackRate: 2 })
  const block = checkpoint({ block_type: 'recording', video_url: 'https://vimeo.com/123456/98765',
    metadata: { video_segments: segments } })
  afterEach(() => {
    vimeo.create.mockClear()
    vimeo.handlers.clear()
    viewer.user = null
    vimeo.pause.mockClear()
    vimeo.destroy.mockClear()
    vi.restoreAllMocks()
    vi.useRealTimers()
  })

  it.each([false, true])('tries the saved Vimeo speed and accepts a learner change (rate unavailable=%s)', async (unavailable) => {
    viewer.user = { id: 117 }
    rememberPlaybackRate(117, 0.9)
    vimeo.setPlaybackRate.mockClear()
    if (unavailable) vimeo.setPlaybackRate.mockRejectedValueOnce(new Error('Playback speed disabled'))
    const root = createRoot(document.createElement('div'))
    try {
      await act(async () => root.render(<ContentBlockRenderer block={block} cohortId={2} />))
      expect(vimeo.setPlaybackRate).toHaveBeenCalledWith(0.9)
      expect(readPlaybackRate(117)).toBe(0.9)
      if (!unavailable) {
        vimeo.handlers.get('playbackratechange')?.({ seconds: 0, duration: 60, playbackRate: 0.9 })
        vimeo.handlers.get('playbackratechange')?.({ seconds: 0, duration: 60, playbackRate: 1.5 })
        expect(readPlaybackRate(117)).toBe(1.5)
      }
    } finally {
      act(() => root.unmount())
      localStorage.clear()
    }
  })

  it('follows a speed chosen in another player without saving Vimeo\'s rounded echo', async () => {
    viewer.user = { id: 117 }
    rememberPlaybackRate(117, 1)
    vimeo.setPlaybackRate.mockClear()
    const root = createRoot(document.createElement('div'))
    try {
      await act(async () => root.render(<ContentBlockRenderer block={block} cohortId={2} />))
      vimeo.handlers.get('playbackratechange')?.({ seconds: 0, duration: 60, playbackRate: 1 })
      act(() => rememberPlaybackRate(117, 1.1))
      expect(vimeo.setPlaybackRate).toHaveBeenLastCalledWith(1.1)
      const heard: number[] = []
      const listen = (event: Event) => heard.push((event as CustomEvent<{ rate: number }>).detail.rate)
      window.addEventListener('csg:playback-rate-change', listen)
      vimeo.handlers.get('playbackratechange')?.({ seconds: 0, duration: 60, playbackRate: 1.125 })
      window.removeEventListener('csg:playback-rate-change', listen)
      expect(readPlaybackRate(117)).toBe(1.1)
      expect(heard).toEqual([])
      vimeo.handlers.get('playbackratechange')?.({ seconds: 0, duration: 60, playbackRate: 1.5 })
      expect(readPlaybackRate(117)).toBe(1.5)
    } finally {
      act(() => root.unmount())
      localStorage.clear()
    }
  })

  it.each(['event', 'snapshot', 'rejected'])('handles YouTube restore with %s before the first manual pick', async (ack) => {
    viewer.user = { id: 117 }
    rememberPlaybackRate(117, 1.75)
    const container = document.body.appendChild(document.createElement('div'))
    const root = createRoot(container)
    try {
      await act(async () => root.render(<ContentBlockRenderer block={{ ...block, video_url: 'https://youtu.be/abcdef12345' }} cohortId={2} />))
      const frame = container.querySelector('iframe')!
      const postMessage = vi.spyOn(frame.contentWindow!, 'postMessage')
      const deliver = (data: object, origin = 'https://www.youtube.com') =>
        window.dispatchEvent(new MessageEvent('message', { origin, source: frame.contentWindow, data }))
      const initial = { event: 'initialDelivery', info: { availablePlaybackRates: [1, 1.5, 2] } }
      deliver(initial, 'https://example.invalid')
      expect(postMessage).not.toHaveBeenCalled()
      deliver(initial)
      expect(postMessage).toHaveBeenCalledWith(JSON.stringify({ event: 'command', func: 'setPlaybackRate', args: [1.5] }), 'https://www.youtube.com')
      // YouTube can report the old rate before applying setPlaybackRate.
      deliver({ event: 'infoDelivery', info: { playbackRate: 1 } })
      if (ack === 'snapshot') deliver({ event: 'infoDelivery', info: { playbackRate: 1.5 } })
      if (ack !== 'rejected') deliver({ event: 'onPlaybackRateChange', info: 1.5 })
      expect(readPlaybackRate(117)).toBe(1.75)
      const manualRate = ack === 'rejected' ? 1 : 2
      deliver({ event: 'infoDelivery', info: { playbackRate: manualRate } })
      expect(readPlaybackRate(117)).toBe(1.75)
      deliver({ event: 'onPlaybackRateChange', info: manualRate })
      expect(readPlaybackRate(117)).toBe(manualRate)
      deliver({ event: 'onPlaybackRateChange', info: 2.5 })
      expect(readPlaybackRate(117)).toBe(manualRate)
    } finally {
      act(() => root.unmount())
      container.remove()
      localStorage.clear()
    }
  })

  it.each([['http', false], ['http', true], ['https', false]])('preserves source-less Vimeo completion (%s, readOnly=%s)', async (protocol, readOnly) => {
    const update = vi.spyOn(api, 'updateProgress').mockResolvedValue({ data: null, error: null })
    const save = vi.spyOn(api, 'updateContentBlockVideoProgress')
    const refresh = vi.fn()
    const root = createRoot(document.createElement('div'))
    try {
      await act(async () => root.render(<ContentBlockRenderer block={{ ...block, video_url: protocol + '://vimeo.com/123456/98765' }} cohortId={2} readOnly={readOnly} onProgressUpdate={refresh} />))
      expect(vimeo.create).toHaveBeenCalledWith('https://vimeo.com/123456/98765')
      await act(async () => emit('ended', 60))
      expect(update).toHaveBeenCalledTimes(readOnly ? 0 : 1)
      if (!readOnly) expect(update).toHaveBeenCalledWith(block.id, 'completed', 2, undefined, 'player')
      expect(refresh).toHaveBeenCalledTimes(readOnly ? 0 : 1)
      expect(save).not.toHaveBeenCalled()
    } finally { act(() => root.unmount()) }
  })

  it('does not send completion_source when manually marking a legacy embeddable video complete', async () => {
    const update = vi.spyOn(api, 'updateProgress').mockResolvedValue({ data: null, error: null })
    const container = document.createElement('div')
    const root = createRoot(container)
    try {
      await act(async () => root.render(<ContentBlockRenderer block={{ ...block, video_url: 'http://vimeo.com/123456/98765' }} cohortId={2} />))
      const completeButton = Array.from(container.querySelectorAll('button')).find((button) => button.textContent?.includes('Mark complete'))
      expect(completeButton).toBeDefined()
      await act(async () => completeButton!.click())
      expect(update).toHaveBeenCalledWith(block.id, 'completed', 2)
    } finally { act(() => root.unmount()) }
  })

  it.each([false, true])('handles authenticated YouTube ended events with the correct completion path (source=%s)', async (withSource) => {
    const update = vi.spyOn(api, 'updateProgress').mockResolvedValue({ data: null, error: null })
    const save = vi.spyOn(api, 'updateContentBlockVideoProgress').mockResolvedValue({ data: null, error: 'Unavailable', status: 503 })
    const container = document.body.appendChild(document.createElement('div'))
    const root = createRoot(container)
    try {
      const youtube = { ...block, video_url: withSource ? 'https://youtu.be/abcdef12345' : 'http://youtu.be/abcdef12345',
        ...(withSource ? { video_progress_sources: { default: 'source' } } : {}) }
      await act(async () => root.render(<ContentBlockRenderer block={youtube} cohortId={2} />))
      const frame = container.querySelector('iframe')!
      expect(frame.src).toMatch(/^https:\/\/www\.youtube\.com\/embed\/abcdef12345\?/u)
      const deliver = (origin: string, data: object) => window.dispatchEvent(new MessageEvent('message', { origin, source: frame.contentWindow, data }))
      const ended = { event: 'onStateChange', id: block.id, info: 0 }
      await act(async () => deliver('https://not-youtube.invalid', ended))
      expect(update).not.toHaveBeenCalled()
      expect(save).not.toHaveBeenCalled()
      await act(async () => {
        if (withSource) deliver('https://www.youtube.com', { event: 'infoDelivery', info: { duration: 60 } })
        deliver('https://www.youtube.com', ended)
      })
      expect(update).toHaveBeenCalledTimes(withSource ? 0 : 1)
      if (!withSource) expect(update).toHaveBeenCalledWith(block.id, 'completed', 2, undefined, 'player')
      expect(save).toHaveBeenCalledTimes(withSource ? 1 : 0)
      if (withSource) expect(save).toHaveBeenCalledWith(block.id, expect.objectContaining({ video_source: 'source', total_watched_seconds: 0 }), 2)
    } finally {
      act(() => root.unmount())
      container.remove()
    }
  })

  it.each(['retry', 'replay', 'seek'])('handles a failed final playlist save followed by %s', async (action) => {
    const save = vi.spyOn(api, 'updateContentBlockVideoProgress')
      .mockResolvedValueOnce({ data: null, error: 'Unavailable', status: 503 })
      .mockResolvedValueOnce({ data: { video_progress: { completed: true } } } as never)
    const advance = vi.fn()
    const container = document.body.appendChild(document.createElement('div'))
    const root = createRoot(container)
    try {
      const youtube = { ...block, video_url: 'https://youtu.be/abcdef12345', video_progress_sources: { default: 'source' } }
      await act(async () => root.render(<ContentBlockRenderer block={youtube} cohortId={2} onVideoEnded={advance} />))
      const frame = container.querySelector('iframe')!
      const deliver = (data: object) => window.dispatchEvent(new MessageEvent('message', {
        origin: 'https://www.youtube.com', source: frame.contentWindow, data,
      }))
      await act(async () => {
        deliver({ event: 'infoDelivery', info: { duration: 60 } })
        deliver({ event: 'onStateChange', id: block.id, info: 0 })
      })
      expect(save).toHaveBeenCalledTimes(1)
      expect(advance).not.toHaveBeenCalled()
      const retry = Array.from(container.querySelectorAll('button')).find((button) => button.textContent === 'Retry saving progress')
      expect(retry).toBeDefined()
      if (action === 'replay') {
        await act(async () => deliver({ event: 'infoDelivery', info: { playerState: 1, currentTime: 5 } }))
      } else {
        if (action === 'seek') {
          await act(async () => deliver({ event: 'infoDelivery', info: { currentTime: 5 } }))
        }
        await act(async () => retry!.click())
      }
      expect(save).toHaveBeenCalledTimes(2)
      expect(advance).toHaveBeenCalledTimes(action === 'retry' ? 1 : 0)
    } finally {
      act(() => root.unmount())
      container.remove()
    }
  })

  it('settles a fast Vimeo seek without awarding the jump', async () => {
    const clock = vi.spyOn(performance, 'now').mockReturnValue(0)
    const save = vi.spyOn(api, 'updateContentBlockVideoProgress').mockResolvedValue({ data: null, error: 'Unavailable', status: 503 })
    const container = document.createElement('div')
    const root = createRoot(container)
    try {
      await act(async () => root.render(<ContentBlockRenderer block={{ ...block, video_progress_sources: { default: 'source' } }} />))
      await act(async () => container.querySelector<HTMLButtonElement>('button[aria-label^="Play Core"]')!.click())
      await act(async () => {
        emit('play')
        emit('playbackratechange')
        emit('timeupdate', 0)
        emit('seeking')
        clock.mockReturnValue(100)
        emit('seeked', 5.35)
        clock.mockReturnValue(550)
        emit('timeupdate', 6.2)
        clock.mockReturnValue(950)
        emit('timeupdate', 7)
      })
      expect(vimeo.pause).toHaveBeenCalledOnce()
      expect(save).toHaveBeenLastCalledWith(block.id, expect.objectContaining({ total_watched_seconds: 1, completed_section_ranges: ['5:7'] }), undefined)
    } finally { act(() => root.unmount()) }
  })

  it('retains coverage across an in-flight metadata refresh and retries a valid range alongside a rejection', async () => {
    vi.useFakeTimers()
    const clock = vi.spyOn(performance, 'now').mockReturnValue(0)
    type Response = Awaited<ReturnType<typeof api.updateContentBlockVideoProgress>>
    const result = (fields: NonNullable<Response['data']>['video_progress']): Response => ({ data: { video_progress: fields }, error: null })
    const progress = { content_block_id: block.id, last_position: 7, total_watched: 4, duration: 60, status: 'in_progress', completed: false }
    let finishFailedSave!: (response: Response) => void
    const save = vi.spyOn(api, 'updateContentBlockVideoProgress')
      .mockResolvedValueOnce(result({ ...progress, completed_video_sections: {} }))
      .mockImplementationOnce(() => new Promise(resolve => { finishFailedSave = resolve }))
      .mockResolvedValueOnce(result({ ...progress, completed_video_sections: {}, section_rejected_ranges: ['1:3'], section_retry_after_seconds: 2 }))
      .mockResolvedValueOnce(result({ ...progress, completed_video_sections: { source: ['5:7'] } }))
    const container = document.createElement('div')
    const root = createRoot(container)
    const render = (videoSegments: typeof segments) => root.render(<ContentBlockRenderer block={{
      ...block, video_progress_sources: { default: 'source' }, metadata: { video_segments: videoSegments },
    }} cohortId={2} />)
    const sample = (event: string, position: number, time: number) => {
      clock.mockReturnValue(time)
      emit(event, position)
    }
    const retry = () => Array.from(container.querySelectorAll('button')).find(button => button.textContent === 'Retry saving progress')
    try {
      await act(async () => render(segments))
      await act(async () => {
        emit('play')
        emit('playbackratechange')
        sample('timeupdate', 1, 100)
        sample('timeupdate', 3, 1100)
        emit('seeking')
        sample('seeked', 5, 1200)
        sample('pause', 6, 1700)
      })
      expect(save).toHaveBeenLastCalledWith(block.id, expect.objectContaining({ completed_section_ranges: ['1:3'] }), 2)
      await act(async () => render([segments[0], { ...segments[1], end_seconds: 4 }]))
      expect(vimeo.create).toHaveBeenCalledOnce()
      expect(vimeo.destroy).not.toHaveBeenCalled()
      await act(async () => finishFailedSave({ data: null, error: 'Unavailable', status: 503 }))
      expect(container.textContent).toContain('Recording progress could not be saved.')
      expect(retry()).toBeDefined()
      await act(async () => {
        emit('play')
        sample('timeupdate', 6, 1800)
        sample('pause', 7, 2300)
      })
      expect(save).toHaveBeenLastCalledWith(block.id, expect.objectContaining({ completed_section_ranges: ['1:3', '5:7'] }), 2)
      expect(container.textContent).toContain('A section could not be confirmed.')
      expect(container.textContent).toContain('Your watch time is still syncing.')
      await act(async () => retry()!.click())
      expect(save).toHaveBeenCalledTimes(3)
      await act(async () => { await vi.advanceTimersByTimeAsync(2000) })
      expect(save).toHaveBeenCalledTimes(4)
      expect(save).toHaveBeenLastCalledWith(block.id, expect.objectContaining({ completed_section_ranges: ['5:7'] }), 2)
      expect(container.querySelector('button[aria-label^="Play Core"]')?.getAttribute('aria-label')).toContain('section finished')
      expect(container.textContent).toContain('A section could not be confirmed.')
      expect(retry()).toBeUndefined()
    } finally { act(() => root.unmount()) }
  })

  it('clears the section highlight on Vimeo pause while keeping final credit and pause save without duplicating keys', async () => {
    const clock = vi.spyOn(performance, 'now').mockReturnValue(0)
    const save = vi.spyOn(api, 'updateContentBlockVideoProgress')
      .mockResolvedValueOnce({
        data: { video_progress: { content_block_id: block.id, last_position: 1, total_watched: 0, duration: 60, status: 'in_progress', completed: false, completed_video_sections: {} } },
        error: null,
      } as Awaited<ReturnType<typeof api.updateContentBlockVideoProgress>>)
      .mockResolvedValue({
        data: { video_progress: { content_block_id: block.id, last_position: 3, total_watched: 2, duration: 60, status: 'in_progress', completed: false, completed_video_sections: { source: ['1:3'] } } },
        error: null,
      } as Awaited<ReturnType<typeof api.updateContentBlockVideoProgress>>)
    const container = document.createElement('div')
    const root = createRoot(container)
    try {
      await act(async () => root.render(<ContentBlockRenderer block={{ ...block, video_progress_sources: { default: 'source' } }} cohortId={2} />))
      await act(async () => {
        emit('play')
        clock.mockReturnValue(100)
        emit('timeupdate', 1)
        clock.mockReturnValue(1100)
        emit('timeupdate', 2)
      })
      const editedBtn = container.querySelector('button[aria-label^="Play Edited"]')!
      expect(editedBtn.getAttribute('aria-current')).toBe('true')
      expect(container.textContent).toContain('Playing this section')

      await act(async () => {
        clock.mockReturnValue(2100)
        emit('pause', 3)
      })
      expect(editedBtn.getAttribute('aria-current')).toBeNull()
      expect(container.textContent).not.toContain('Playing this section')
      // One anchor save on first play + one pause save with final credit & range (no duplicate pause save or keys).
      expect(save).toHaveBeenCalledTimes(2)
      expect(save).toHaveBeenLastCalledWith(block.id, {
        last_position_seconds: 3,
        total_watched_seconds: 2,
        duration_seconds: 60,
        video_source: 'source',
        completed_section_ranges: ['1:3'],
      }, 2)

      // A repeated pause event at the same position does not duplicate watched time or saves.
      await act(async () => {
        clock.mockReturnValue(2600)
        emit('pause', 3)
      })
      expect(save).toHaveBeenCalledTimes(2)
      expect(editedBtn.getAttribute('aria-current')).toBeNull()
    } finally { act(() => root.unmount()) }
  })

  it('clears the section highlight on YouTube state-only pause and persists final playhead without duplicating watched time or keys', async () => {
    const clock = vi.spyOn(performance, 'now').mockReturnValue(0)
    const save = vi.spyOn(api, 'updateContentBlockVideoProgress')
      .mockResolvedValueOnce({
        data: { video_progress: { content_block_id: block.id, last_position: 1, total_watched: 0, duration: 60, status: 'in_progress', completed: false, completed_video_sections: {} } },
        error: null,
      } as Awaited<ReturnType<typeof api.updateContentBlockVideoProgress>>)
      .mockResolvedValue({
        data: { video_progress: { content_block_id: block.id, last_position: 6, total_watched: 5, duration: 60, status: 'in_progress', completed: false, completed_video_sections: { source: ['1:3'] } } },
        error: null,
      } as Awaited<ReturnType<typeof api.updateContentBlockVideoProgress>>)
    const container = document.body.appendChild(document.createElement('div'))
    const root = createRoot(container)
    try {
      const youtube = { ...block, video_url: 'https://youtu.be/abcdef12345', video_progress_sources: { default: 'source' } }
      await act(async () => root.render(<ContentBlockRenderer block={youtube} cohortId={2} />))
      const frame = container.querySelector('iframe')!
      const deliver = (data: object) => window.dispatchEvent(new MessageEvent('message', { origin: 'https://www.youtube.com', source: frame.contentWindow, data }))

      await act(async () => {
        clock.mockReturnValue(100)
        deliver({ event: 'infoDelivery', info: { duration: 60, playerState: 1, currentTime: 1 } })
        clock.mockReturnValue(2100)
        deliver({ event: 'infoDelivery', info: { duration: 60, playerState: 1, currentTime: 3 } })
        clock.mockReturnValue(4100)
        deliver({ event: 'infoDelivery', info: { duration: 60, playerState: 1, currentTime: 5 } })
        clock.mockReturnValue(5100)
        deliver({ event: 'infoDelivery', info: { duration: 60, playerState: 1, currentTime: 6 } })
      })
      const coreBtn = container.querySelector('button[aria-label^="Play Core"]')!
      expect(coreBtn.getAttribute('aria-current')).toBe('true')
      expect(container.textContent).toContain('Playing this section')

      // State-only pause message with no currentTime field.
      await act(async () => {
        clock.mockReturnValue(5500)
        deliver({ event: 'onStateChange', id: block.id, info: 2 })
      })
      expect(coreBtn.getAttribute('aria-current')).toBeNull()
      expect(container.textContent).not.toContain('Playing this section')
      expect(save).toHaveBeenCalledTimes(2)
      expect(save).toHaveBeenLastCalledWith(block.id, {
        last_position_seconds: 6,
        total_watched_seconds: 5,
        duration_seconds: 60,
        video_source: 'source',
        completed_section_ranges: ['1:3'],
      }, 2)

      // A trailing paused infoDelivery at the same playhead does not duplicate watched time or saves.
      await act(async () => {
        clock.mockReturnValue(6000)
        deliver({ event: 'infoDelivery', info: { duration: 60, playerState: 2, currentTime: 6 } })
      })
      expect(save).toHaveBeenCalledTimes(2)
      expect(coreBtn.getAttribute('aria-current')).toBeNull()
    } finally {
      act(() => root.unmount())
      container.remove()
    }
  })
})

describe('manual completion feedback', () => {
  it.each(['R', 'A'])('shows grade %s and instructor feedback', (grade) => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ submission_type: 'manual_complete', submissions: [submission({ grade, feedback: 'Explain your decision.' })] })} />)
    expect(html).toContain('Explain your decision.')
    expect(html).toContain(grade === 'R' ? 'Redo requested' : 'A (')
  })
})

it.each([
  ['text_submission', 'then resubmit below'],
  ['manual_complete', 'Read the feedback — your instructor will re-check this'],
  ['prework_github_sync', 'Fix budget_decision.py, then commit and push again'],
])('uses accurate redo copy for %s', (submission_type, copy) => {
  const html = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ block_type: 'exercise', submission_type, submissions: [submission({ grade: 'R', text: null, feedback: 'Unique redo feedback.' })] })} />)
  expect(html).toContain(copy)
  expect(html.split('Unique redo feedback.')).toHaveLength(2)
  if (submission_type === 'manual_complete') {
    expect(html).not.toContain('Your submission')
    expect(html).not.toContain('No inline code text submitted')
    expect(html).not.toContain('Exercise reviewed.')
  }
})

it('links a GitHub redo directly to the issue with instructor feedback', () => {
  const block = checkpoint({
    block_type: 'exercise',
    submission_type: 'prework_github_sync',
    submissions: [submission({ grade: 'R', github_issue_url: 'https://github.com/learner/exercises/issues/42' })],
  })
  const html = renderToStaticMarkup(<ContentBlockRenderer block={block} repositoryName="learner/exercises" />)
  expect(html).toContain('push again to learner/exercises')
  expect(html).toContain('href="https://github.com/learner/exercises/issues/42"')
  expect(html).toContain('Read feedback on GitHub')
})

describe('written text submissions', () => {
  it('uses the two-mode Markdown editor for a Markdown answer and the code editor for code', () => {
    const written = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint({ filename: 'reflection.md' })} cohortId={2} />)
    expect(written).toContain('data-md-editor')
    expect(written).toContain('aria-label="Editor mode"')
    expect(written).not.toContain('data-editor=')
    const code = renderToStaticMarkup(<ContentBlockRenderer block={checkpoint()} cohortId={2} />)
    expect(code).toContain('data-editor="editable"')
    expect(code).not.toContain('data-md-editor')
  })
})

it('promises instructor review and the default response time for waiting work', () => {
  const html = renderToStaticMarkup(<ContentBlockRenderer cohortId={13} isStaff={false} block={{ id: 9001, block_type: 'exercise', position: 0, title: 'Practice', body: null, video_url: null, filename: null, metadata: {}, submission_type: 'text_submission', submissions: [{ id: 1, text: 'My answer', grade: null, feedback: null, graded_at: null, num_submissions: 1, created_at: '2026-11-17' }] }} />)
  expect(html).toContain('Your instructor will review it — usually within 2 days')
})

it('On shows one server-derived success and hides the revision editor behind an action', () => {
  const html = renderToStaticMarkup(<StudentExperienceProvider v2><ContentBlockRenderer block={checkpoint({ learner_state: 'submitted', submissions: [submission()] })} cohortId={2} reviewerName="Audreana" /></StudentExperienceProvider>)
  expect(html.match(/Waiting for review\./g)).toHaveLength(1)
  expect(html).toContain('Audreana will review it')
  expect(html).toContain('View attempt 1')
  expect(html).toContain('Edit and resubmit')
  expect(html).not.toContain('data-editor="editable"')
  expect(html).not.toContain('Revise your answer')
  expect(html).not.toContain('Submitted · waiting')
})
it('On keeps redo feedback and exactly one editor while the prior answer is collapsed', () => {
  const html = renderToStaticMarkup(<StudentExperienceProvider v2><ContentBlockRenderer block={checkpoint({ learner_state: 'redo_requested', submissions: [submission({ grade: 'R', feedback: 'Keep this important feedback.' })] })} cohortId={2} /></StudentExperienceProvider>)
  expect(html.match(/data-editor="editable"/g)).toHaveLength(1)
  expect(html.match(/Keep this important feedback\./g)).toHaveLength(1)
  expect(html).toContain('View attempt 1')
  expect(html).not.toContain('<details open')
})

it.each([true, false])('uses the correct repository form for a redo (v2=%s)', async (v2) => {
  const previousUrl = 'https://git.example.com/learner/old-project'
  const block = checkpoint({
    submission_type: 'repo_url_submission',
    learner_state: 'redo_requested',
    submissions: [submission({ grade: 'R', text: null, repo_url: previousUrl, commit_sha: 'abc1234' })],
  })
  const host = document.createElement('div')
  const root = createRoot(host)
  try {
    await act(async () => root.render(
      <MemoryRouter>
        <StudentExperienceProvider v2={v2}>
          <ContentBlockRenderer block={block} cohortId={2} />
        </StudentExperienceProvider>
      </MemoryRouter>,
    ))
    const field = host.querySelector<HTMLInputElement>('input[placeholder="https://github.com/username/project"]')
    const buttons = [...host.querySelectorAll('button')]
    expect(field?.value).toBe(v2 ? '' : previousUrl)
    expect(field?.closest('.grid')?.classList.contains('md:grid-cols-2')).toBe(!v2)
    expect(host.textContent?.includes('Previous repository:')).toBe(v2)
    expect(buttons.find(button => button.textContent === 'Resubmit links')?.disabled).toBe(v2)
    expect(buttons.find(button => button.textContent === 'Technical details')?.getAttribute('aria-expanded')).toBe(String(!v2))
  } finally {
    await act(async () => root.unmount())
  }
})

it('On flushes a fresh draft on pagehide before the debounce or React unmount', async () => {
  localStorage.clear()
  const host = document.createElement('div'); const root = createRoot(host)
  try {
    await act(async () => root.render(<MemoryRouter><ConfirmProvider><StudentExperienceProvider v2><ContentBlockRenderer block={checkpoint()} cohortId={2} /></StudentExperienceProvider></ConfirmProvider></MemoryRouter>))
    await act(async () => (host.querySelector('[data-editor="editable"]') as HTMLElement).click())
    window.dispatchEvent(new Event('pagehide'))
    expect(localStorage.getItem('csg-learn:submission-draft:v1:me:2:138')).toContain('# edited')
  } finally { await act(async () => root.unmount()); localStorage.clear() }
})

it('renders typed HTML-like written submissions in written mode', () => {
  const html = renderToStaticMarkup(<StudentExperienceProvider v2><ContentBlockRenderer block={checkpoint({ filename: 'answer.md', metadata: { language: 'markdown' }, submissions: [submission({ text: '<p>typed source</p>' })], learner_state: 'submitted' })} cohortId={2} /></StudentExperienceProvider>)
  expect(html).toContain('data-markdown-variant="written"')
  expect(html).toContain('&lt;p&gt;typed source&lt;/p&gt;')
})
it.each([false, true])('reconciles an accepted submission when lesson refresh fails (redo=%s)', async redo => {
  localStorage.clear()
  const accepted = { ...submission({ id: 2, num_submissions: redo ? 2 : 1 }), content_block_id: 138 } as never
  const create = vi.spyOn(api, 'createSubmission').mockResolvedValue({ data: { submission: accepted }, error: null })
  const reload = vi.fn().mockResolvedValue({ error: 'Offline' })
  const host = document.createElement('div'); const root = createRoot(host)
  try {
    await act(async () => root.render(<MemoryRouter><ConfirmProvider><StudentExperienceProvider v2><ContentBlockRenderer block={checkpoint({ learner_state: redo ? 'redo_requested' : 'open', submissions: redo ? [submission({ grade: 'R', feedback: 'Try again' })] : [] })} cohortId={2} onProgressUpdate={reload} /></StudentExperienceProvider></ConfirmProvider></MemoryRouter>))
    await act(async () => (host.querySelector('[data-editor="editable"]') as HTMLElement).click())
    await act(async () => [...host.querySelectorAll('button')].find(button => button.textContent === (redo ? 'Resubmit checkpoint' : 'Submit checkpoint'))!.click())
    expect(create).toHaveBeenCalled()
    expect(reload).toHaveBeenCalled()
    expect(host.textContent).toContain('Waiting for review.')
    expect(host.textContent).not.toContain('Your instructor asked for a redo')
    expect(host.textContent).not.toContain('Revise and resubmit')
  } finally { await act(async () => root.unmount()); create.mockRestore(); localStorage.clear() }
})

it('labels a manual-complete filename as an exercise reference only for On learners', () => {
  const block = { id: 99, block_type: 'exercise', position: 0, title: 'Practice', body: null, video_url: null, filename: 'practice.rb', submission_type: 'manual_complete', metadata: {} }
  const render = (v2: boolean) => renderToStaticMarkup(<StudentExperienceProvider v2={v2}><ContentBlockRenderer block={block} cohortId={2} /></StudentExperienceProvider>)
  expect(render(true)).toContain('Exercise file:')
  expect(render(true).match(/practice\.rb/g)).toHaveLength(1)
  expect(render(true)).not.toContain('Nothing to hand in for this one.')
  expect(render(true)).toContain('Work in your own editor. Nothing to upload here.')
  expect(render(false)).not.toContain('Exercise file:')
  expect(render(false)).toContain('practice.rb')
})

describe('empty manual-complete exercise in v2 lessons (S23-P2-8)', () => {
  const emptyManualBlock = {
    id: 109,
    block_type: 'exercise',
    position: 3,
    title: 'Reflect',
    body: null,
    video_url: null,
    filename: null,
    submission_type: 'manual_complete',
    metadata: {},
  }

  it.each([null, '', '   \n\t  '])('renders a minimal title row without an empty card shell when completionInFooter is true and body is %j', (body) => {
    const html = renderToStaticMarkup(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer block={{ ...emptyManualBlock, body }} cohortId={2} completionInFooter />
      </StudentExperienceProvider>,
    )
    expect(html).toContain('data-minimal-manual-complete=""')
    expect(html).toContain('Exercise')
    expect(html).toContain('Reflect')
    expect(html).toContain('Exercise not complete yet')
    expect(html).not.toContain('app-surface')
    expect(html).not.toContain('p-4 lg:p-6')
  })

  it('shows the completed indicator in the minimal title row once completed', () => {
    const html = renderToStaticMarkup(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer
          block={{ ...emptyManualBlock, progress: { status: 'completed', completed_at: '2026-11-30T00:00:00Z' } }}
          cohortId={2}
          completionInFooter
        />
      </StudentExperienceProvider>,
    )
    expect(html).toContain('data-minimal-manual-complete=""')
    expect(html).toContain('Exercise complete')
  })

  it('keeps the full card shell when body or filename is present or when completionInFooter is false', () => {
    const withBody = renderToStaticMarkup(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer block={{ ...emptyManualBlock, body: 'Write down two takeaways.' }} cohortId={2} completionInFooter />
      </StudentExperienceProvider>,
    )
    const withFile = renderToStaticMarkup(
      <StudentExperienceProvider v2>
        <ContentBlockRenderer block={{ ...emptyManualBlock, filename: 'notes.md' }} cohortId={2} completionInFooter />
      </StudentExperienceProvider>,
    )
    const withoutFooter = renderToStaticMarkup(
      <StudentExperienceProvider v2={false}>
        <ContentBlockRenderer block={emptyManualBlock} cohortId={2} />
      </StudentExperienceProvider>,
    )
    for (const html of [withBody, withFile, withoutFooter]) {
      expect(html).not.toContain('data-minimal-manual-complete=""')
      expect(html).toContain('app-surface')
    }
  })
})

describe('Google Drive and external link recordings (B-P0-1)', () => {
  afterEach(() => vi.restoreAllMocks())

  const driveBlock = checkpoint({
    id: 301,
    block_type: 'recording',
    title: 'Week 2 Class Replay',
    submission_type: null,
    video_url: 'https://drive.google.com/file/d/abc123XYZ/view',
    metadata: {
      video_segments: [
        { label: 'Core walkthrough', start_seconds: 0, end_seconds: 90, required: true },
        { label: 'Optional Q&A', start_seconds: 90, end_seconds: 150, required: false },
      ],
    },
  })

  it('never renders a blank media box and shows Open recording with non-interactive timestamps', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={driveBlock} cohortId={2} />)
    expect(html).not.toContain('bg-media')
    expect(html).toContain('Open recording')
    expect(html).toContain('href="https://drive.google.com/file/d/abc123XYZ/view"')
    expect(html).toContain('Automatic watch progress isn’t tracked for external links')
    expect(html).toContain('Watch progress and section jumping aren’t available for this external link')
    expect(html).toContain('Core walkthrough')
    expect(html).toContain('Start 0:00 · stop 1:30')
    expect(html).not.toContain('Play Core walkthrough')
    expect(html).toContain('Mark complete')
  })

  it('allows manual completion for Drive recordings even when completionInFooter is enabled (v2)', async () => {
    const update = vi.spyOn(api, 'updateProgress').mockResolvedValue({ data: null, error: null })
    const refresh = vi.fn()
    const container = document.createElement('div')
    const root = createRoot(container)
    try {
      await act(async () => root.render(<ContentBlockRenderer block={driveBlock} cohortId={2} completionInFooter onProgressUpdate={refresh} />))
      const completeButton = Array.from(container.querySelectorAll('button')).find((button) => button.textContent?.includes('Mark complete'))
      expect(completeButton).toBeDefined()
      await act(async () => completeButton!.click())
      expect(update).toHaveBeenCalledWith(301, 'completed', 2)
      expect(refresh).toHaveBeenCalledOnce()
    } finally {
      act(() => root.unmount())
    }
  })

  it('shows Open video for external links on video blocks', () => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={{ ...driveBlock, block_type: 'video', metadata: {} }} cohortId={2} />)
    expect(html).not.toContain('bg-media')
    expect(html).toContain('Open video')
  })

  it.each(['javascript:alert(1)', 'not-a-valid-url'])('shows the unavailable fallback for invalid external link %s', (badUrl) => {
    const html = renderToStaticMarkup(<ContentBlockRenderer block={{ ...driveBlock, video_url: badUrl }} cohortId={2} />)
    expect(html).toContain('This recording link is unavailable')
    expect(html).toContain('This link is unavailable. Ask your instructor for an updated link.')
    expect(html).not.toContain('Open recording')
    expect(html).not.toContain('href="#"')
  })
})

describe('hosted recording current-section highlight and resume', () => {
  afterEach(() => vi.restoreAllMocks())

  it('derives current section strictly from playback state across select-then-pause and select-then-scrub-back', async () => {
    const block = checkpoint({
      id: 302,
      block_type: 'recording',
      submission_type: null,
      s3_video_key: 'content_videos/synthetic.mp4',
      video_progress_sources: { default: 'hosted-source' },
      progress: { status: 'in_progress', completed_at: null, video_last_position: 75, video_total_watched: 20, completed_video_sections: { 'hosted-source': ['0:60'] } },
      metadata: {
        video_segments: [
          { label: 'Setup', start_seconds: 0, end_seconds: 60, required: true },
          { label: 'Live coding', start_seconds: 60, end_seconds: 120, required: true },
          { label: 'Optional Q&A', start_seconds: 120, end_seconds: 180, required: false },
        ],
      },
    })
    const container = document.createElement('div')
    const root = createRoot(container)
    const sectionBtn = (label: string) => container.querySelector<HTMLButtonElement>(`button[aria-label^="Play ${label}"]`)!
    try {
      await act(async () => root.render(<ContentBlockRenderer block={block} cohortId={2} />))
      expect(mockedVideoPlayer.lastProps?.initialPosition).toBe(75)
      expect(sectionBtn('Setup').getAttribute('aria-label')).toContain('section finished')
      expect(sectionBtn('Live coding').getAttribute('aria-current')).toBeNull()

      await act(async () => mockedVideoPlayer.lastProps?.onPlaybackStateChange?.({ currentTime: 80, playing: true }))
      expect(sectionBtn('Live coding').getAttribute('aria-current')).toBe('true')
      expect(mockedVideoPlayer.lastProps?.stopAtSeconds).toBeNull()

      await act(async () => mockedVideoPlayer.lastProps?.onPlaybackStateChange?.({ currentTime: 135, playing: true }))
      expect(sectionBtn('Optional Q&A').getAttribute('aria-current')).toBe('true')
      expect(sectionBtn('Live coding').getAttribute('aria-current')).toBeNull()

      // Select B (Live coding) and pause halfway: highlight clears, stopAtSeconds stays independent.
      await act(async () => sectionBtn('Live coding').click())
      expect(mockedVideoPlayer.lastProps?.stopAtSeconds).toBe(120)
      await act(async () => mockedVideoPlayer.lastProps?.onPlaybackStateChange?.({ currentTime: 70, playing: true }))
      expect(sectionBtn('Live coding').getAttribute('aria-current')).toBe('true')
      expect(container.textContent).toContain('Playing this section')

      await act(async () => mockedVideoPlayer.lastProps?.onPlaybackStateChange?.({ currentTime: 90, playing: false }))
      expect(sectionBtn('Live coding').getAttribute('aria-current')).toBeNull()
      expect(container.textContent).not.toContain('Playing this section')
      expect(mockedVideoPlayer.lastProps?.stopAtSeconds).toBe(120)

      // Resume in B, then scrub back into A (Setup): highlight follows the real playhead to A and clears B's stop target.
      await act(async () => mockedVideoPlayer.lastProps?.onPlaybackStateChange?.({ currentTime: 90, playing: true }))
      expect(sectionBtn('Live coding').getAttribute('aria-current')).toBe('true')
      await act(async () => {
        mockedVideoPlayer.lastProps?.onUserSeek?.(20)
        mockedVideoPlayer.lastProps?.onPlaybackStateChange?.({ currentTime: 20, playing: true })
      })
      expect(mockedVideoPlayer.lastProps?.stopAtSeconds).toBeNull()
      expect(sectionBtn('Setup').getAttribute('aria-current')).toBe('true')
      expect(sectionBtn('Live coding').getAttribute('aria-current')).toBeNull()
    } finally {
      act(() => root.unmount())
    }
  })
})
