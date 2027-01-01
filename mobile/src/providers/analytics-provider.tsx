import { type PropsWithChildren, useLayoutEffect } from 'react';

import { setAnalyticsUser } from '@/lib/analytics';
import { useSession } from './session-provider';

export function AnalyticsProvider({ children }: PropsWithChildren) {
  const { user, school, schoolActivationOn, loading, schoolSelectionRequired } = useSession();
  // schoolScope defaults to CSG even while the session is unresolved.
  const allowed = schoolActivationOn && school?.slug === 'csg' && !loading && !schoolSelectionRequired;
  const id = allowed ? user?.id : undefined;
  const role = allowed ? user?.role : undefined;

  useLayoutEffect(() => {
    if (id == null || !role) return;
    setAnalyticsUser({ id, role });
    return () => setAnalyticsUser(null);
  }, [id, role]);

  return children;
}
