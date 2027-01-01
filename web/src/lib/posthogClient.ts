import type { PostHog } from 'posthog-js'
import { HINT_HANDOFF_MARKER } from './hintHandoff'
import { allowsPostHogDestination, isPublicCsgPage } from './posthogDestination'

/**
 * PostHog is loaded on demand so the signed-out landing and sign-in pages do
 * not download or parse the analytics bundle before they render. With no key
 * configured the bundle is never requested. With a key, the first analytics
 * call schedules a load when the browser is idle; calls made before then are
 * queued (bounded) and replayed once the client is ready.
 */
const POSTHOG_KEY = import.meta.env.VITE_PUBLIC_POSTHOG_KEY
const POSTHOG_HOST = import.meta.env.VITE_PUBLIC_POSTHOG_HOST || 'https://us.i.posthog.com'

export const isPostHogEnabled = Boolean(POSTHOG_KEY && POSTHOG_KEY !== 'YOUR_POSTHOG_KEY')

export type PostHogTask = (client: PostHog) => void

export const MAX_QUEUED_ANALYTICS_CALLS = 50
const IDLE_TIMEOUT_MS = 4000

let client: PostHog | null = null
let loading: Promise<PostHog | null> | null = null
let scheduled = false
const queue: PostHogTask[] = []

// No identity means no SDK load, no queue and no replay. There is no timeout
// fallback: an unresolved session may belong to a different school.
export type AnalyticsIdentity =
  | { kind: 'anonymous' }
  | { kind: 'user'; id: string; properties: Record<string, string | number> }

let destinationAllowed = true
let sessionIdentity: AnalyticsIdentity | null = null
let identity: AnalyticsIdentity | null = null
type Departure = { viewer: AnalyticsIdentity; href: string; claimed: boolean }
let departingViewer: Departure | null = null
let appliedIdentityKey: string | null = null
let recordingStarted = false

function identityKey(next: AnalyticsIdentity) {
  return next.kind === 'user' ? `user:${next.id}:${JSON.stringify(next.properties)}` : 'anonymous'
}

// A root fallback has no route effects. Back navigation or a new invitation
// can invalidate the current identity while the SDK loads or the queue drains.
function allowedIdentity() {
  if (!identity || typeof window === 'undefined') return null
  const { href, pathname, search } = window.location
  if ((!departingViewer || departingViewer.href === href)
    && (identity.kind === 'user' || isPublicCsgPage(pathname))
    && allowsPostHogDestination(search)) return identity

  // Drop queued work and stop replay until the route gate explicitly reopens.
  setPostHogDestinationAllowed(false)
  return null
}

function applyIdentity(ph: PostHog) {
  const next = allowedIdentity()
  if (!next) return
  const key = identityKey(next)
  if (key === appliedIdentityKey) return
  appliedIdentityKey = key
  try {
    if (ph.config?.advanced_disable_feature_flags) ph.set_config({ advanced_disable_feature_flags: false })
    if (next.kind === 'user') ph.identify(next.id, next.properties)
    else ph.reset()
    if (!departingViewer && !import.meta.env.DEV && !recordingStarted && allowedIdentity() === next) {
      recordingStarted = true
      ph.startSessionRecording?.()
    }
  } catch {
    // Analytics must never break the app.
  }
}

/** Revoke synchronously before rendering another school or account. */
export function setPostHogIdentity(next: AnalyticsIdentity | null) {
  departingViewer = null
  sessionIdentity = next
  syncIdentity()
}

// React removes AuthProvider before the root boundary's componentDidCatch.
// Only that same commit can claim the already-authorized user for a final
// exception. Normal session changes revoke synchronously via setPostHogIdentity.
export function releasePostHogViewer() {
  if (identity?.kind !== 'user') return setPostHogIdentity(null)
  const departure = { viewer: identity, href: window.location.href, claimed: false }
  departingViewer = departure
  queue.length = 0
  queueMicrotask(() => {
    if (departingViewer === departure && !departure.claimed) setPostHogIdentity(null)
  })
}

export function reportDepartingViewerError(task: PostHogTask) {
  const departure = departingViewer
  if (!departure || departure.claimed || departure.viewer !== identity) return false
  departure.claimed = true
  // An idle SDK may still need to load. Only the exception can run while
  // departing, and a new session cancels the pending report and reset.
  const report = (ph: PostHog | null) => {
    if (departure !== departingViewer) return
    try {
      if (ph && allowedIdentity() === departure.viewer) task(ph)
    } catch {
      // Analytics must never break the recovery screen.
    } finally {
      setPostHogIdentity(null)
    }
  }
  if (client) report(client)
  else void loadPostHog().then(report)
  return true
}

// A notification may target another school while the remembered CSG session
// is resolving. Neither the route nor the session can authorize capture alone.
export function setPostHogDestinationAllowed(allowed: boolean) {
  destinationAllowed = allowed
  syncIdentity()
}

function syncIdentity() {
  const next = destinationAllowed ? sessionIdentity : null
  if (!isPostHogEnabled) return
  if (!next) {
    identity = null
    queue.length = 0
    if (!client || !appliedIdentityKey) return
    appliedIdentityKey = null
    recordingStarted = false
    try {
      client.stopSessionRecording()
      // reset() normally schedules a flags request for the new anonymous id.
      client.set_config({ advanced_disable_feature_flags: true })
      client.reset(true)
    } catch {
      // The app gate and before_send remain closed even if the SDK fails.
    }
    return
  }
  identity = next
  if (client) applyIdentity(client)
}

/**
 * PostHog's last look at every event (`before_send`). index.html's first
 * script already clears a Get a hint hand-off from the address before
 * PostHog can load; this is the backstop for a later change that misses it.
 * Any string that names a hand-off (`handoff=`, the one marker rule in
 * lib/hintHandoff) loses its fragment, and is dropped if the marker is still
 * there, wherever it sits in the event.
 */
export function withoutHintHandoff<T>(event: T): T {
  const clean = (value: unknown, depth: number): unknown => {
    if (typeof value === 'string') {
      if (!HINT_HANDOFF_MARKER.test(value)) return value
      const hash = value.indexOf('#')
      const kept = hash === -1 ? value : value.slice(0, hash)
      return HINT_HANDOFF_MARKER.test(kept) ? undefined : kept
    }
    if (!value || typeof value !== 'object' || depth > 6) return value
    if (Array.isArray(value)) return value.map((item) => clean(item, depth + 1))
    // Dates (PostHog sets event.timestamp to one), Maps and other class
    // instances have no own data to walk; they pass through as they are.
    const proto = Object.getPrototypeOf(value)
    if (proto !== Object.prototype && proto !== null) return value
    const copy: Record<string, unknown> = {}
    for (const [key, item] of Object.entries(value)) {
      const cleaned = clean(item, depth + 1)
      if (cleaned !== undefined || item === undefined) copy[key] = cleaned
    }
    return copy
  }
  return clean(event, 0) as T
}

type Importer = () => Promise<{ default: PostHog }>
let importPostHog: Importer = () => import('posthog-js')

function flush(ready: PostHog) {
  while (queue.length > 0 && allowedIdentity()) {
    const task = queue.shift()!
    try {
      task(ready)
    } catch {
      // Analytics must never break the app.
    }
  }
}

export function loadPostHog(): Promise<PostHog | null> {
  if (!isPostHogEnabled || !allowedIdentity()) return Promise.resolve(null)
  if (client) return Promise.resolve(client)
  if (!loading) {
    loading = importPostHog()
      .then(({ default: posthog }) => {
        // A switch can finish while the dynamic import is in flight.
        if (!allowedIdentity()) {
          loading = null
          scheduled = false
          return null
        }
        posthog.init(POSTHOG_KEY, {
          api_host: POSTHOG_HOST,
          before_send: (event) => (event && allowedIdentity() ? withoutHintHandoff(event) : null),
          // Don't leave a batch waiting to be sent from another school.
          request_batching: false,
          capture_pageview: false,
          autocapture: false,
          // Keep replay disabled until applyIdentity() runs so shared browsers
          // never attribute snapshots to a prior user's persisted distinct_id.
          disable_session_recording: true,
          session_recording: {
            maskAllInputs: true,
            maskTextSelector: '*',
          },
          loaded: (ph) => {
            if (import.meta.env.DEV) ph.opt_out_capturing()
          },
        })
        client = posthog
        applyIdentity(posthog)
        flush(posthog)
        return posthog
      })
      .catch(() => {
        // Blocked by an extension or offline: drop queued calls and allow a later retry.
        queue.length = 0
        loading = null
        scheduled = false
        return null
      })
  }
  return loading
}

function scheduleLoad() {
  if (scheduled) return
  scheduled = true
  const start = () => { scheduled = false; void loadPostHog() }
  if ('requestIdleCallback' in window) {
    window.requestIdleCallback(start, { timeout: IDLE_TIMEOUT_MS })
  } else {
    globalThis.setTimeout(start, 1)
  }
}

export function isPostHogLoaded() {
  return client !== null
}

/** Run `task` with the PostHog client once it is loaded. No-op when analytics is disabled. */
export function withPostHog(task: PostHogTask, expectedViewerId?: string): boolean {
  if (departingViewer) return false
  if (expectedViewerId && (identity?.kind !== 'user' || identity.id !== expectedViewerId)) return false
  if (!isPostHogEnabled || !allowedIdentity()) return false
  if (client) {
    try {
      task(client)
    } catch {
      // Analytics must never break the app.
    }
    return true
  }
  if (queue.length >= MAX_QUEUED_ANALYTICS_CALLS) queue.shift()
  queue.push(task)
  scheduleLoad()
  return true
}

/** Test hooks. */
export const __testing = {
  reset(importer?: Importer) {
    client = null
    loading = null
    scheduled = false
    queue.length = 0
    destinationAllowed = true
    sessionIdentity = null
    departingViewer = null
    identity = null
    appliedIdentityKey = null
    recordingStarted = false
    importPostHog = importer || (() => import('posthog-js'))
  },
  queued: () => queue.length,
}
