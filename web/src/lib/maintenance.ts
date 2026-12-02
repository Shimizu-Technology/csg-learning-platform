import { useSyncExternalStore } from 'react'
import { resolveTimeZone, schoolTimeLabel } from './schoolTime'

export interface MaintenanceState {
  active: boolean
  message: string | null
  endsAt: string | null
  retryAfter: number | null
}

export function maintenanceRetryAfterSeconds(header: string | null | undefined, fallback: number | undefined): number | undefined {
  const value = header?.trim()
  const seconds = value && /^\d+$/.test(value) ? Number(value) : (Date.parse(value ?? '') - Date.now()) / 1_000
  if (Number.isFinite(seconds)) return Math.max(0, seconds)
  return typeof fallback === 'number' && Number.isFinite(fallback) && fallback >= 0 ? fallback : undefined
}

export function maintenanceRetryDelayMs(retryAfter: number | null | undefined): number {
  return Math.min(60_000, Math.max(30_000, (retryAfter ?? 30) * 1_000))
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
let maintenanceExempt = false
let observationEpoch = 0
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

export function getMaintenanceEpoch(): number {
  return observationEpoch
}

export function setMaintenanceExempt(exempt: boolean) {
  const normalized = Boolean(exempt)
  if (maintenanceExempt === normalized) return
  maintenanceExempt = normalized
  emit()
}

export function isMaintenanceWritePaused(exemptOverride?: boolean): boolean {
  return currentState.active && !(exemptOverride ?? maintenanceExempt)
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
  if (normalized.active) {
    observationEpoch += 1
  }
  if (sameState(currentState, normalized)) return
  if (!normalized.active) {
    observationEpoch += 1
  }
  currentState = Object.freeze(normalized)
  emit()
}

export function clearMaintenanceState() {
  if (!currentState.active) return
  observationEpoch += 1
  currentState = INACTIVE_STATE
  emit()
}

export function clearMaintenanceStateIfEpoch(expectedEpoch: number) {
  if (observationEpoch !== expectedEpoch) return
  clearMaintenanceState()
}

export function setMaintenanceStateIfEpoch(
  expectedEpoch: number,
  next: Partial<MaintenanceState> & { active: boolean },
): boolean {
  if (observationEpoch !== expectedEpoch) return false
  setMaintenanceState(next)
  return true
}

/**
 * Record an active `X-Maintenance-Mode: true` header observation.
 * Always advances the observation epoch so older in-flight inactive responses
 * cannot clear maintenance, while preserving any existing message/endsAt/retryAfter
 * details when maintenance is already active. When expectedEpoch is provided,
 * ignores stale observations from requests started before a newer state change.
 * Returns true when this observation transitioned maintenance from inactive to active.
 */
export function recordActiveMaintenanceHeader(expectedEpoch?: number): boolean {
  if (expectedEpoch !== undefined && observationEpoch !== expectedEpoch) return false
  if (currentState.active) {
    observationEpoch += 1
    return false
  }
  setMaintenanceState({
    active: true,
    message: DEFAULT_MAINTENANCE_MESSAGE,
    endsAt: null,
    retryAfter: null,
  })
  return true
}

export function resetMaintenanceStateForTests() {
  currentState = INACTIVE_STATE
  maintenanceExempt = false
  observationEpoch = 0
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

export function useMaintenanceWritePaused(exemptOverride?: boolean): boolean {
  return useSyncExternalStore(
    subscribeMaintenance,
    () => isMaintenanceWritePaused(exemptOverride),
    () => false,
  )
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
  const startedEpoch = observationEpoch
  const request = fetcher()
    .then((response) => {
      if (response.data) {
        if (response.data.active) {
          setMaintenanceStateIfEpoch(startedEpoch, {
            active: true,
            message: response.data.message,
            endsAt: response.data.ends_at,
            retryAfter: response.data.retry_after,
          })
        } else {
          clearMaintenanceStateIfEpoch(startedEpoch)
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
