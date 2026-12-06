// @vitest-environment jsdom
import { act, type ReactNode } from 'react'
import { createRoot } from 'react-dom/client'
import { expect, it, vi } from 'vitest'
import { LessonStillToDo, lessonStepLabel, lessonStepsLeft, type LessonStepBlock } from './LessonStillToDo'

/** Usability tour, Dec 5 item 5: what a lesson still needs, by the server's own block states. */
const reading: LessonStepBlock = { id: 1, block_type: 'text', title: 'Synthetic garden counter', completion_required: false, learner_state: 'complete' }
const video: LessonStepBlock = { id: 2, block_type: 'video', title: 'Video placeholder', completion_required: false, learner_state: 'not_started' }
const graded: LessonStepBlock = { id: 3, block_type: 'exercise', title: 'Count seedlings', completion_required: true, learner_state: 'complete' }
const second: LessonStepBlock = { id: 4, block_type: 'exercise', title: 'Sort seedlings', completion_required: true, learner_state: 'not_started' }
const redo: LessonStepBlock = { id: 5, block_type: 'code_challenge', title: 'Water schedule', completion_required: true, learner_state: 'redo_requested' }
const started: LessonStepBlock = { id: 6, block_type: 'checkpoint', title: null, completion_required: true, learner_state: 'in_progress' }
const waiting: LessonStepBlock = { id: 7, block_type: 'project', title: 'Garden app', completion_required: true, learner_state: 'submitted' }

async function render(node: ReactNode) {
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  await act(async () => root.render(node))
  return { host, close: async () => { await act(async () => root.unmount()); host.remove() } }
}

it('lists only steps the server counts and has not marked handed in, in lesson order', () => {
  expect(lessonStepsLeft([reading, video, graded, second, redo, started, waiting]).map((block) => block.id)).toEqual([4, 5, 6])
  // A student payload without block states (staff, saved data) has nothing to list.
  expect(lessonStepsLeft([{ ...second, learner_state: undefined }])).toEqual([])
  expect(lessonStepLabel(second)).toBe('Exercise: Sort seedlings')
  expect(lessonStepLabel(started)).toBe('Check')
  expect(lessonStepLabel({ id: 9, block_type: 'text', title: 'Reading', completion_required: true })).toBe('Reading')
})

it('shows what is left with Learn status words and jumps to the next unfinished step', async () => {
  const onJump = vi.fn()
  const page = await render(<LessonStillToDo blocks={[reading, video, graded, redo, second, started]} status="redo" onJump={onJump} />)
  try {
    const panel = page.host.querySelector('[data-testid="lesson-still-to-do"]')!
    expect(panel.querySelector('h2')?.textContent).toBe('Still to do in this lesson')
    expect(panel.textContent).toContain('3 steps left')
    const rows = [...panel.querySelectorAll('li a')]
    expect(rows.map((row) => row.textContent)).toEqual(['Exercise: Water scheduleRedo requested', 'Exercise: Sort seedlings', 'CheckIn progress'])
    expect(rows.map((row) => row.getAttribute('aria-label'))).toEqual(['Exercise: Water schedule, Redo requested', null, 'Check, In progress'])
    expect(rows.map((row) => row.getAttribute('href'))).toEqual(['#block-5', '#block-4', '#block-6'])
    const next = [...panel.querySelectorAll('a')].find((link) => link.textContent === 'Go to next step')!
    expect(next.getAttribute('href')).toBe('#block-5')
    await act(async () => next.click())
    expect(onJump).toHaveBeenCalledWith(5)
    await act(async () => (rows[2] as HTMLAnchorElement).click())
    expect(onJump).toHaveBeenLastCalledWith(6)
    // A graded exercise is not a finished lesson: no lesson-level done message while work is left.
    expect(page.host.querySelector('[data-testid="lesson-finished"]')).toBeNull()
  } finally { await page.close() }
})

it('preserves native navigation for modified clicks on both kinds of step link', async () => {
  const onJump = vi.fn()
  const page = await render(<LessonStillToDo blocks={[second]} status="in_progress" onJump={onJump} />)
  try {
    const links = [...page.host.querySelectorAll('a')]
    expect(links).toHaveLength(2)
    for (const link of links) {
      for (const click of [{ ctrlKey: true }, { metaKey: true }, { shiftKey: true }, { altKey: true }, { button: 1 }]) {
        const event = new MouseEvent('click', { bubbles: true, cancelable: true, ...click })
        expect(link.dispatchEvent(event)).toBe(true)
      }
    }
    expect(onJump).not.toHaveBeenCalled()
  } finally { await page.close() }
})

it.each([
  ['done', 'Done. Nothing left to do in this lesson.'],
  ['awaiting_review', 'Submitted · waiting for review. Nothing else to do in this lesson until your instructor reviews it.'],
] as const)('says a %s lesson has nothing left in Learn’s words', async (status, text) => {
  const page = await render(<LessonStillToDo blocks={[reading, graded, waiting]} status={status} onJump={vi.fn()} showFinished />)
  try {
    expect(page.host.querySelector('[data-testid="lesson-finished"]')?.textContent).toBe(text)
    expect(page.host.querySelector('[data-testid="lesson-still-to-do"]')).toBeNull()
  } finally { await page.close() }
})

it('shows only unfinished reading and video when submissions are closed, and omits un-submittable work', async () => {
  const openReading: LessonStepBlock = { id: 10, block_type: 'text', title: 'Read notes', completion_required: true, learner_state: 'not_started' }
  const openVideo: LessonStepBlock = { id: 11, block_type: 'video', title: 'Watch walkthrough', completion_required: true, learner_state: 'in_progress' }
  const page = await render(
    <LessonStillToDo blocks={[openReading, openVideo, second, redo]} status="closed" onJump={vi.fn()} submissionsClosed />,
  )
  try {
    const panel = page.host.querySelector('[data-testid="lesson-still-to-do"]')!
    expect(panel.textContent).toContain('2 steps left')
    expect([...panel.querySelectorAll('li a')].map((row) => row.textContent)).toEqual(['Reading: Read notes', 'Video: Watch walkthroughIn progress'])
    expect(panel.textContent).toContain('Submissions are closed for this week')
    expect(panel.textContent).not.toContain('Sort seedlings')
    expect(panel.textContent).not.toContain('Water schedule')
  } finally { await page.close() }

  const onlyExercises = await render(
    <LessonStillToDo blocks={[second, redo]} status="closed" onJump={vi.fn()} submissionsClosed />,
  )
  try {
    expect(onlyExercises.host.textContent).toBe('')
  } finally { await onlyExercises.close() }
})

it('leaves the finished message to layouts that ask for it, and shows nothing without a lesson status', async () => {
  const quiet = await render(<LessonStillToDo blocks={[graded]} status="done" onJump={vi.fn()} />)
  try { expect(quiet.host.textContent).toBe('') } finally { await quiet.close() }
  const staff = await render(<LessonStillToDo blocks={[second]} status={undefined} onJump={vi.fn()} showFinished />)
  try { expect(staff.host.textContent).toBe('') } finally { await staff.close() }
})
