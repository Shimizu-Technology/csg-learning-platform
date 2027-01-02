// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'

const warmPython = vi.hoisted(() => vi.fn())
vi.mock('../python/pythonRunner', () => ({ warmPython }))
let intersect: (target: Element, visible: boolean) => void
const idle = vi.fn()
const disconnect = vi.fn()
const observe = vi.fn()

beforeEach(() => {
  vi.resetModules()
  vi.clearAllMocks()
  warmPython.mockResolvedValue(undefined)
  vi.stubGlobal('IntersectionObserver', class {
    constructor(callback: (entries: unknown[]) => void) {
      intersect = (target, isIntersecting) => callback([{ target, isIntersecting }])
    }
    observe = observe
    unobserve = vi.fn()
    disconnect = disconnect
  })
  vi.stubGlobal('requestIdleCallback', idle)
  vi.stubGlobal('cancelIdleCallback', vi.fn())
})
afterEach(() => {
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

it('waits for a visible exercise and an idle page, then warms once across five blocks', async () => {
  const { observePythonExercise } = await import('./pythonPreload')
  expect(observe).not.toHaveBeenCalled()
  const blocks = Array.from({ length: 5 }, () => document.createElement('div'))
  blocks.forEach(observePythonExercise)
  intersect(blocks[0], false)
  expect(idle).not.toHaveBeenCalled()
  blocks.forEach(block => intersect(block, true))
  expect(idle).toHaveBeenCalledOnce()
  expect(warmPython).not.toHaveBeenCalled()
  idle.mock.calls[0][0]()
  expect(warmPython).toHaveBeenCalledOnce()
  expect(disconnect).toHaveBeenCalledOnce()
  observePythonExercise(document.createElement('div'))
  expect(observe).toHaveBeenCalledTimes(5)
})

it.each([{ saveData: true }, { effectiveType: '2g' }, { effectiveType: 'slow-2g' }])('respects %o but allows editor activity', async connection => {
  vi.stubGlobal('navigator', { connection })
  const { observePythonExercise, preparePython } = await import('./pythonPreload')
  observePythonExercise(document.createElement('div'))
  expect(observe).not.toHaveBeenCalled()
  expect(warmPython).not.toHaveBeenCalled()
  preparePython()
  expect(warmPython).toHaveBeenCalledOnce()
})

it('cancels a pending idle load on navigation and lets focus start it sooner', async () => {
  const { observePythonExercise, preparePython } = await import('./pythonPreload')
  const block = document.createElement('div')
  const cleanup = observePythonExercise(block)
  intersect(block, true)
  cleanup?.()
  expect(window.cancelIdleCallback).toHaveBeenCalledOnce()
  expect(warmPython).not.toHaveBeenCalled()
  observePythonExercise(block)
  intersect(block, true)
  preparePython()
  expect(window.cancelIdleCallback).toHaveBeenCalledTimes(2)
  expect(warmPython).toHaveBeenCalledOnce()
})

it('defers visible exercises on browsers without requestIdleCallback', async () => {
  vi.useFakeTimers()
  vi.stubGlobal('requestIdleCallback', undefined)
  const { observePythonExercise } = await import('./pythonPreload')
  const block = document.createElement('div')
  observePythonExercise(block)
  intersect(block, true)
  expect(warmPython).not.toHaveBeenCalled()
  await vi.runAllTimersAsync()
  expect(warmPython).toHaveBeenCalledOnce()
})
