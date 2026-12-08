/**
 * Get a hint in Hafa Code opens
 *
 *   /hint-handoff?lesson=<id>&block=<id>[&cohort_id=<id>]#handoff=<payload>
 *
 * The first script in index.html reads that address before anything else
 * runs, swaps it for `/lessons/<id>?[cohort_id=<c>&]hint=<state>#block-<id>`
 * and leaves the raw payload in a take-once accessor on `window`. This module
 * moves it into page memory, where only the exercise it was meant for can
 * take it. Nothing here decodes it, sends it or stores it: the learner's code
 * leaves the page only in the helper's POST body at Send.
 *
 * Every hand-off check uses the same three rules (keep in sync with
 * index.html and the app's incoming-link handler).
 */
export const HINT_HANDOFF_FRAGMENT = /^#handoff=/i
export const HINT_HANDOFF_MARKER = /handoff=/i
export function isHintHandoffPath(pathname: string) {
  const path = pathname.toLowerCase()
  return path === '/hint-handoff' || path === '/hint-handoff/'
}

/** The `hint` marker the reader leaves on the lesson address. */
export type HintArrivalState = '1' | 'paste' | 'signin'
export function hintArrivalState(search: string): HintArrivalState | null {
  const value = new URLSearchParams(search).get('hint')
  return value === '1' || value === 'paste' || value === 'signin' ? value : null
}

/**
 * How the learner reached an exercise from Get a hint in Hafa Code
 * (LessonView reads it from the address on arrival):
 * - attached: Hafa Code's code and last run, still undecoded, held in page
 *   memory only. The helper panel decodes it into the code card; it leaves
 *   the page only in the turn sent at Send;
 * - paste: the code didn't come along (too large, or no fragment);
 * - signin: the learner signed in on the way, which drops the code;
 * - unavailable: the helper isn't available here now, so the code was
 *   discarded unsent.
 */
export type HintArrival = { kind: 'attached'; payload: string } | { kind: 'paste' } | { kind: 'signin' } | { kind: 'unavailable' }

/** How long after the page loads the payload can still be taken. */
export const HINT_HANDOFF_TTL_MS = 2 * 60 * 1000
export const HINT_HANDOFF_GLOBAL = '__csgHintHandoff'

const ID = /^[1-9][0-9]{0,17}$/

interface Held {
  lesson: string
  block: string
  payload: string
  loadedAt: number
}

let held: Held | null = null
let boundUserId: number | null = null
let leaving: ReturnType<typeof setTimeout> | undefined

/**
 * Moves the payload the head script kept into module memory. Runs first in
 * main.tsx; the accessor deletes itself when read, so this is the only reader.
 */
export function takeHintHandoff(win: Window = window) {
  let value: unknown
  try {
    value = (win as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL]
    delete (win as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL]
  } catch {
    value = null
  }
  handoffMemory.discard()
  if (!value || typeof value !== 'object') return
  const { lesson, block, payload, loadedAt } = value as Record<string, unknown>
  if (typeof lesson !== 'string' || !ID.test(lesson) || typeof block !== 'string' || !ID.test(block)) return
  if (typeof payload !== 'string' || !payload || typeof loadedAt !== 'number' || !Number.isFinite(loadedAt)) return
  held = { lesson, block, payload, loadedAt }
}

export interface MovedFrom {
  lesson_id: number
  block_ids: Record<string, number>
}

export const handoffMemory = {
  /**
   * The raw payload for this exercise, once. It goes to the first signed-in
   * learner who asks, and only for the lesson and block it was sent to (or
   * the cohort copy's ids for them). It is gone 2 minutes after page load.
   */
  take(lessonId: number, blockId: number, userId: number, movedFrom?: MovedFrom | null): string | null {
    if (!held) return null
    if (Date.now() - held.loadedAt > HINT_HANDOFF_TTL_MS || (boundUserId !== null && boundUserId !== userId)) {
      handoffMemory.discard()
      return null
    }
    boundUserId = userId
    const here = held.lesson === String(lessonId) && held.block === String(blockId)
    const copied = Boolean(movedFrom) && held.lesson === String(movedFrom!.lesson_id) && movedFrom!.block_ids[held.block] === blockId
    if (!here && !copied) return null
    const { payload } = held
    held = null
    return payload
  },
  discard() {
    held = null
    boundUserId = null
    handoffMemory.stay()
  },
  /**
   * The exercise page left without taking the code. The discard waits a
   * task, so the same page mounting again at once (React's development
   * double mount) still finds it; stay() cancels it.
   */
  leave() {
    clearTimeout(leaving)
    leaving = setTimeout(() => {
      leaving = undefined
      handoffMemory.discard()
    }, 0)
  },
  stay() {
    clearTimeout(leaving)
    leaving = undefined
  },
  /** Test hook: whether anything is still held. */
  holding() {
    return held !== null
  },
}

/**
 * Where a signed-out visitor goes back to after sign-in. The hand-off code is
 * dropped first, and an attach marker becomes `hint=signin` so the exercise
 * can say why the code isn't there. Anything that names a hand-off (a
 * fragment, a query key or value) is left out, so no code can reach the
 * sign-in link, Clerk or a server log even if the head script missed it.
 * Other fragments (`#block-8`, `#message-42`) still bring the visitor back
 * to the same place.
 */
export function signInRedirectTarget(location: { pathname: string; search: string; hash: string }) {
  handoffMemory.discard()
  const params = new URLSearchParams()
  new URLSearchParams(location.search).forEach((value, key) => {
    if (!HINT_HANDOFF_MARKER.test(`${key}=${value}`)) params.append(key, value)
  })
  const hint = params.get('hint')
  if (hint === '1' || hint === 'paste') params.set('hint', 'signin')
  const search = params.toString()
  const hash = HINT_HANDOFF_MARKER.test(location.hash) ? '' : location.hash
  const pathname = HINT_HANDOFF_MARKER.test(location.pathname) ? '/dashboard' : location.pathname
  return `${pathname}${search ? `?${search}` : ''}${hash}`
}
