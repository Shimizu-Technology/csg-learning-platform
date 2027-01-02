// @vitest-environment jsdom
;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { StudentExperienceProvider } from '../../lib/studentExperience'
import { ContentBlockRenderer } from './ContentBlockRenderer'

vi.mock('../../python/pythonFrame', () => ({ PythonFrame: class { constructor() { return new Worker('mock') } } }))
vi.mock('@monaco-editor/react', () => ({
  default: ({ defaultValue, onChange }: { defaultValue?: string; onChange?: (next: string) => void }) => (
    <textarea
      data-monaco="true"
      aria-label="Mock Python editor"
      defaultValue={defaultValue ?? ''}
      onChange={(event) => onChange?.(event.target.value)}
    />
  ),
}))
vi.mock('../../lib/monacoLoader', () => ({
  PHONE_CODE_EDITOR_QUERY: '(max-width: 639px)',
  getMonacoLoadStatus: () => 'ready',
  ensureMonacoLoaded: vi.fn(),
}))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 3 }, enrollments: [] }) }))
vi.mock('../student/SubmissionDraftGuard', () => ({ SubmissionDraftGuard: () => null }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn(), error: vi.fn() }) }))

const STARTER = 'total = 3 + 4\nprint(total)'

function makePythonBlock(overrides: Record<string, unknown> = {}) {
  return {
    id: 42,
    position: 0,
    block_type: 'exercise',
    title: 'Practice 1',
    body: null,
    video_url: null,
    filename: 'practice1.py',
    submission_type: 'text_submission',
    metadata: {},
    submission_config: {
      runner: {
        enabled: true,
        language: 'python',
        starter_code: STARTER,
      },
    },
    ...overrides,
  }
}

let container: HTMLDivElement
let root: Root

beforeEach(() => {
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
})

afterEach(() => {
  act(() => root.unmount())
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  container.remove()
  localStorage.clear()
})

function readBlobBytes(blob: Blob): Promise<Uint8Array> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(new Uint8Array(reader.result as ArrayBuffer))
    reader.onerror = () => reject(reader.error)
    reader.readAsArrayBuffer(blob)
  })
}

function stubSuccessfulDownload() {
  const captured: Array<{ blob: Blob; filename: string }> = []
  let latestBlob: Blob | null = null
  vi.spyOn(URL, 'createObjectURL').mockImplementation((blob: Blob | MediaSource) => {
    latestBlob = blob as Blob
    return `blob:test-${captured.length + 1}`
  })
  vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {})
  vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
    if (latestBlob) captured.push({ blob: latestBlob, filename: this.download })
  })
  return captured
}

describe('Python editor More → Download', () => {
  it('places Download last in More, preserves existing item order and testids, and saves unsaved code bytes', async () => {
    const captured = stubSuccessfulDownload()
    await act(async () => root.render(
      <MemoryRouter>
        <StudentExperienceProvider v2>
          <ContentBlockRenderer block={makePythonBlock()} cohortId={1} />
        </StudentExperienceProvider>
      </MemoryRouter>,
    ))

    const editor = container.querySelector<HTMLTextAreaElement>('textarea[data-monaco="true"]')!
    const unsaved = 'total = 10 + 5\nprint("Håfa Adai:", total)\n'
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(editor, unsaved)
      editor.dispatchEvent(new Event('input', { bubbles: true }))
    })
    window.dispatchEvent(new Event('pagehide'))

    const more = container.querySelector<HTMLButtonElement>('[data-testid="code-workspace-more"]')!
    await act(async () => more.click())

    const items = Array.from(container.querySelectorAll<HTMLElement>('[role="menuitem"]'))
    expect(items.map((item) => item.textContent?.trim())).toEqual([
      'Reset starter code',
      'Use Tab to move focus',
      'Open in Hafa Code',
      'Download practice1.py',
    ])
    expect(items[0].dataset.testid).toBe('code-workspace-reset')
    expect(items[items.length - 1].dataset.testid).toBe('code-workspace-download')

    await act(async () => items[items.length - 1].click())

    expect(captured).toHaveLength(1)
    expect(captured[0].filename).toBe('practice1.py')
    const bytes = await readBlobBytes(captured[0].blob)
    expect(Array.from(bytes)).toEqual(Array.from(new TextEncoder().encode(unsaved)))

    // Unsaved editor code and persisted draft remain untouched.
    expect(editor.value).toBe(unsaved)
    const draft = JSON.parse(localStorage.getItem('csg-learn:submission-draft:v1:3:1:42') || '{}')
    expect(draft.text).toBe(unsaved)
  })

  it('defaults the More label and saved filename to main.py when the block has no filename', async () => {
    const captured = stubSuccessfulDownload()
    await act(async () => root.render(
      <MemoryRouter>
        <StudentExperienceProvider v2>
          <ContentBlockRenderer block={makePythonBlock({ filename: '' })} cohortId={1} />
        </StudentExperienceProvider>
      </MemoryRouter>,
    ))

    await act(async () => container.querySelector<HTMLButtonElement>('[data-testid="code-workspace-more"]')!.click())
    const downloadItem = container.querySelector<HTMLButtonElement>('[data-testid="code-workspace-download"]')!
    expect(downloadItem.textContent?.trim()).toBe('Download main.py')
    await act(async () => downloadItem.click())
    expect(captured[0].filename).toBe('main.py')
  })

  it('shows a retry alert on failure, leaves unsaved code unchanged, and succeeds on retry', async () => {
    let attempts = 0
    const captured: Array<{ blob: Blob; filename: string }> = []
    let latestBlob: Blob | null = null
    vi.spyOn(URL, 'createObjectURL').mockImplementation((blob: Blob | MediaSource) => {
      attempts += 1
      if (attempts === 1) throw new Error('download blocked')
      latestBlob = blob as Blob
      return 'blob:retry-ok'
    })
    vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {})
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
      if (latestBlob) captured.push({ blob: latestBlob, filename: this.download })
    })

    await act(async () => root.render(
      <MemoryRouter>
        <StudentExperienceProvider v2>
          <ContentBlockRenderer block={makePythonBlock()} cohortId={1} />
        </StudentExperienceProvider>
      </MemoryRouter>,
    ))

    const editor = container.querySelector<HTMLTextAreaElement>('textarea[data-monaco="true"]')!
    const unsaved = 'answer = 42\nprint(answer)'
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(editor, unsaved)
      editor.dispatchEvent(new Event('input', { bubbles: true }))
    })

    await act(async () => container.querySelector<HTMLButtonElement>('[data-testid="code-workspace-more"]')!.click())
    await act(async () => container.querySelector<HTMLButtonElement>('[data-testid="code-workspace-download"]')!.click())

    const alert = container.querySelector('[role="alert"]')
    expect(alert?.textContent).toContain("Couldn't download practice1.py.")
    expect(editor.value).toBe(unsaved)
    expect(captured).toHaveLength(0)

    const retry = Array.from(alert!.querySelectorAll('button')).find((btn) => btn.textContent?.includes('Retry'))!
    await act(async () => retry.click())

    expect(container.querySelector('[role="alert"]')).toBeNull()
    expect(captured).toHaveLength(1)
    expect(captured[0].filename).toBe('practice1.py')
    const retryBytes = await readBlobBytes(captured[0].blob)
    expect(Array.from(retryBytes)).toEqual(Array.from(new TextEncoder().encode(unsaved)))
    expect(editor.value).toBe(unsaved)
  })
})

describe('Passed Python work Download link', () => {
  const submittedCode = '\ntotal = 2 + 5\nprint(total)\n'
  const passedSubmission = {
    id: 99,
    text: submittedCode,
    notes: 'Checked by hand.',
    grade: 'P',
    feedback: 'Nice work!',
    graded_at: '2027-01-02T00:00:00Z',
    num_submissions: 1,
    created_at: '2027-01-02T00:00:00Z',
    updated_at: '2027-01-02T00:00:00Z',
  }

  it.each([true, false])('shows Download beside passed submitted code with no editor (v2=%s) and saves exact bytes', async (v2) => {
    const captured = stubSuccessfulDownload()
    await act(async () => root.render(
      <MemoryRouter>
        <StudentExperienceProvider v2={v2}>
          <ContentBlockRenderer
            block={makePythonBlock({ learner_state: 'complete', submissions: [passedSubmission] })}
            cohortId={1}
          />
        </StudentExperienceProvider>
      </MemoryRouter>,
    ))

    expect(container.querySelector('[data-testid="code-workspace-editor"]')).toBeNull()
    expect(container.querySelector('[data-testid="code-workspace-download"]')).toBeNull()

    const downloadButton = container.querySelector<HTMLButtonElement>('button[aria-label="Download practice1.py"]')!
    expect(downloadButton).toBeTruthy()
    expect(downloadButton.textContent?.trim()).toBe('Download')

    await act(async () => downloadButton.click())

    expect(captured).toHaveLength(1)
    expect(captured[0].filename).toBe('practice1.py')
    const bytes = await readBlobBytes(captured[0].blob)
    expect(Array.from(bytes)).toEqual(Array.from(new TextEncoder().encode(submittedCode)))
  })

  it('shows a retry alert on passed-work download failure, keeps submitted code unchanged, and succeeds on retry', async () => {
    let attempts = 0
    const captured: Array<{ blob: Blob; filename: string }> = []
    let latestBlob: Blob | null = null
    vi.spyOn(URL, 'createObjectURL').mockImplementation((blob: Blob | MediaSource) => {
      attempts += 1
      if (attempts === 1) throw new Error('blocked')
      latestBlob = blob as Blob
      return 'blob:passed-retry'
    })
    vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {})
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
      if (latestBlob) captured.push({ blob: latestBlob, filename: this.download })
    })

    await act(async () => root.render(
      <MemoryRouter>
        <StudentExperienceProvider v2>
          <ContentBlockRenderer
            block={makePythonBlock({ learner_state: 'complete', submissions: [passedSubmission] })}
            cohortId={1}
          />
        </StudentExperienceProvider>
      </MemoryRouter>,
    ))

    const downloadButton = container.querySelector<HTMLButtonElement>('button[aria-label="Download practice1.py"]')!
    await act(async () => downloadButton.click())

    const alert = container.querySelector('[role="alert"]')
    expect(alert?.textContent).toContain("Couldn't download practice1.py.")
    expect(container.querySelector('.code-block pre code')?.textContent).toContain('total = 2 + 5')

    const retry = Array.from(alert!.querySelectorAll('button')).find((btn) => btn.textContent?.includes('Retry'))!
    await act(async () => retry.click())

    expect(container.querySelector('[role="alert"]')).toBeNull()
    expect(captured).toHaveLength(1)
    expect(captured[0].filename).toBe('practice1.py')
    const passedBytes = await readBlobBytes(captured[0].blob)
    expect(Array.from(passedBytes)).toEqual(Array.from(new TextEncoder().encode(submittedCode)))
  })

  it('does not add the passed-work Download link to ungraded Python submissions or passed Ruby submissions', async () => {
    await act(async () => root.render(
      <MemoryRouter>
        <StudentExperienceProvider v2>
          <ContentBlockRenderer
            block={makePythonBlock({
              learner_state: 'submitted',
              submissions: [{ ...passedSubmission, grade: null, feedback: null, graded_at: null }],
            })}
            cohortId={1}
          />
        </StudentExperienceProvider>
      </MemoryRouter>,
    ))
    expect(container.querySelector('button[aria-label^="Download "]')).toBeNull()

    await act(async () => root.render(
      <MemoryRouter>
        <StudentExperienceProvider v2>
          <ContentBlockRenderer
            block={makePythonBlock({
              filename: 'solution.rb',
              learner_state: 'complete',
              submission_config: { runner: { enabled: true, language: 'ruby', starter_code: 'puts 1' } },
              submissions: [{ ...passedSubmission, text: 'puts 7' }],
            })}
            cohortId={1}
          />
        </StudentExperienceProvider>
      </MemoryRouter>,
    ))
    expect(container.querySelector('button[aria-label^="Download "]')).toBeNull()
  })
})
