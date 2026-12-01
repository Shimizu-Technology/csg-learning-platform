import { useSyncExternalStore } from 'react'
import { resolveTimeZone, schoolTimeLabel } from './schoolTime'

export interface MaintenanceState {
  active: boolean
  message: string | null
  endsAt: string | null
  retryAfter: number | null
}

export const DEFAULT_MAINTENANCE_MESSAGE =
  "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes right now."

const INACTIVE_STATE: MaintenanceState = Object.freeze({
  active: false,
  message: null,
  endsAt: null,
  retryAfter: null,
})

let currentState: MaintenanceState = INACTIVE_STATE
const listeners = new Set<() => void>()
let pendingRefresh: Promise<MaintenanceState> | null = null
let lastRefreshAt = 0

function emit() {
  listeners.forEach((listener) => listener())
}

function sameState(a: MaintenanceState, b: MaintenanceState) {
  return (
    a.active === b.active &&
    a.message === b.message &&
    a.endsAt === b.endsAt &&
    a.retryAfter === b.retryAfter
  )
}

export function getMaintenanceState(): MaintenanceState {
  return currentState
}

export function setMaintenanceState(next: Partial<MaintenanceState> & { active: boolean }) {
  const normalized: MaintenanceState = next.active
    ? {
        active: true,
        message: typeof next.message === 'string' && next.message.trim() ? next.message.trim() : DEFAULT_MAINTENANCE_MESSAGE,
        endsAt: typeof next.endsAt === 'string' && next.endsAt.trim() ? next.endsAt.trim() : null,
        retryAfter: typeof next.retryAfter === 'number' && Number.isFinite(next.retryAfter) && next.retryAfter > 0 ? next.retryAfter : null,
      }
    : INACTIVE_STATE
  if (sameState(currentState, normalized)) return
  currentState = Object.freeze(normalized)
  emit()
}

export function clearMaintenanceState() {
  if (!currentState.active) return
  currentState = INACTIVE_STATE
  emit()
}

export function resetMaintenanceStateForTests() {
  currentState = INACTIVE_STATE
  pendingRefresh = null
  lastRefreshAt = 0
  emit()
}

export function subscribeMaintenance(listener: () => void) {
  listeners.add(listener)
  return () => {
    listeners.delete(listener)
  }
}

export function useMaintenanceMode(): MaintenanceState {
  return useSyncExternalStore(subscribeMaintenance, getMaintenanceState, () => INACTIVE_STATE)
}

export function isMaintenanceErrorBody(errorBody: unknown, status?: number): errorBody is {
  error: 'maintenance'
  message?: string
  retry_after?: number
  ends_at?: string | null
} {
  if (status !== undefined && status !== 503) return false
  if (!errorBody || typeof errorBody !== 'object') return false
  return (errorBody as { error?: unknown }).error === 'maintenance'
}

export function formatMaintenanceUntil(endsAt: string | null | undefined, viewerZone?: string | null): string | null {
  if (!endsAt) return null
  const instant = new Date(endsAt)
  if (!Number.isFinite(instant.getTime())) return null
  const resolved = resolveTimeZone(viewerZone)
  const timeText = new Intl.DateTimeFormat('en-US', {
    timeZone: resolved,
    hour: 'numeric',
    minute: '2-digit',
  }).format(instant)
  const zoneLabel = schoolTimeLabel(instant, resolved)
  return zoneLabel ? `${timeText} ${zoneLabel}` : timeText
}

export function formatMaintenanceMessage(
  state: Pick<MaintenanceState, 'message' | 'endsAt'>,
  viewerZone?: string | null,
): string {
  const until = formatMaintenanceUntil(state.endsAt, viewerZone)
  if (until) {
    return `We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes until about ${until}.`
  }
  return state.message?.trim() || DEFAULT_MAINTENANCE_MESSAGE
}

export function maintenanceMessageFromBody(
  errorBody: { message?: unknown; ends_at?: unknown },
  viewerZone?: string | null,
): string {
  const message = typeof errorBody.message === 'string' && errorBody.message.trim()
    ? errorBody.message.trim()
    : DEFAULT_MAINTENANCE_MESSAGE
  const endsAt = typeof errorBody.ends_at === 'string' && errorBody.ends_at.trim()
    ? errorBody.ends_at.trim()
    : null
  return formatMaintenanceMessage({ message, endsAt }, viewerZone)
}

export function refreshMaintenanceStatus(
  fetcher: () => Promise<{ data: { active: boolean; message: string | null; ends_at: string | null; retry_after: number | null } | null }>,
  { minIntervalMs = 5_000, force = false } = {},
): Promise<MaintenanceState> {
  const now = Date.now()
  if (!force && pendingRefresh) return pendingRefresh
  if (!force && now - lastRefreshAt < minIntervalMs) return Promise.resolve(currentState)

  lastRefreshAt = now
  const request = fetcher()
    .then((response) => {
      if (response.data) {
        if (response.data.active) {
          setMaintenanceState({
            active: true,
            message: response.data.message,
            endsAt: response.data.ends_at,
            retryAfter: response.data.retry_after,
          })
        } else {
          clearMaintenanceState()
        }
      }
      return currentState
    })
    .catch(() => currentState)
    .finally(() => {
      if (pendingRefresh === request) pendingRefresh = null
    })
  pendingRefresh = request
  return request
}
