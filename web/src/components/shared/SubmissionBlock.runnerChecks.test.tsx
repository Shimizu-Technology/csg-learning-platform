// @vitest-environment jsdom
;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true
import { act } from 'react'
import { MemoryRouter } from 'react-router-dom'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { summarizeCodeChecks } from '../../lib/codeChecks'
import { StudentExperienceProvider } from '../../lib/studentExperience'
import { ContentBlockRenderer } from './ContentBlockRenderer'

vi.mock('../../python/pythonFrame', () => ({ PythonFrame: class { constructor() { return new Worker('mock') } } }))
const runCodeChecks = vi.hoisted(() => vi.fn())
vi.mock('../../lib/useMediaQuery', () => ({ useMediaQuery: (query: string) => query === '(pointer: coarse)' || query === '(any-pointer: coarse)' }))
vi.mock('@monaco-editor/react', () => ({ default: () => <div data-monaco="true" /> }))
vi.mock('../../lib/monacoLoader', () => ({ PHONE_CODE_EDITOR_QUERY: '(max-width: 639px)', getMonacoLoadStatus: () => 'ready', ensureMonacoLoaded: vi.fn() }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { id: 3 }, enrollments: [] }) }))
vi.mock('../student/SubmissionDraftGuard', () => ({ SubmissionDraftGuard: () => null }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn(), error: vi.fn() }) }))
vi.mock('../../lib/codeChecks', async (importOriginal) => ({
  ...(await importOriginal<typeof import('../../lib/codeChecks')>()),
  runCodeChecks,
}))

const CHECKS = [{ id: 'c1', name: 'Adds', code: 'assertEqual(3, add(1, 2))' }]
const STARTER = 'function add(a, b) {\n}'
const block = {
  id: 8, position: 0, block_type: 'exercise', title: 'Add', body: null, video_url: null, filename: 'add.js', submission_type: 'text_submission', metadata: {},
  submission_config: { runner: { enabled: true, language: 'javascript', starter_code: STARTER, checks: CHECKS } },
}

let container: HTMLDivElement
let root: Root
beforeEach(() => {
  runCodeChecks.mockReset()
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
})
afterEach(() => {
  act(() => root.unmount())
  vi.unstubAllGlobals()
  container.remove()
  localStorage.clear()
})

const editor = () => container.querySelector('textarea[aria-label="Your code"]') as HTMLTextAreaElement
const button = (label: string) => [...container.querySelectorAll('button')].find((element) => element.textContent?.trim() === label)
function type(value: string) {
  Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(editor(), value)
  editor().dispatchEvent(new Event('input', { bubbles: true }))
}

it('starts from the starter code, can reset it, and runs the checks against the current code', async () => {
  await act(async () => root.render(<StudentExperienceProvider v2><ContentBlockRenderer block={block} cohortId={1} /></StudentExperienceProvider>))
  expect(editor().value).toBe(STARTER)
  expect(button('Reset starter code')).toBeUndefined()

  const solution = 'function add(a, b) {\n  return a + b\n}'
  await act(async () => type(solution))
  expect(container.querySelector('[data-testid^="code-"], [data-testid^="submission-"]')).toBeNull()
  expect(button('Reset starter code')).toBeTruthy()

  runCodeChecks.mockResolvedValue(summarizeCodeChecks([{ id: 'c1', name: 'Adds', passed: true, timedOut: false, error: null, stdout: '', durationMs: 2 }]))
  await act(async () => button('Run checks')!.click())
  expect(runCodeChecks).toHaveBeenCalledWith(expect.objectContaining({ language: 'javascript', code: solution, checks: CHECKS }))
  expect(container.textContent).toContain('1 of 1 check passed')
  expect(container.querySelector('[data-check-result="passed"]')).toBeTruthy()
  expect(container.querySelector('[data-check-status], [data-check-id]')).toBeNull()

  await act(async () => button('Reset starter code')!.click())
  expect(editor().value).toBe(STARTER)
  expect(container.textContent).toContain('Your code changed since these checks ran.')
})

it('starts from the latest submission, not the starter code, once the student has submitted', async () => {
  const submitted = { ...block, submissions: [{ id: 1, text: 'function add(a, b) { return a + b }', grade: null, feedback: null, num_submissions: 1, created_at: '2026-11-26T00:00:00Z', updated_at: '2026-11-26T00:00:00Z' }] }
  await act(async () => root.render(<StudentExperienceProvider v2={false}><ContentBlockRenderer block={submitted as never} cohortId={1} /></StudentExperienceProvider>))
  expect(editor().value).toBe('function add(a, b) { return a + b }')
  expect(button('Reset starter code')).toBeUndefined()
})

it('keeps the Python editor mounted in full size and groups secondary actions in More', async () => {
  const exercise = { ...block, filename: '', submission_config: { runner: { enabled: true, language: 'python', starter_code: 'print(1)' } } }
  await act(async () => root.render(
    <MemoryRouter><StudentExperienceProvider v2><ContentBlockRenderer block={exercise} cohortId={1} /></StudentExperienceProvider></MemoryRouter>,
  ))
  const find = (id: string) => container.querySelector<HTMLElement>(`[data-testid="${id}"]`)
  expect(find('code-workspace')?.dataset.blockId).toBe('8')
  expect(find('code-workspace-status')?.dataset.runState).toBe('idle')
  expect(find('code-workspace-status')?.hasAttribute('role')).toBe(false)
  const monaco = find('code-workspace-editor')?.querySelector('[data-monaco]')
  expect(monaco).toBeTruthy()
  expect(find('code-workspace-filename')?.textContent).toBe('main.py')
  expect(find('code-workspace-run-checks')).toBeNull()
  expect(find('code-workspace-status')?.textContent).toBe('Ready')
  let start!: () => void
  vi.stubGlobal('Worker', class {
    onmessage?: (event: { data: { id: string; type: string } }) => void
    postMessage({ id }: { id: string }) {
      start = () => this.onmessage?.({ data: { id, type: 'started' } })
    }
    terminate = vi.fn()
  })
  await act(async () => find('code-workspace-run')!.click())
  expect(find('code-workspace-status')?.dataset.runState).toBe('loading')
  expect(find('code-workspace-status')?.getAttribute('role')).toBe('status')
  await act(async () => start())
  expect(find('code-workspace-status')?.dataset.runState).toBe('running')
  expect(find('code-workspace-run')).toBeNull()
  await act(async () => find('code-workspace-stop')!.click())
  expect(find('code-workspace-status')?.dataset.runState).toBe('stopped')
  expect(find('code-workspace-run')).toBeTruthy()
  await act(async () => find('code-workspace-fullsize')!.click())
  expect(container.querySelector('[role="dialog"]')).toBeTruthy()
  await act(async () => find('code-workspace-more')!.click())
  expect(container.querySelector('[role="menu"]')?.getAttribute('role')).toBe('menu')
  expect(find('code-workspace-reset')?.hasAttribute('disabled')).toBe(true)
  expect(container.querySelector('a[role="menuitem"]')?.getAttribute('target')).toBe('_blank')
  const escape = () => find('code-workspace-editor')!.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
  await act(async () => { escape() })
  expect(container.querySelector('[role="menu"]')).toBeNull()
  expect(container.querySelector('[role="dialog"]')).toBeTruthy()
  await act(async () => { escape() })
  expect(container.querySelector('[role="dialog"]')).toBeNull()
  expect(find('code-workspace-editor')?.querySelector('[data-monaco]')).toBe(monaco)
  expect(document.activeElement).toBe(find('code-workspace-fullsize'))
})

it('reports Python recording states separately for a broken check, a failed assertion and a skipped check', async () => {
  const states = ['passed', 'failed', 'not-run', 'error']
  const checks = states.map(id => ({ id, name: id, code: 'assert True' }))
  const exercise = { ...block, filename: 'hello.py', submission_config: { runner: { enabled: true, language: 'python', starter_code: 'print(1)', checks } } }
  await act(async () => root.render(<StudentExperienceProvider v2><ContentBlockRenderer block={exercise} cohortId={1} /></StudentExperienceProvider>))
  const workspace = container.querySelector('[data-testid="code-workspace"][data-block-id="8"]')!
  const control = (id: string) => workspace.querySelector<HTMLElement>(`[data-testid="${id}"]`)
  for (const id of ['code-workspace-editor', 'code-workspace-filename', 'code-workspace-run', 'code-workspace-run-checks', 'code-workspace-output', 'code-workspace-status', 'code-workspace-submit']) expect(control(id)).toBeTruthy()
  expect(control('code-workspace-filename')?.textContent).toBe('hello.py')
  runCodeChecks.mockResolvedValue(summarizeCodeChecks(checks.map(({ id, name }) => ({
    id, name, passed: id === 'passed', skipped: id === 'not-run', checkError: id === 'error',
    timedOut: false, error: null, stdout: '1\n', durationMs: 2,
  }))))
  await act(async () => control('code-workspace-run-checks')!.click())
  expect(control('code-workspace-status')?.dataset.runState).toBe('success')
  expect(workspace.querySelector('[data-code-checks] > p')?.textContent).toBe('1 of 4 checks passed · 1 not run')
  expect(control('code-workspace-status')?.textContent).toContain('1 of 4 checks passed · 1 not run')
  for (const state of states) {
    expect(workspace.querySelector(`[data-testid="code-workspace-check"][data-check-id="${state}"][data-check-status="${state}"]`)).toBeTruthy()
  }
})

it('shows a spinner during Python checks and wraps stderr around the aligned frame and caret', async () => {
  const checks = [{ id: 'clean', name: 'Runs', code: 'assert error is None' }]
  const exercise = { ...block, filename: 'hello.py', submission_config: { runner: { enabled: true, language: 'python', starter_code: 'print(totl)', checks } } }
  await act(async () => root.render(<StudentExperienceProvider v2><ContentBlockRenderer block={exercise} cohortId={1} /></StudentExperienceProvider>))
  const frame = '  File "hello.py", line 1, in <module>\n    print(totl)\n          ^^^^\n'
  const message = "NameError: name 'totl' is not defined. Did you mean: 'total'?"
  const traceback = 'A warning on stderr\nTraceback (most recent call last):\n' + frame + message
  const result = summarizeCodeChecks([{
    ...checks[0], passed: false, skipped: false, timedOut: false, error: null, stdout: '', durationMs: 2, traceback,
  }])
  let finish!: () => void
  runCodeChecks.mockImplementation(() => new Promise(resolve => { finish = () => resolve(result) }))
  const output = container.querySelector('[data-testid="code-workspace-output"]')!
  await act(async () => button('Run checks')!.click())
  expect(output.querySelector('.animate-spin')).toBeTruthy()
  await act(async () => finish())
  expect(output.textContent).toBe(traceback)
  const [warning, source, exception] = output.querySelectorAll('pre')
  expect(warning.classList.contains('whitespace-pre-wrap')).toBe(true)
  expect(source.textContent).toBe(frame)
  expect(source.classList.contains('whitespace-pre')).toBe(true)
  expect(source.classList.contains('overflow-x-auto')).toBe(true)
  expect(exception.textContent).toBe(message)
  expect(exception.classList.contains('whitespace-pre-wrap')).toBe(true)
})
