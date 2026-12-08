// @vitest-environment jsdom
import { act, StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { createMemoryRouter, RouterProvider } from 'react-router-dom'
import { afterEach, expect, it, vi } from 'vitest'
import type { HintArrival } from '../../components/student/StudyHelperPanelArea'
import { HINT_HANDOFF_GLOBAL, handoffMemory, takeHintHandoff } from '../../lib/hintHandoff'

const CANARY = 'CANARY7f3a'
const state = vi.hoisted(() => ({ getLesson: vi.fn(), staff: false, arrivals: new Map<number, unknown>(), closers: new Map<number, (blockId: number) => void>() }))
// The learner's cohorts, which a test can resolve after the page mounts.
const cohorts = vi.hoisted(() => {
  type Cohorts = { selectedCohortId: number | null; ready: boolean; selectedCohort: unknown }
  const listeners = new Set<() => void>()
  const ready: Cohorts = { selectedCohortId: 2, ready: true, selectedCohort: { id: 2, features: { student_experience_v2: false } } }
  let value = ready
  return {
    subscribe: (listener: () => void) => { listeners.add(listener); return () => { listeners.delete(listener) } },
    get: () => value,
    set: (next: Cohorts) => { value = next; listeners.forEach((listener) => listener()) },
    reset: () => { value = ready },
  }
})
vi.mock('../../lib/api', () => ({ api: { getLesson: state.getLesson, getHelpRequests: vi.fn().mockResolvedValue({ data: { help_requests: [] } }) } }))
// The signed-in account, which a test can switch after the page mounts.
const account = vi.hoisted(() => {
  const listeners = new Set<() => void>()
  let id = 9
  return {
    subscribe: (listener: () => void) => { listeners.add(listener); return () => { listeners.delete(listener) } },
    get: () => id,
    set: (next: number) => { id = next; listeners.forEach((listener) => listener()) },
  }
})
vi.mock('../../contexts/AuthContext', async () => {
  const { useSyncExternalStore } = await import('react')
  return { useAuthContext: () => ({ user: { id: useSyncExternalStore(account.subscribe, account.get), is_staff: state.staff } }) }
})
vi.mock('../../contexts/CohortContext', async () => {
  const { useSyncExternalStore } = await import('react')
  return { useCohortContext: () => useSyncExternalStore(cohorts.subscribe, cohorts.get) }
})
vi.mock('../../lib/useMediaQuery', () => ({ useMediaQuery: () => false }))
vi.mock('../../components/shared/ContentBlockRenderer', () => ({ ContentBlockRenderer: () => null }))
vi.mock('../../components/shared/RubricPanel', () => ({ RubricPanel: () => null }))
vi.mock('../../components/student/ContextualHelp', () => ({ ContextualHelp: () => null }))
vi.mock('../../components/shared/LearningObjectivesPanel', () => ({ LearningObjectivesPanel: () => null }))
// The panel area's own rendering is tested in StudyHelperPanelArea.test.tsx; here, what the page hands it.
vi.mock('../../components/student/StudyHelperPanelArea', () => ({
  StudyHelperPanelArea: ({ block, arrival, onArrivalClosed }: { block: { id: number }; arrival?: HintArrival; onArrivalClosed?: (blockId: number) => void }) => {
    state.arrivals.set(block.id, arrival)
    if (onArrivalClosed) state.closers.set(block.id, onArrivalClosed)
    return null
  },
}))
import { LessonView } from './LessonView'

const scrolled = vi.fn()
Element.prototype.scrollIntoView = function (this: Element) { scrolled(this.id) }

afterEach(() => {
  scrolled.mockClear()
  state.getLesson.mockReset()
  state.staff = false
  state.arrivals.clear()
  state.closers.clear()
  cohorts.reset()
  account.set(9)
  handoffMemory.discard()
})

function lesson({ fromCache = false, id = 42, movedFrom = null as null | { lesson_id: number; block_ids: Record<string, number> } } = {}) {
  return {
    fromCache,
    data: {
      lesson: {
        id, cohort_id: 2, title: 'Loops', module_id: 1, lesson_type: 'exercise', objectives: [], moved_from: movedFrom,
        content_blocks: [
          { id: 8, position: 0, block_type: 'exercise', study_helper_panel: 'available' },
          { id: 9, position: 1, block_type: 'exercise', study_helper_panel: 'unavailable' },
          { id: 10, position: 2, block_type: 'exercise' },
        ],
      },
    },
  }
}

// The address index.html's first script leaves, with the code held the way
// main.tsx takes it.
function holdCode(lessonId = 42, blockId = 8) {
  ;(window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL] = { lesson: String(lessonId), block: String(blockId), payload: `z.${CANARY}`, loadedAt: Date.now() }
  takeHintHandoff()
}

async function land(entry: string, response = lesson(), { strict = false } = {}) {
  state.getLesson.mockResolvedValue(response)
  const router = createMemoryRouter([{ path: '/lessons/:id', element: <LessonView /> }], { initialEntries: [entry] })
  const container = document.createElement('div'); document.body.appendChild(container)
  const root = createRoot(container)
  await act(async () => root.render(strict ? <StrictMode><RouterProvider router={router} /></StrictMode> : <RouterProvider router={router} />))
  await act(async () => {})
  const address = () => router.state.location.pathname + router.state.location.search + router.state.location.hash
  return { address, router, unmount: () => { act(() => root.unmount()); container.remove() } }
}

it('opens the exercise at its block with the attached code for its panel, and the address keeps only the lesson and block', async () => {
  holdCode()
  const view = await land('/lessons/42?cohort_id=2&hint=1#block-8')
  try {
    expect(view.address()).toBe('/lessons/42?cohort_id=2#block-8')
    await act(async () => { await new Promise((resolve) => requestAnimationFrame(resolve)) })
    expect(scrolled).toHaveBeenCalledWith('block-8')
    expect(state.arrivals.get(8)).toEqual({ kind: 'attached', payload: `z.${CANARY}` })
    expect(state.arrivals.get(9)).toBeUndefined()
    expect(handoffMemory.holding()).toBe(false)
    // Nothing about the code went to the server: the only request is the lesson read.
    expect(JSON.stringify(state.getLesson.mock.calls)).not.toContain(CANARY)
  } finally { view.unmount() }
})

it('says the code was dropped after sign-in', async () => {
  const view = await land('/lessons/42?cohort_id=2&hint=signin#block-8')
  try {
    expect(view.address()).toBe('/lessons/42?cohort_id=2#block-8')
    expect(state.arrivals.get(8)).toEqual({ kind: 'signin' })
  } finally { view.unmount() }
})

it('asks for a paste when nothing came along', async () => {
  const view = await land('/lessons/42?hint=1#block-8')
  try {
    expect(view.address()).toBe('/lessons/42#block-8')
    expect(state.arrivals.get(8)).toEqual({ kind: 'paste' })
  } finally { view.unmount() }
})

it.each([
  ['the server says the helper is unavailable on the block', 9],
  ['the block has no helper state', 10],
])('discards the code unsent when %s', async (_case, blockId) => {
  holdCode(42, blockId)
  const view = await land(`/lessons/42?cohort_id=2&hint=1#block-${blockId}`)
  try {
    expect(view.address()).toBe(`/lessons/42?cohort_id=2#block-${blockId}`)
    expect(state.arrivals.get(blockId)).toEqual({ kind: 'unavailable' })
    expect(handoffMemory.holding()).toBe(false)
  } finally { view.unmount() }
})

it('discards the code on a saved copy of the lesson, which cannot authorize the helper', async () => {
  holdCode()
  const view = await land('/lessons/42?cohort_id=2&hint=1#block-8', lesson({ fromCache: true }))
  try {
    expect(view.address()).toBe('/lessons/42?cohort_id=2#block-8')
    expect(state.arrivals.get(8)).toBeUndefined()
    expect(handoffMemory.holding()).toBe(false)
  } finally { view.unmount() }
})

it('discards the code for staff, and for a block that is no longer in the lesson', async () => {
  state.staff = true
  holdCode()
  let view = await land('/lessons/42?cohort_id=2&hint=1#block-8')
  expect(state.arrivals.get(8)).toBeUndefined()
  expect(handoffMemory.holding()).toBe(false)
  view.unmount()
  state.staff = false
  holdCode(42, 77)
  view = await land('/lessons/42?cohort_id=2&hint=1#block-77')
  expect(view.address()).toBe('/lessons/42?cohort_id=2#block-77')
  expect([...state.arrivals.values()].every((arrival) => arrival === undefined)).toBe(true)
  expect(handoffMemory.holding()).toBe(false)
  view.unmount()
})

it("discards the code when the lesson can't be opened", async () => {
  holdCode()
  const view = await land('/lessons/42?cohort_id=2&hint=1#block-8', { fromCache: false, data: null } as never)
  try {
    expect(handoffMemory.holding()).toBe(false)
  } finally { view.unmount() }
})

it("lands on the cohort copy's block when the link names the lesson it was copied from", async () => {
  holdCode(42, 5)
  const copy = lesson({ id: 70, movedFrom: { lesson_id: 42, block_ids: { 5: 8 } } })
  const view = await land('/lessons/42?cohort_id=2&hint=1#block-5', copy)
  try {
    expect(view.address()).toBe('/lessons/70?cohort_id=2#block-8')
    expect(state.arrivals.get(8)).toEqual({ kind: 'attached', payload: `z.${CANARY}` })
  } finally { view.unmount() }
})

it("keeps the code while a link without cohort_id waits for the learner's cohorts", async () => {
  holdCode()
  cohorts.set({ selectedCohortId: null, ready: false, selectedCohort: null })
  const view = await land('/lessons/42?hint=1#block-8')
  try {
    expect(state.getLesson).not.toHaveBeenCalled()
    expect(handoffMemory.holding()).toBe(true)
    expect(view.address()).toBe('/lessons/42?hint=1#block-8')
    await act(async () => cohorts.set({ selectedCohortId: 2, ready: true, selectedCohort: { id: 2, features: { student_experience_v2: false } } }))
    await act(async () => {})
    expect(state.getLesson).toHaveBeenCalledWith(42, 2)
    expect(view.address()).toBe('/lessons/42#block-8')
    expect(state.arrivals.get(8)).toEqual({ kind: 'attached', payload: `z.${CANARY}` })
    expect(handoffMemory.holding()).toBe(false)
  } finally { view.unmount() }
})

it('discards the code once the cohorts load and the learner has none', async () => {
  holdCode()
  cohorts.set({ selectedCohortId: null, ready: false, selectedCohort: null })
  const view = await land('/lessons/42?hint=1#block-8')
  try {
    expect(handoffMemory.holding()).toBe(true)
    await act(async () => cohorts.set({ selectedCohortId: null, ready: true, selectedCohort: null }))
    expect(handoffMemory.holding()).toBe(false)
  } finally { view.unmount() }
})

it("keeps the arrival when another block's panel closes", async () => {
  holdCode()
  const view = await land('/lessons/42?cohort_id=2&hint=1#block-8')
  try {
    expect(state.arrivals.get(8)).toEqual({ kind: 'attached', payload: `z.${CANARY}` })
    await act(async () => state.closers.get(9)?.(9))
    expect(state.arrivals.get(8)).toEqual({ kind: 'attached', payload: `z.${CANARY}` })
    await act(async () => state.closers.get(8)?.(8))
    expect(state.arrivals.get(8)).toBeUndefined()
  } finally { view.unmount() }
})

it('drops the attached code when another account signs in on the page', async () => {
  holdCode()
  const view = await land('/lessons/42?cohort_id=2&hint=1#block-8')
  try {
    expect(state.arrivals.get(8)).toEqual({ kind: 'attached', payload: `z.${CANARY}` })
    await act(async () => account.set(10))
    expect(state.arrivals.get(8)).toBeUndefined()
    // The first account coming back doesn't bring it back.
    await act(async () => account.set(9))
    expect(state.arrivals.get(8)).toBeUndefined()
  } finally { view.unmount() }
})

it('lets held code go when the page leaves without taking it, but not on a development double mount', async () => {
  holdCode()
  cohorts.set({ selectedCohortId: null, ready: false, selectedCohort: null })
  const view = await land('/lessons/42?hint=1#block-8', lesson(), { strict: true })
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })
  expect(handoffMemory.holding()).toBe(true)
  view.unmount()
  expect(handoffMemory.holding()).toBe(true)
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })
  expect(handoffMemory.holding()).toBe(false)
})

it('lets held code go when another lesson opens in the same view before the code was taken', async () => {
  holdCode()
  cohorts.set({ selectedCohortId: null, ready: false, selectedCohort: null })
  const view = await land('/lessons/42?hint=1#block-8')
  try {
    expect(handoffMemory.holding()).toBe(true)
    await act(async () => { await view.router.navigate('/lessons/43') })
    expect(handoffMemory.holding()).toBe(false)
  } finally { view.unmount() }
})

it('a discard or a new take cancels a pending leave, so it cannot drop later code', async () => {
  vi.useFakeTimers()
  try {
    holdCode()
    handoffMemory.leave()
    handoffMemory.discard()
    holdCode()
    vi.runAllTimers()
    expect(handoffMemory.holding()).toBe(true)
    handoffMemory.leave()
    holdCode()
    vi.runAllTimers()
    expect(handoffMemory.holding()).toBe(true)
  } finally { vi.useRealTimers() }
})
