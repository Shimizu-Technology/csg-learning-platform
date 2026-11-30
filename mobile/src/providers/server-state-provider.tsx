import { onWebHandoffClosed } from '@/lib/external-links';
import { QueryClientProvider } from '@tanstack/react-query';
import { PersistQueryClientProvider } from '@tanstack/react-query-persist-client';
import type { PropsWithChildren } from 'react';
import { useEffect, useMemo, useState } from 'react';

import { createLearningPersister } from '@/lib/learning-cache';
import { isImplicitCsgScope, resolveSchoolScope, type SchoolScope } from '@/lib/school-context';
import { createServerStateClient, SERVER_CACHE_MAX_AGE, shouldPersistScopedServerQuery, shouldPersistServerQuery } from '@/lib/server-state';
import { useCsgAuth } from '@/providers/auth-provider';
import { useSession } from '@/providers/session-provider';

// Retain offline reading across capability rollout; missing capabilities are read-only
// until the lesson query refreshes. Never infer write permission from cached content.
const CACHE_BUSTER = 'csg-learning-v1';

export function ServerStateProvider({ children }: PropsWithChildren) {
  const { user, schoolScope: sessionSchoolScope } = useSession();
  const { demo } = useCsgAuth();
  if (!user) return <AnonymousServerState>{children}</AnonymousServerState>;
  const schoolScope = resolveSchoolScope(sessionSchoolScope);
  const effectiveRole = user.role || 'student';
  return (
    <UserServerState
      key={`${user.id}:${schoolScope}:${effectiveRole}:${demo ? 'demo' : 'live'}`}
      effectiveRole={effectiveRole}
      persist={!demo}
      schoolScope={schoolScope}
      userId={user.id}
    >
      {children}
    </UserServerState>
  );
}

function clearClientOnUnmount(queryClient: ReturnType<typeof createServerStateClient>) {
  // Defer cleanup until after React runs PersistQueryClientProvider's unmount
  // cleanup (unsubscribe). Calling queryClient.clear() synchronously in the
  // parent effect fires the persister subscription and overwrites SQLite with
  // an empty query list.
  queueMicrotask(() => {
    const queries = queryClient.getQueryCache().getAll();
    queryClient.clear();
    queries.forEach((query) => { query.destroy(); });
  });
}

function AnonymousServerState({ children }: PropsWithChildren) {
  const [queryClient] = useState(createServerStateClient);
  useEffect(() => () => { clearClientOnUnmount(queryClient); }, [queryClient]);
  return <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>;
}

function UserServerState({
  children,
  effectiveRole,
  persist,
  schoolScope,
  userId,
}: PropsWithChildren<{ effectiveRole: string; persist: boolean; schoolScope: SchoolScope; userId: number }>) {
  const [queryClient] = useState(createServerStateClient);
  useEffect(() => () => { clearClientOnUnmount(queryClient); }, [queryClient]);
  useEffect(() => onWebHandoffClosed(() => { void queryClient.invalidateQueries(); }), [queryClient]);
  const persister = useMemo(
    () => createLearningPersister(userId, schoolScope, effectiveRole),
    [effectiveRole, schoolScope, userId],
  );
  if (!persist) return <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>;
  return (
    <PersistQueryClientProvider
      client={queryClient}
      persistOptions={{
        persister,
        buster: CACHE_BUSTER,
        maxAge: SERVER_CACHE_MAX_AGE,
        dehydrateOptions: {
          shouldDehydrateQuery: isImplicitCsgScope(schoolScope) ? shouldPersistServerQuery : shouldPersistScopedServerQuery,
        },
      }}
    >
      {children}
    </PersistQueryClientProvider>
  );
}
