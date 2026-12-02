export const PLAYBACK_RATES = [0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2] as const

export function isPlaybackRate(rate: unknown): rate is number {
  return typeof rate === 'number' && rate >= 0.25 && rate <= 2
}

export function clampPlaybackRate(rate: number): number {
  if (!Number.isFinite(rate)) return 1
  return Math.max(0.25, Math.min(2, rate))
}

export function nearestPlaybackRate(rate: number, available: readonly number[] = PLAYBACK_RATES): number {
  const supported = available.filter(isPlaybackRate)
  return supported.slice(1).reduce((best, candidate) =>
    Math.abs(candidate - rate) < Math.abs(best - rate) ? candidate : best, supported[0] ?? 1)
}

const storageKey = (userId: number) => `csg:playback-rate:v1:${userId}`

export function readPlaybackRate(userId?: number): number {
  if (userId === undefined) return 1
  try {
    const rate = Number(localStorage.getItem(storageKey(userId)))
    return isPlaybackRate(rate) ? rate : 1
  } catch {
    return 1
  }
}

const CHANGE_EVENT = 'csg:playback-rate-change'

export function rememberPlaybackRate(userId: number | undefined, rate: number) {
  if (userId === undefined || !isPlaybackRate(rate)) return
  try {
    localStorage.setItem(storageKey(userId), String(rate))
  } catch {
    // Playback still works when browser storage is blocked.
  }
  // Players already on the page follow the new speed, even when storage is blocked.
  window.dispatchEvent(new CustomEvent(CHANGE_EVENT, { detail: { userId, rate } }))
}

/**
 * Calls `onChange` when this viewer picks a speed in another player on the
 * page or in another tab. Another viewer's change on the same device is
 * ignored, because each viewer has their own key.
 */
export function subscribePlaybackRate(userId: number | undefined, onChange: (rate: number) => void) {
  if (userId === undefined) return () => {}
  const local = (event: Event) => {
    const detail = (event as CustomEvent<{ userId: number; rate: number }>).detail
    if (detail?.userId === userId && isPlaybackRate(detail.rate)) onChange(detail.rate)
  }
  const otherTab = (event: StorageEvent) => {
    if (event.key !== storageKey(userId)) return
    const rate = Number(event.newValue)
    if (isPlaybackRate(rate)) onChange(rate)
  }
  window.addEventListener(CHANGE_EVENT, local)
  window.addEventListener('storage', otherTab)
  return () => {
    window.removeEventListener(CHANGE_EVENT, local)
    window.removeEventListener('storage', otherTab)
  }
}

/** Removes one viewer's saved speed, or every viewer's when `userId` is null (sign-out on a shared browser). */
export function clearPlaybackRate(userId: number | null) {
  try {
    if (userId !== null) {
      localStorage.removeItem(storageKey(userId))
      return
    }
    const keys: string[] = []
    for (let index = 0; index < localStorage.length; index += 1) {
      const key = localStorage.key(index)
      if (key?.startsWith('csg:playback-rate:v1:')) keys.push(key)
    }
    keys.forEach((key) => localStorage.removeItem(key))
  } catch {
    // Storage availability must not prevent sign-out.
  }
}
