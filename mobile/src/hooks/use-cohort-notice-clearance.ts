import { createContext, useContext } from 'react';

/** Distance from the bottom edge that the floating cohort notice covers, or 0 while it is hidden. CohortProvider sets it. */
export const CohortNoticeClearance = createContext(0);

/** Kept apart from CohortProvider so root views (the update notice on the error fallback) can read it without the provider's imports. */
export function useCohortNoticeClearance() {
  return useContext(CohortNoticeClearance);
}
