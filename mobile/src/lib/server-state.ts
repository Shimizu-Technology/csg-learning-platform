import { QueryClient, type Query } from '@tanstack/react-query';

export const SERVER_CACHE_MAX_AGE = 7 * 24 * 60 * 60 * 1000;

const STAFF_AUTHORING_SEGMENTS = new Set(['staff-curricula', 'staff-curriculum', 'learning-objectives', 'rubrics']);

export function isStaffAuthoringQueryKey(queryKey: readonly unknown[]): boolean {
  return queryKey[0] === 'learning' && typeof queryKey[3] === 'string' && STAFF_AUTHORING_SEGMENTS.has(queryKey[3]);
}

function blockHasStaffOnlyFields(block: unknown): boolean {
  if (!block || typeof block !== 'object') return false;
  const candidate = block as Record<string, unknown>;
  if (Object.prototype.hasOwnProperty.call(candidate, 'solution')) return true;
  if (Object.prototype.hasOwnProperty.call(candidate, 's3_video_uploaded_by')) return true;
  const kc = candidate.knowledge_check;
  if (kc && typeof kc === 'object') {
    const check = kc as Record<string, unknown>;
    if (
      Object.prototype.hasOwnProperty.call(check, 'correct_option')
      || Object.prototype.hasOwnProperty.call(check, 'explanation')
      || Object.prototype.hasOwnProperty.call(check, 'learning_objective_id')
    ) {
      return true;
    }
  }
  return false;
}

export function containsStaffOnlyAuthoringFields(data: unknown): boolean {
  if (!data || typeof data !== 'object') return false;
  const payload = data as Record<string, unknown>;
  if (
    Object.prototype.hasOwnProperty.call(payload, 'block_activity')
    || Object.prototype.hasOwnProperty.call(payload, 'completion_impact')
    || Object.prototype.hasOwnProperty.call(payload, 'curriculum_copy_preview')
    || Object.prototype.hasOwnProperty.call(payload, 'active_policy')
  ) {
    return true;
  }
  if (blockHasStaffOnlyFields(payload.content_block)) return true;
  if (Array.isArray(payload.content_blocks) && payload.content_blocks.some(blockHasStaffOnlyFields)) return true;

  const lesson = payload.lesson as Record<string, unknown> | undefined;
  if (lesson && typeof lesson === 'object' && Array.isArray(lesson.content_blocks)) {
    if (lesson.content_blocks.some(blockHasStaffOnlyFields)) return true;
  }

  const mod = payload.module as Record<string, unknown> | undefined;
  if (mod && typeof mod === 'object' && Array.isArray(mod.lessons)) {
    for (const item of mod.lessons) {
      if (item && typeof item === 'object' && Array.isArray((item as Record<string, unknown>).content_blocks)) {
        if (((item as Record<string, unknown>).content_blocks as unknown[]).some(blockHasStaffOnlyFields)) return true;
      }
    }
  }

  const curriculum = payload.curriculum as Record<string, unknown> | undefined;
  if (curriculum && typeof curriculum === 'object' && Object.prototype.hasOwnProperty.call(curriculum, 'editing')) {
    return true;
  }

  return false;
}

export function createServerStateClient() {
  const queryClient = new QueryClient({
    defaultOptions: {
      queries: { staleTime: 60_000, gcTime: SERVER_CACHE_MAX_AGE, retry: 1, networkMode: 'offlineFirst' },
      mutations: { retry: false, networkMode: 'online' },
    },
  });
  queryClient.setQueryDefaults(['messaging'], { meta: { persist: false } });
  return queryClient;
}

export function shouldPersistServerQuery(query: Query) {
  // SQLite JSON cannot preserve a pending query's Promise. Keep completed
  // snapshots, including saved data after an offline refresh error, while
  // never persisting staff-only authoring fields, solutions, or answer keys.
  if (query.meta?.persist === false || query.state.status === 'pending' || query.state.data === undefined) {
    return false;
  }
  if (isStaffAuthoringQueryKey(query.queryKey)) return false;
  if (containsStaffOnlyAuthoringFields(query.state.data)) return false;
  return true;
}
