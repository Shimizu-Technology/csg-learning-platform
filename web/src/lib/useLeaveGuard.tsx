import { createContext, useCallback, useContext, useEffect, useLayoutEffect, useMemo, useRef, type MouseEvent, type ReactNode } from 'react'
import { useBlocker, useLocation, useNavigate, type BlockerFunction } from 'react-router-dom'
import { isPlainLeftClick } from './links'

/*
 * Unsaved-draft protection for every way out of a page: links, browser
 * Back/Forward, a query change that replaces an inline editor, Previous/Next,
 * and reload or tab close (beforeunload).
 *
 * React Router honours one blocker per router, so the app mounts one
 * LeaveGuardProvider inside the data router and each editor registers with it
 * through useLeaveGuard. A blocked navigation asks each dirty guard it would
 * discard, using that guard's own confirm dialog, and goes ahead only when all
 * agree.
 *
 * Leaving is all or nothing. Answers are collected first; only when every
 * draft the move would discard is confirmed are the guards released and their
 * discard callbacks run. A "Keep editing" on any of them cancels the move and
 * leaves every draft protected, including ones already answered. An explicit
 * pre-navigation question (confirmLeave) is held the same way: it marks its
 * guard as answered and the navigation that follows commits or cancels it
 * together with the rest.
 */

type BlockArgs = Parameters<BlockerFunction>[0]

interface GuardState {
  dirty: boolean
  /** Set once a leave went through (or a save succeeded) so the navigation that follows is not asked twice. */
  released: boolean
  /** Answered yes through confirmLeave; held until the navigation that follows commits or cancels. */
  confirmed: boolean
  blocks: (args: BlockArgs) => boolean
  confirm: () => Promise<boolean>
  onDiscard?: () => void
}
type GuardRecord = { current: GuardState }

interface Registry {
  register: (guard: GuardRecord) => () => void
  navigateAfterLeave: (pathname: string) => Promise<boolean>
}
const LeaveGuardContext = createContext<Registry | null>(null)

/** Leaving the page: the next location has a different path. */
export const leavesPath = ({ currentLocation, nextLocation }: BlockArgs) => currentLocation.pathname !== nextLocation.pathname

/**
 * Leaving the page, or changing a query parameter that selects (or remounts) an inline editor,
 * e.g. `?submission=` or the `?cohort_id=` scope that keys it.
 */
export const leavesPathOrParam = (...params: string[]) => (args: BlockArgs) => {
  if (leavesPath(args)) return true
  const current = new URLSearchParams(args.currentLocation.search)
  const next = new URLSearchParams(args.nextLocation.search)
  return params.some((param) => current.get(param) !== next.get(param))
}

export function LeaveGuardProvider({ children }: { children: ReactNode }) {
  const location = useLocation()
  const navigate = useNavigate()
  const navigation = useRef<{ pathname: string; settle: (committed: boolean) => void } | null>(null)
  const finishNavigation = useCallback((committed: boolean) => {
    const attempt = navigation.current
    navigation.current = null
    attempt?.settle(committed)
  }, [])
  useLayoutEffect(() => {
    const attempt = navigation.current
    if (attempt) finishNavigation(location.pathname === attempt.pathname && !location.search && !location.hash)
  }, [location, finishNavigation])
  useEffect(() => () => finishNavigation(false), [finishNavigation])

  const navigateAfterLeave = useCallback(async (pathname: string) => {
    if (navigation.current) return false
    return new Promise<boolean>((settle) => {
      navigation.current = { pathname, settle }
      // A blocked router navigate can resolve before the confirmation. Only
      // the committed location (or a rejected confirmation) settles this move.
      void Promise.resolve(navigate(pathname, { replace: true })).catch(() => finishNavigation(false))
    })
  }, [finishNavigation, navigate])

  const guards = useRef(new Set<GuardRecord>())
  const pending = useRef<GuardRecord[]>([])
  const shouldBlock = useCallback<BlockerFunction>((args) => {
    // A school transition remounts the protected tree even at the same URL.
    const remountsCurrentPage = navigation.current?.pathname === args.nextLocation.pathname
    pending.current = Array.from(guards.current).filter((guard) =>
      guard.current.dirty && !guard.current.released && (remountsCurrentPage || guard.current.blocks(args))
    )
    return pending.current.length > 0
  }, [])
  const blocker = useBlocker(shouldBlock)
  const latest = useRef(blocker)
  latest.current = blocker
  useEffect(() => {
    if (blocker.state !== 'blocked') return
    const asked = pending.current
    let current = true
    void (async () => {
      for (const guard of asked) {
        const state = guard.current
        if (!state.dirty || state.released || state.confirmed) continue
        const leave = await state.confirm()
        if (!current) return
        if (!leave) {
          // Nothing is discarded: every draft, including ones already answered, stays guarded.
          for (const other of guards.current) other.current.confirmed = false
          if (latest.current.state === 'blocked') latest.current.reset()
          finishNavigation(false)
          return
        }
      }
      if (latest.current.state !== 'blocked') return
      for (const guard of asked) discard(guard)
      latest.current.proceed()
    })()
    return () => {
      current = false
    }
  // Two attempts can both be "blocked" when reset and the next navigation
  // land in one render. Each blocker instance still needs its own question.
  }, [blocker, finishNavigation])
  const registry = useRef<Pick<Registry, 'register'>>({
    register: (guard) => {
      guards.current.add(guard)
      return () => {
        guards.current.delete(guard)
      }
    },
  })
  const context = useMemo(() => ({ ...registry.current, navigateAfterLeave }), [navigateAfterLeave])
  return <LeaveGuardContext.Provider value={context}>{children}</LeaveGuardContext.Provider>
}

export function useNavigateAfterLeave() {
  const registry = useContext(LeaveGuardContext)
  return registry?.navigateAfterLeave
}

/** The leave went through: this draft is let go and its owner may clear it. */
function discard(guard: GuardRecord) {
  const state = guard.current
  state.confirmed = false
  if (!state.dirty || state.released) return
  state.released = true
  state.onDiscard?.()
}

/**
 * Asks this guard ahead of an in-page navigation. A yes is held, not acted on:
 * the navigation that follows asks any other dirty drafts and then discards all
 * of them together, or, on any "Keep editing", none.
 */
async function confirmGuard(guard: GuardRecord) {
  const state = guard.current
  if (!state.dirty || state.released) return true
  state.confirmed = false
  const leave = await state.confirm()
  state.confirmed = leave && state.dirty && !state.released
  return leave
}

export interface LeaveGuardOptions {
  /** True while there is something to lose. */
  dirty: boolean
  /** Asks whether to discard; resolves true to leave. */
  confirm: () => Promise<boolean>
  /** Which navigations discard this draft. Defaults to leaving the path. */
  blocks?: (args: BlockArgs) => boolean
  onDiscard?: () => void
}

/**
 * Registers an unsaved draft with the router-level guard and the browser's
 * beforeunload prompt. Returns `confirmLeave` for in-page actions that discard
 * the draft (it asks only when dirty; a yes is held for the navigation that
 * follows, which still asks any other dirty draft and discards only when all
 * agree), `release` to call right before navigating after a successful save,
 * and `rearm` for when a confirmed leave did not happen after all.
 */
export function useLeaveGuard({ dirty, confirm, blocks = leavesPath, onDiscard }: LeaveGuardOptions) {
  const register = useContext(LeaveGuardContext)?.register
  const { key } = useLocation()
  const guard = useRef<GuardState>({ dirty, released: false, confirmed: false, blocks, confirm, onDiscard })
  Object.assign(guard.current, { dirty, blocks, confirm, onDiscard })
  useEffect(() => register?.(guard), [register])
  // A confirmed leave or save covers one move: any later edit, or arriving somewhere new, guards again.
  useEffect(() => {
    if (!dirty) Object.assign(guard.current, { released: false, confirmed: false })
  }, [dirty])
  useEffect(() => {
    Object.assign(guard.current, { released: false, confirmed: false })
  }, [key])
  useEffect(() => {
    if (!dirty) return
    const beforeUnload = (event: BeforeUnloadEvent) => {
      if (guard.current.released) return
      event.preventDefault()
      event.returnValue = ''
    }
    window.addEventListener('beforeunload', beforeUnload)
    return () => window.removeEventListener('beforeunload', beforeUnload)
  }, [dirty])
  const confirmLeave = useCallback(() => confirmGuard(guard), [])
  const release = useCallback(() => {
    guard.current.released = true
  }, [])
  /** Guards again after a confirmed leave that did not happen (the request behind it failed). */
  const rearm = useCallback(() => {
    Object.assign(guard.current, { released: false, confirmed: false })
  }, [])
  return { confirmLeave, release, rearm }
}

/**
 * A link click handler for pages that host an unsaved editor (e.g. an inline
 * submission review). A plain left click asks `confirmLeave` first and
 * navigates only when it resolves true; ⌘/Ctrl/Shift/Alt and middle clicks open
 * a new tab as usual. When `confirmLeave` returns undefined (no editor open) the
 * link navigates normally. Browser Back and other navigations are covered by
 * useLeaveGuard; this keeps the question ahead of the click.
 *
 * Pass the result as RecordLink's `onClick`, or call it from a Link's onClick
 * with the same path as its `to`.
 */
export function useGuardedLinkClick(confirmLeave: () => Promise<boolean> | undefined) {
  const navigate = useNavigate()
  return (event: MouseEvent<HTMLAnchorElement>, path: string, state?: unknown) => {
    if (!isPlainLeftClick(event)) return
    const pending = confirmLeave()
    if (!pending) return
    event.preventDefault()
    void pending.then((leave) => { if (leave) navigate(path, state === undefined ? undefined : { state }) })
  }
}
