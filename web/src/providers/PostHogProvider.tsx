import { useEffect, useLayoutEffect } from 'react'
import { useLocation } from 'react-router-dom'
import { useAuthContext } from '../contexts/AuthContext'
import { allowsPostHogDestination, isPublicCsgPage } from '../lib/posthogDestination'
import { isPostHogEnabled, setPostHogDestinationAllowed, setPostHogIdentity, withPostHog } from '../lib/posthogClient'

export { isPostHogEnabled }

/** Records a pageview per route change. PostHog itself loads lazily (see lib/posthogClient). */
export function PostHogPageView() {
  const location = useLocation()
  const { isLoading, isSignedIn, user, schoolSlug } = useAuthContext()
  const destinationAllowed = allowsPostHogDestination(location.search)
  const anonymous = destinationAllowed && !isLoading && !isSignedIn && !user && !schoolSlug
    && isPublicCsgPage(location.pathname)
  const signedInCsg = isSignedIn && !!user && schoolSlug === 'csg'
  const allowed = anonymous || (destinationAllowed && !isLoading && signedInCsg)

  useLayoutEffect(() => {
    // AuthProvider owns the signed-in CSG identity. Re-evaluate anonymous
    // access even on a fresh mount after navigating away from an error.
    if (!signedInCsg) setPostHogIdentity(anonymous ? { kind: 'anonymous' } : null)
    setPostHogDestinationAllowed(destinationAllowed)
  }, [anonymous, destinationAllowed, signedInCsg])

  useEffect(() => {
    if (!isPostHogEnabled || !allowed || location.pathname.startsWith('/certificates/')) return
    const url = `${window.location.origin}${location.pathname}`
    const pathname = location.pathname
    withPostHog((posthog) => {
      posthog.capture('$pageview', { $current_url: url, $pathname: pathname })
    })
  }, [allowed, location])

  return null
}
