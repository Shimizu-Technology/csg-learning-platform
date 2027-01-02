import { useSyncExternalStore } from 'react'
import { warmPython } from '../python/pythonRunner'

type Connection = { saveData?: boolean; effectiveType?: string }

const subscribers = new Set<() => void>()
let loading = false
let attempted = false
let observer: IntersectionObserver | undefined
let cancelIdle: (() => void) | undefined
const exercises = new Set<Element>()

function subscribe(listener: () => void) {
  subscribers.add(listener)
  return () => subscribers.delete(listener)
}

export function usePythonPreloading() {
  return useSyncExternalStore(subscribe, () => loading, () => false)
}

function setLoading(value: boolean) {
  loading = value
  subscribers.forEach(listener => listener())
}

function saveData() {
  const connection = (navigator as Navigator & { connection?: Connection }).connection
  return connection?.saveData || connection?.effectiveType === '2g' || connection?.effectiveType === 'slow-2g'
}

// Focus and typing bypass the network preference. A failed warmup can be retried by Run.
export function preparePython() {
  if (attempted) return
  attempted = true
  observer?.disconnect()
  observer = undefined
  exercises.clear()
  cancelIdle?.()
  cancelIdle = undefined
  const pending = warmPython()
  if (!pending) return
  setLoading(true)
  void pending.finally(() => setLoading(false))
}

function schedulePreload(entries: IntersectionObserverEntry[]) {
  if (attempted || cancelIdle || !entries.some(entry => entry.isIntersecting && exercises.has(entry.target))) return
  const start = () => {
    cancelIdle = undefined
    if (exercises.size && !saveData()) preparePython()
  }
  if (typeof window.requestIdleCallback === 'function') {
    const id = window.requestIdleCallback(start, { timeout: 2000 })
    cancelIdle = () => window.cancelIdleCallback(id)
  } else {
    // WebKit versions without requestIdleCallback still yield to initial rendering.
    const id = window.setTimeout(start, 200)
    cancelIdle = () => window.clearTimeout(id)
  }
}

/** React ref shared by the Python exercise blocks. Never observe ordinary lessons. */
export function observePythonExercise(element: HTMLElement | null) {
  if (!element || attempted || saveData() || typeof IntersectionObserver === 'undefined') return
  observer ??= new IntersectionObserver(schedulePreload)
  exercises.add(element)
  observer.observe(element)
  return () => {
    observer?.unobserve(element)
    exercises.delete(element)
    if (!exercises.size) {
      cancelIdle?.()
      cancelIdle = undefined
      observer?.disconnect()
      observer = undefined
    }
  }
}
