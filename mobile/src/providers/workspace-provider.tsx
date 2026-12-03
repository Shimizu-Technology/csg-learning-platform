import AsyncStorage from '@react-native-async-storage/async-storage';
import { createContext, type PropsWithChildren, useCallback, useContext, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';

import { demoWorkspaces } from '@/lib/demo-data';
import {
  legacyStorageKey,
  markScopedKeyCleared,
  markScopedKeyWritten,
  readWithLegacyFallback,
  resolveSchoolScope,
  scopedStorageKey,
  type SchoolScope,
} from '@/lib/school-context';
import type { WorkspaceSummary } from '@/lib/types';
import { resolveActiveWorkspaceId, workspaceIdForCohort } from '@/lib/workspaces';
import { useCsgAuth } from './auth-provider';
import { useCohort } from './cohort-provider';
import { useSession } from './session-provider';

interface WorkspaceValue {
  workspaces: WorkspaceSummary[];
  activeWorkspaceId: number | null;
  activeWorkspace: WorkspaceSummary | null;
  loading: boolean;
  error: string | null;
  refresh: () => Promise<WorkspaceSummary[] | undefined>;
  selectWorkspace: (workspaceId: number, workspaceList?: WorkspaceSummary[]) => Promise<void>;
}

const WorkspaceContext = createContext<WorkspaceValue | null>(null);

export function legacyWorkspaceCacheKey(userId: number) { return legacyStorageKey('workspaces', String(userId)); }
export function legacyActiveWorkspaceCacheKey(userId: number) { return legacyStorageKey('workspace.active', String(userId)); }
export function workspaceCacheKey(userId: number, school?: SchoolScope | null) { return scopedStorageKey('workspaces', String(userId), school); }
export function activeWorkspaceCacheKey(userId: number, school?: SchoolScope | null) { return scopedStorageKey('workspace.active', String(userId), school); }

export function WorkspaceProvider({ children }: PropsWithChildren) {
  const auth = useCsgAuth();
  const { api, user, schoolScope: sessionSchoolScope } = useSession();
  const schoolScope = resolveSchoolScope(sessionSchoolScope);
  const { selectedCohortId, selectCohort } = useCohort();
  const userId = user?.role === 'observer' ? null : user?.id ?? null;
  const contextIdentity = userId ? `${schoolScope}:${userId}` : null;
  const [workspaces, setWorkspaces] = useState<WorkspaceSummary[]>(auth.demo ? demoWorkspaces : []);
  const [activeWorkspaceId, setActiveWorkspaceId] = useState<number | null>(auth.demo ? demoWorkspaces[0]?.id ?? null : null);
  const [loading, setLoading] = useState(!auth.demo);
  const [error, setError] = useState<string | null>(null);
  const workspaceCountRef = useRef(workspaces.length);
  const activeContextKeyRef = useRef<string | null>(contextIdentity);
  const selectedCohortIdRef = useRef(selectedCohortId);
  const communityOverrideRef = useRef<{ workspaceId: number; cohortId: number | null } | null>(null);
  const lastAppliedCohortWorkspaceRef = useRef<string | null | undefined>(undefined);
  const persistenceGenerationRef = useRef(0);
  const pendingWorkspaceSelectionRef = useRef<object | null>(null);
  const persistenceQueueRef = useRef<Promise<void>>(Promise.resolve());
  useLayoutEffect(() => {
    selectedCohortIdRef.current = selectedCohortId;
  }, [selectedCohortId]);
  useEffect(() => {
    workspaceCountRef.current = workspaces.length;
  }, [workspaces.length]);

  const persistWorkspaceSelection = useCallback(async (workspaceId: number | null, isCurrent: () => boolean) => {
    if (!userId) return false;
    const generation = ++persistenceGenerationRef.current;
    let applied = false;
    const operation = persistenceQueueRef.current.catch(() => undefined).then(async () => {
      if (generation !== persistenceGenerationRef.current || !isCurrent()) return;
      const key = activeWorkspaceCacheKey(userId, schoolScope);
      const legacyKey = legacyActiveWorkspaceCacheKey(userId);
      markScopedKeyWritten(key);
      if (workspaceId === null) {
        await AsyncStorage.removeItem(key);
        await markScopedKeyCleared(key, legacyKey, userId, schoolScope);
      } else {
        await AsyncStorage.setItem(key, String(workspaceId));
      }
      if (generation !== persistenceGenerationRef.current || !isCurrent()) return;
      applied = true;
    });
    persistenceQueueRef.current = operation.catch(() => undefined);
    await operation;
    return applied;
  }, [schoolScope, userId]);

  const resolveCurrentWorkspace = useCallback((nextWorkspaces: WorkspaceSummary[], storedId: number | null) => {
    const cohortId = selectedCohortIdRef.current;
    const cohortWorkspaceId = workspaceIdForCohort(nextWorkspaces, cohortId);
    const override = communityOverrideRef.current;
    const accessibleOverride = override && nextWorkspaces.some((workspace) => workspace.id === override.workspaceId && workspace.workspace_type === 'community')
      ? override
      : null;
    if (override && !accessibleOverride) communityOverrideRef.current = null;
    if (cohortWorkspaceId && accessibleOverride?.cohortId !== cohortId) {
      communityOverrideRef.current = null;
      return cohortWorkspaceId;
    }
    if (accessibleOverride) {
      if (!cohortWorkspaceId && accessibleOverride.cohortId !== cohortId) {
        accessibleOverride.cohortId = cohortId;
      }
      return accessibleOverride.workspaceId;
    }
    return cohortId === null ? resolveActiveWorkspaceId(nextWorkspaces, storedId) : cohortWorkspaceId;
  }, []);

  const refresh = useCallback(async () => {
    if (!userId) {
      setWorkspaces([]);
      setActiveWorkspaceId(null);
      setLoading(false);
      return;
    }
    // Only block the screen while a user has no workspace data yet. Subsequent
    // refreshes retain the current workspace and update it in place.
    setLoading(workspaceCountRef.current === 0);
    const listKey = workspaceCacheKey(userId, schoolScope);
    const legacyListKey = legacyWorkspaceCacheKey(userId);
    const activeKey = activeWorkspaceCacheKey(userId, schoolScope);
    const legacyActiveKey = legacyActiveWorkspaceCacheKey(userId);
    const isCurrentContext = () => activeContextKeyRef.current === contextIdentity;
    try {
      const nextWorkspaces = auth.demo ? demoWorkspaces : (await api.workspaces()).workspaces;
      if (!isCurrentContext()) return;
      const storedId = Number(await readWithLegacyFallback(activeKey, legacyActiveKey, userId, schoolScope, { shouldCommitCopy: isCurrentContext })) || null;
      if (!isCurrentContext()) return;
      const nextActiveId = resolveCurrentWorkspace(nextWorkspaces, storedId);
      setWorkspaces(nextWorkspaces);
      if (selectedCohortIdRef.current === null || communityOverrideRef.current) {
        setActiveWorkspaceId(nextActiveId);
      }
      setError(null);
      markScopedKeyWritten(listKey);
      await AsyncStorage.setItem(listKey, JSON.stringify(nextWorkspaces));
      return isCurrentContext() ? nextWorkspaces : undefined;
    } catch (requestError) {
      if (!isCurrentContext()) return;
      const [cachedList, cachedActive] = await Promise.all([
        readWithLegacyFallback(listKey, legacyListKey, userId, schoolScope, { shouldCommitCopy: isCurrentContext }),
        readWithLegacyFallback(activeKey, legacyActiveKey, userId, schoolScope, { shouldCommitCopy: isCurrentContext }),
      ]);
      if (!isCurrentContext()) return;
      if (cachedList) {
        try {
          const cachedWorkspaces = JSON.parse(cachedList) as WorkspaceSummary[];
          setWorkspaces(cachedWorkspaces);
          const cachedActiveId = resolveCurrentWorkspace(cachedWorkspaces, Number(cachedActive) || null);
          if (selectedCohortIdRef.current === null || communityOverrideRef.current) {
            setActiveWorkspaceId(cachedActiveId);
          }
        } catch {
          await AsyncStorage.multiRemove([listKey, activeKey]);
          setWorkspaces([]);
          setActiveWorkspaceId(null);
        }
      }
      setError((requestError as Error).message);
    } finally {
      if (isCurrentContext()) setLoading(false);
    }
  }, [api, auth.demo, contextIdentity, resolveCurrentWorkspace, schoolScope, userId]);

  useEffect(() => {
    if (activeContextKeyRef.current !== contextIdentity) {
      activeContextKeyRef.current = contextIdentity;
      persistenceGenerationRef.current += 1;
      communityOverrideRef.current = null;
      pendingWorkspaceSelectionRef.current = null;
      lastAppliedCohortWorkspaceRef.current = undefined;
      setWorkspaces(auth.demo ? demoWorkspaces : []);
      setActiveWorkspaceId(auth.demo ? demoWorkspaces[0]?.id ?? null : null);
      workspaceCountRef.current = auth.demo ? demoWorkspaces.length : 0;
    }
    const frame = requestAnimationFrame(() => void refresh());
    return () => cancelAnimationFrame(frame);
  }, [auth.demo, contextIdentity, refresh]);

  useEffect(() => {
    if (!userId) {
      lastAppliedCohortWorkspaceRef.current = undefined;
      return;
    }
    if (selectedCohortId === null) {
      lastAppliedCohortWorkspaceRef.current = null;
      return;
    }
    // An explicit destination may arrive in the same commit as the initial
    // workspace list. Do not let the old cohort's default supersede that write.
    if (pendingWorkspaceSelectionRef.current) return;
    const workspaceId = workspaceIdForCohort(workspaces, selectedCohortId);
    const override = communityOverrideRef.current;
    if (override && !workspaceId) {
      override.cohortId = selectedCohortId;
      return;
    }
    if (override?.cohortId === selectedCohortId) return;
    communityOverrideRef.current = null;
    const selectionKey = `${contextIdentity}:${selectedCohortId}:${workspaceId ?? 'none'}`;
    if (lastAppliedCohortWorkspaceRef.current === selectionKey) return;
    const isCurrent = () => activeContextKeyRef.current === contextIdentity && selectedCohortIdRef.current === selectedCohortId && communityOverrideRef.current === null;
    void persistWorkspaceSelection(workspaceId, isCurrent).then((applied) => {
      if (!applied) return;
      lastAppliedCohortWorkspaceRef.current = selectionKey;
      setActiveWorkspaceId(workspaceId);
    }).catch((storageError) => {
      if (isCurrent()) setError((storageError as Error).message);
    });
  }, [contextIdentity, persistWorkspaceSelection, selectedCohortId, userId, workspaces]);

  const selectWorkspace = useCallback(async (workspaceId: number, workspaceList = workspaces) => {
    const workspace = workspaceList.find((item) => item.id === workspaceId);
    if (!userId || !workspace || activeContextKeyRef.current !== contextIdentity) return;
    const selection = {};
    pendingWorkspaceSelectionRef.current = selection;
    const override = workspace.workspace_type === 'community'
      ? { workspaceId, cohortId: selectedCohortIdRef.current }
      : null;
    communityOverrideRef.current = override;
    const isCurrent = () => activeContextKeyRef.current === contextIdentity && pendingWorkspaceSelectionRef.current === selection && communityOverrideRef.current === override;
    try {
      const applied = await persistWorkspaceSelection(workspaceId, isCurrent);
      if (!applied) return;
      lastAppliedCohortWorkspaceRef.current = override ? `community:${workspaceId}` : null;
      setActiveWorkspaceId(workspaceId);
      if (workspace.cohort_id) await selectCohort(workspace.cohort_id);
    } catch (storageError) {
      if (isCurrent()) {
        if (override) communityOverrideRef.current = null;
        setError((storageError as Error).message);
      }
    } finally {
      if (pendingWorkspaceSelectionRef.current === selection) pendingWorkspaceSelectionRef.current = null;
    }
  }, [contextIdentity, persistWorkspaceSelection, selectCohort, userId, workspaces]);

  const activeWorkspace = useMemo(
    () => workspaces.find((workspace) => workspace.id === activeWorkspaceId) ?? null,
    [activeWorkspaceId, workspaces],
  );
  const value = useMemo(() => ({ workspaces, activeWorkspaceId, activeWorkspace, loading, error, refresh, selectWorkspace }), [workspaces, activeWorkspaceId, activeWorkspace, loading, error, refresh, selectWorkspace]);
  return <WorkspaceContext.Provider value={value}>{children}</WorkspaceContext.Provider>;
}

export function useWorkspace() {
  const value = useContext(WorkspaceContext);
  if (!value) throw new Error('useWorkspace must be used within WorkspaceProvider');
  return value;
}
