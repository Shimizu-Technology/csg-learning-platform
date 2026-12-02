import { useSyncExternalStore } from 'react';
import { resolveTimeZone, schoolTimeLabel } from './school-time';

export interface MaintenanceState {
  active: boolean;
  message: string | null;
  endsAt: string | null;
  retryAfter: number | null;
}

export function maintenanceRetryAfterSeconds(header: string | null | undefined, fallback: number | undefined): number | undefined {
  const value = header?.trim();
  const seconds = value && /^\d+$/.test(value) ? Number(value) : (Date.parse(value ?? '') - Date.now()) / 1_000;
  if (Number.isFinite(seconds)) return Math.max(0, seconds);
  return typeof fallback === 'number' && Number.isFinite(fallback) && fallback >= 0 ? fallback : undefined;
}

export function maintenanceRetryDelayMs(retryAfter: number | null | undefined): number {
  return Math.min(60_000, Math.max(30_000, (retryAfter ?? 30) * 1_000));
}

export const DEFAULT_MAINTENANCE_MESSAGE =
  "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes right now.";

const INACTIVE_STATE: MaintenanceState = Object.freeze({
  active: false,
  message: null,
  endsAt: null,
  retryAfter: null,
});

let currentState: MaintenanceState = INACTIVE_STATE;
let maintenanceExempt = false;
let observationEpoch = 0;
const listeners = new Set<() => void>();

function emit() {
  listeners.forEach((listener) => listener());
}

function sameState(a: MaintenanceState, b: MaintenanceState) {
  return (
    a.active === b.active
    && a.message === b.message
    && a.endsAt === b.endsAt
    && a.retryAfter === b.retryAfter
  );
}

export function getMaintenanceState(): MaintenanceState {
  return currentState;
}

export function getMaintenanceEpoch(): number {
  return observationEpoch;
}

export function setMaintenanceExempt(exempt: boolean) {
  if (maintenanceExempt === exempt) return;
  maintenanceExempt = exempt;
  emit();
}

export function isMaintenanceWritePaused(): boolean {
  return currentState.active && !maintenanceExempt;
}

export function setMaintenanceState(next: Partial<MaintenanceState> & { active: boolean }) {
  const normalized: MaintenanceState = next.active
    ? {
        active: true,
        message: typeof next.message === 'string' && next.message.trim() ? next.message.trim() : DEFAULT_MAINTENANCE_MESSAGE,
        endsAt: typeof next.endsAt === 'string' && next.endsAt.trim() ? next.endsAt.trim() : null,
        retryAfter: typeof next.retryAfter === 'number' && Number.isFinite(next.retryAfter) && next.retryAfter > 0 ? next.retryAfter : null,
      }
    : INACTIVE_STATE;
  if (normalized.active) {
    observationEpoch += 1;
  }
  if (sameState(currentState, normalized)) return;
  if (!normalized.active) {
    observationEpoch += 1;
  }
  currentState = Object.freeze(normalized);
  emit();
}

export function setMaintenanceStateIfEpoch(
  expectedEpoch: number,
  next: Partial<MaintenanceState> & { active: boolean },
): boolean {
  if (observationEpoch !== expectedEpoch) return false;
  setMaintenanceState(next);
  return true;
}

export function clearMaintenanceState() {
  if (!currentState.active) return;
  observationEpoch += 1;
  currentState = INACTIVE_STATE;
  emit();
}

export function clearMaintenanceStateIfEpoch(expectedEpoch: number): boolean {
  if (observationEpoch !== expectedEpoch) return false;
  clearMaintenanceState();
  return true;
}

export function recordActiveMaintenanceHeader(expectedEpoch?: number): boolean {
  if (expectedEpoch !== undefined && observationEpoch !== expectedEpoch) return false;
  if (currentState.active) {
    observationEpoch += 1;
    return false;
  }
  setMaintenanceState({
    active: true,
    message: DEFAULT_MAINTENANCE_MESSAGE,
    endsAt: null,
    retryAfter: null,
  });
  return true;
}

export function resetMaintenanceStateForTests() {
  currentState = INACTIVE_STATE;
  maintenanceExempt = false;
  observationEpoch = 0;
  emit();
}

export function subscribeMaintenance(listener: () => void) {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

export function useMaintenanceMode(): MaintenanceState {
  return useSyncExternalStore(subscribeMaintenance, getMaintenanceState, () => INACTIVE_STATE);
}

export function isMaintenanceErrorPayload(payload: unknown, status?: number): payload is {
  error: 'maintenance';
  message?: string;
  retry_after?: number;
  ends_at?: string | null;
} {
  if (status !== undefined && status !== 503) return false;
  if (!payload || typeof payload !== 'object') return false;
  return (payload as { error?: unknown }).error === 'maintenance';
}

export function formatMaintenanceUntil(endsAt: string | null | undefined, viewerZone?: string | null): string | null {
  if (!endsAt) return null;
  const instant = new Date(endsAt);
  if (!Number.isFinite(instant.getTime())) return null;
  const resolved = resolveTimeZone(viewerZone);
  const timeText = new Intl.DateTimeFormat('en-US', {
    timeZone: resolved,
    hour: 'numeric',
    minute: '2-digit',
  }).format(instant);
  const zoneLabel = schoolTimeLabel(instant, resolved);
  return zoneLabel ? `${timeText} ${zoneLabel}` : timeText;
}

export function formatMaintenanceMessage(
  state: Pick<MaintenanceState, 'message' | 'endsAt'>,
  viewerZone?: string | null,
): string {
  const until = formatMaintenanceUntil(state.endsAt, viewerZone);
  if (until) {
    return `We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes until about ${until}.`;
  }
  return state.message?.trim() || DEFAULT_MAINTENANCE_MESSAGE;
}

export function maintenanceMessageFromPayload(
  payload: { message?: unknown; ends_at?: unknown },
  viewerZone?: string | null,
): string {
  const message = typeof payload.message === 'string' && payload.message.trim()
    ? payload.message.trim()
    : DEFAULT_MAINTENANCE_MESSAGE;
  const endsAt = typeof payload.ends_at === 'string' && payload.ends_at.trim()
    ? payload.ends_at.trim()
    : null;
  return formatMaintenanceMessage({ message, endsAt }, viewerZone);
}
