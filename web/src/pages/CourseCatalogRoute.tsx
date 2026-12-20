import { useAuth } from '@clerk/clerk-react'
import { CourseCatalog } from './CourseCatalog'

/**
 * Starts the page over when the signed-in account changes, so a checkout that
 * one account opened can't answer, or show its purchases, to the next.
 */
export function CourseCatalogRoute() {
  const { userId } = useAuth()
  return <CourseCatalog key={userId ?? 'signed-out'} />
}
