// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { LessonExperience } from './LessonExperience'
import { StudyHelperPanel } from './StudyHelperPanel'
import { HELPER_RELEASE_MS, PHONE_LAYOUT_QUERY } from '../../lib/useHelperEngagement'
import { REVEAL_DELAY_MS, REVEAL_GAP_PX } from '../../lib/revealAboveKeyboard'
import type { LessonDetail } from '../../types/api'

const mocks = vi.hoisted(() => ({ updateProgress: vi.fn(), getPanel: vi.fn(), send: vi.fn() }))
vi.mock('../../lib/api', () => ({ api: { updateProgress: mocks.updateProgress, getStudyHelperPanel: mocks.getPanel, sendStudyHelperMessage: mocks.send } }))
vi.mock('./PersonActions', () => ({ PersonActions: () => null }))
vi.mock('./ContextualHelp', () => ({ ContextualHelp: () => <button>Ask for help</button> }))
vi.mock('../shared/LearningObjectivesPanel', () => ({ LearningObjectivesPanel: () => null }))

const lesson = {
  id: 2,
  title: 'Loops',
  cohort_id: 1,
  module_id: 10,
  content_blocks: [],
  learning_navigation: {
    number: 3,
    total: 26,
    next: { id: 9, title: 'Functions', module_id: 10 },
    previous: { id: 1, title: 'Reading', module_id: 10 },
    next_module: false,
    course_complete: false,
    counts: { completed_lessons: 3, total_lessons: 26 },
    manual_block_ids: [],
  },
  outline: { mode: 'program', modules: [] },
} as unknown as LessonDetail
const disclosure = { version: '2026-12-07', text: 'Notice.', reminder: 'AI helper: hints, not answers.', acknowledged: true }

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>
const originalMatchMedia = window.matchMedia

function setLayout(phone: boolean) {
  window.matchMedia = ((query: string) => ({
    matches: phone && query === PHONE_LAYOUT_QUERY,
    media: query,
    addEventListener() {},
    removeEventListener() {},
  })) as unknown as typeof window.matchMedia
}

beforeEach(async () => {
  mocks.getPanel.mockResolvedValue({
    data: {
      available: true,
      disclosure,
      message_max: 1500,
      thread: null,
      earlier_threads: [],
      limits: {
        state: 'open',
        daily_limit: 30,
        remaining_today: 20,
        resets_at: '2026-12-11T00:00:00+10:00',
        resumes_on: null,
        support: { mode: 'available', instructor_first_name: 'Leon', ended_on: null, route: 'help_request' },
      },
      ask_leon: { exercise_label: 'Loops', open_help_request_id: null },
    },
    error: null,
    status: 200,
  })
  Element.prototype.scrollIntoView = vi.fn()
  window.scrollBy = vi.fn() as unknown as typeof window.scrollBy
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
  vi.useRealTimers()
  window.matchMedia = originalMatchMedia
})

async function render(phone = true) {
  setLayout(phone)
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
  await act(async () =>
    root.render(
      <MemoryRouter initialEntries={['/lessons/2?cohort_id=1']}>
        <LessonExperience lesson={lesson} readOnly={false} savedData={false} error={null} reload={vi.fn()} helpRequests={[]} helpRequestsLoading={false} setHelpRequests={() => {}} refreshHelp={async () => {}}>
          <section><StudyHelperPanel blockId={7} cohortId={1} helpAt="top" onUnavailable={vi.fn()} /></section>
        </LessonExperience>
      </MemoryRouter>,
    ),
  )
  vi.useFakeTimers()
}

const article = () => host.querySelector<HTMLElement>('[data-testid="lesson-experience"]')!
const bar = () => host.querySelector<HTMLElement>('nav[aria-label="Lesson navigation"]')!
const box = () => host.querySelector<HTMLTextAreaElement>('#hint-helper-message-7')!
const send = () => host.querySelector<HTMLButtonElement>('form[data-study-helper-form] button[type="submit"]')!
const buttonNamed = (name: string) => [...host.querySelectorAll('button')].find((node) => node.textContent === name)
const hidden = () => {
  const engaged = article().hasAttribute('data-helper-engaged')
  expect(bar().style.opacity === '0').toBe(engaged)
  expect(bar().style.pointerEvents === 'none').toBe(engaged)
  return engaged
}
const pointer = (type: string, target: EventTarget) => act(() => { target.dispatchEvent(new Event(type, { bubbles: true, cancelable: true })) })
const wait = (ms: number) => act(() => { vi.advanceTimersByTime(ms) })

// Role and name as the accessibility tree reports them: nothing on the way up
// may be aria-hidden, inert, display:none or visibility:hidden.
function inAccessibilityTree(element: Element) {
  for (let node: Element | null = element; node; node = node.parentElement) {
    const style = getComputedStyle(node)
    if (node.getAttribute('aria-hidden') === 'true' || node.hasAttribute('inert') || node.hasAttribute('hidden')) return false
    if (style.display === 'none' || style.visibility === 'hidden') return false
  }
  return true
}
function expectBarReachable() {
  const nav = bar()
  expect(nav.tagName).toBe('NAV')
  expect(inAccessibilityTree(nav)).toBe(true)
  const controls = [...nav.querySelectorAll<HTMLElement>('a[href], button')]
  expect(controls.map((control) => control.textContent)).toEqual([expect.stringContaining('Previous:'), expect.stringContaining('Next:')])
  for (const control of controls) {
    expect(control.tabIndex).toBeGreaterThanOrEqual(0)
    expect(control.hasAttribute('disabled')).toBe(false)
    expect(inAccessibilityTree(control)).toBe(true)
  }
}

it('steps the bar aside while a helper field has focus and brings it back 300ms after focus leaves', async () => {
  await render()
  expect(hidden()).toBe(false)
  act(() => box().focus())
  expect(hidden()).toBe(true)
  expectBarReachable()
  act(() => box().blur())
  await wait(HELPER_RELEASE_MS - 1)
  expect(hidden()).toBe(true)
  await wait(1)
  expect(hidden()).toBe(false)
})

it('stays aside while moving between the message box and the code box', async () => {
  await render()
  act(() => box().focus())
  act(() => buttonNamed('Add code or an error')!.click())
  const code = host.querySelector<HTMLTextAreaElement>('#hint-helper-code-7')!
  expect(document.activeElement).toBe(code)
  await wait(HELPER_RELEASE_MS * 3)
  expect(hidden()).toBe(true)
})

it('keeps the bar aside while a press on Send is held, then for 300ms after the finger lifts', async () => {
  await render()
  act(() => box().focus())
  // Mobile Safari: the press blurs the box and does not focus the button.
  pointer('pointerdown', send())
  act(() => box().blur())
  await wait(HELPER_RELEASE_MS * 4)
  expect(hidden()).toBe(true)
  pointer('pointerup', send())
  await wait(HELPER_RELEASE_MS - 1)
  expect(hidden()).toBe(true)
  await wait(1)
  expect(hidden()).toBe(false)
})

it('counts a press anywhere in the helper form, and a cancelled press releases too', async () => {
  await render()
  pointer('pointerdown', host.querySelector('form[data-study-helper-form] label')!)
  expect(hidden()).toBe(true)
  pointer('pointercancel', document.body)
  await wait(HELPER_RELEASE_MS)
  expect(hidden()).toBe(false)
})

it('shows the bar at once when focus moves into it, and keyboard focus on Send alone does not hide it', async () => {
  await render()
  act(() => box().focus())
  expect(hidden()).toBe(true)
  const next = [...bar().querySelectorAll<HTMLAnchorElement>('a')].find((link) => link.textContent?.includes('Next:'))!
  act(() => next.focus())
  expect(document.activeElement).toBe(next)
  expect(hidden()).toBe(false)
  // Shift+Tab back to Send: a button with focus is not writing.
  act(() => send().focus())
  await wait(HELPER_RELEASE_MS)
  expect(hidden()).toBe(false)
  expectBarReachable()
})

it('releases when focus is lost without a focusout, as when a sending field is disabled', async () => {
  await render()
  act(() => box().focus())
  expect(hidden()).toBe(true)
  // Simulate silent focus loss: activeElement moves on, no events fire.
  const elsewhere = document.createElement('button')
  document.body.append(elsewhere)
  const listeners = vi.spyOn(document, 'activeElement', 'get').mockReturnValue(elsewhere)
  try {
    await wait(1000 + HELPER_RELEASE_MS)
    expect(hidden()).toBe(false)
  } finally {
    listeners.mockRestore()
    elsewhere.remove()
  }
})

it('never sets anything on a desktop layout', async () => {
  await render(false)
  act(() => box().focus())
  pointer('pointerdown', send())
  await wait(HELPER_RELEASE_MS * 4)
  expect(article().hasAttribute('data-helper-engaged')).toBe(false)
  expect(bar().getAttribute('style')).toBeNull()
  pointer('pointerup', send())
  expectBarReachable()
})

it('stops listening and clears its timers on unmount', async () => {
  await render()
  act(() => box().focus())
  await wait(HELPER_RELEASE_MS) // the panel's own keep-in-view timer
  expect(vi.getTimerCount()).toBe(1)
  await act(async () => root.unmount())
  expect(vi.getTimerCount()).toBe(0)
  root = createRoot(host)
})

it('scrolls a worrying reply clear of the lesson bar while the bar is stepped aside, before it returns 300ms later', async () => {
  await render()
  const originalViewport = window.visualViewport
  const scrollBy = vi.fn()
  window.scrollBy = scrollBy as unknown as typeof window.scrollBy
  Object.defineProperty(window, 'visualViewport', {
    configurable: true,
    value: { offsetTop: 0, height: 844, addEventListener: vi.fn(), removeEventListener: vi.fn() },
  })
  bar().style.position = 'sticky'
  vi.spyOn(bar(), 'getBoundingClientRect').mockReturnValue({ top: 706, bottom: 768, height: 62 } as DOMRect)
  const rectSpy = vi.spyOn(HTMLLIElement.prototype, 'getBoundingClientRect').mockReturnValue({ top: 536, bottom: 698, height: 162 } as DOMRect)
  const labelSpy = vi.spyOn(HTMLLabelElement.prototype, 'getBoundingClientRect').mockReturnValue({ top: 713, bottom: 732, height: 19 } as DOMRect)
  const boxSpy = vi.spyOn(HTMLTextAreaElement.prototype, 'getBoundingClientRect').mockReturnValue({ top: 742, bottom: 836, height: 94 } as DOMRect)
  const actionsSpy = vi.spyOn(HTMLDivElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLDivElement) {
    if (this.hasAttribute('data-study-helper-actions')) return { top: 868, bottom: 912, height: 44 } as DOMRect
    return { top: 0, bottom: 0, height: 0 } as DOMRect
  })
  try {
    // Focus composer -> #779 steps the bar aside.
    act(() => box().focus())
    expect(hidden()).toBe(true)
    const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!
    await act(async () => {
      setter.call(box(), 'I want to hurt myself today')
      box().dispatchEvent(new Event('input', { bubbles: true }))
    })

    // Press Send -> blur starts 300ms release, worrying reply arrives immediately while bar is still opacity: 0.
    pointer('pointerdown', send())
    act(() => box().blur())
    pointer('pointerup', send())
    expect(hidden()).toBe(true)
    const worrying = { id: 2, role: 'assistant' as const, kind: 'worrying_fixed', created_at: '2026-12-09T00:00:01Z', body: 'Fixed crisis line text.', expired: false, redacted: [] }
    const student = { id: 1, role: 'student' as const, kind: 'student', created_at: '2026-12-09T00:00:00Z', body: 'I want to hurt myself today', expired: false, redacted: [] }
    mocks.send.mockResolvedValueOnce({ data: { turn: { client_request_id: 'w1', status: 'worrying' }, screen_found: [], thread: { id: 1, messages: [student, worrying] }, fixed_text: worrying.body }, error: null, status: 200 })
    await act(async () => {
      host.querySelector('form[data-study-helper-form]')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    })

    // Reply and composer (action row / Send included) scrolled clear of bar.top (706) with 8px gap even though bar is still at opacity: 0.
    expect(scrollBy).toHaveBeenCalledWith({ top: 912 - (706 - 8), behavior: 'smooth' })
    expect(hidden()).toBe(true)

    // 300ms later the bar returns as #779 expects.
    await wait(HELPER_RELEASE_MS)
    expect(hidden()).toBe(false)
  } finally {
    rectSpy.mockRestore()
    labelSpy.mockRestore()
    boxSpy.mockRestore()
    actionsSpy.mockRestore()
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: originalViewport })
  }
})

it('steps the bar aside while the Ask Leon field has focus, keeps Cancel and Send above the keyboard, and returns 300ms after blur', async () => {
  await render()
  const originalViewport = window.visualViewport
  const scrollBy = vi.fn()
  window.scrollBy = scrollBy as unknown as typeof window.scrollBy
  Object.defineProperty(window, 'visualViewport', {
    configurable: true,
    value: { offsetTop: 0, height: 508, addEventListener: vi.fn(), removeEventListener: vi.fn() },
  })
  const divSpy = vi.spyOn(HTMLDivElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLDivElement) {
    if (this.hasAttribute('data-study-helper-field') && this.closest('[data-study-helper-ask-leon]')) {
      return { top: 380, bottom: 520, height: 140 } as DOMRect
    }
    return { top: 0, bottom: 0, height: 0 } as DOMRect
  })
  const buttonSpy = vi.spyOn(HTMLButtonElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLButtonElement) {
    if (this.type === 'submit' && this.closest('[data-study-helper-ask-leon]')) {
      return { top: 532, bottom: 576, height: 44 } as DOMRect
    }
    return { top: 0, bottom: 0, height: 0 } as DOMRect
  })
  try {
    expect(hidden()).toBe(false)
    act(() => buttonNamed('Ask Leon')!.click())
    const askBox = host.querySelector<HTMLTextAreaElement>('#hint-helper-ask-7')!
    const askSend = host.querySelector<HTMLButtonElement>('[data-study-helper-ask-leon] button[type="submit"]')!
    expect(document.activeElement).toBe(askBox)
    expect(askBox.form?.hasAttribute('data-study-helper-form')).toBe(true)
    expect(hidden()).toBe(true)

    // After REVEAL_DELAY_MS, keepFieldAboveKeyboard scrolls the Ask Leon field + Cancel/Send above the keyboard (508 - 8 = 500).
    await wait(REVEAL_DELAY_MS)
    expect(scrollBy).toHaveBeenCalledWith({ top: 576 - (508 - REVEAL_GAP_PX), behavior: 'smooth' })

    // Mobile Safari press on Ask Leon Send blurs the box without focusing the button; bar stays aside until 300ms after release.
    pointer('pointerdown', askSend)
    act(() => askBox.blur())
    await wait(HELPER_RELEASE_MS * 2)
    expect(hidden()).toBe(true)
    pointer('pointerup', askSend)
    await wait(HELPER_RELEASE_MS - 1)
    expect(hidden()).toBe(true)
    await wait(1)
    expect(hidden()).toBe(false)
  } finally {
    divSpy.mockRestore()
    buttonSpy.mockRestore()
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: originalViewport })
  }
})
