import { useEffect, useLayoutEffect } from 'react'
import { useLocation } from 'react-router-dom'
import { useAuthContext } from '../contexts/AuthContext'
import { CSG_LEARN_HOST, surfaceForPath } from '../lib/brand'
import { safeInternalReturnPath } from '../lib/routes'
import { readSchoolInvitation } from '../lib/schoolInvitation'
import { isPostHogEnabled, setPostHogDestinationAllowed, setPostHogIdentity, withPostHog } from '../lib/posthogClient'

export { isPostHogEnabled }

function allowsDestination(search: string) {
  if (readSchoolInvitation()) return false
  const params = new URLSearchParams(search)
  const destinations = [params]
  for (const key of ['redirect_url', 'redirect']) {
    for (const value of params.getAll(key)) {
      const path = safeInternalReturnPath(value, '')
      if (path) destinations.push(new URL(path, window.location.origin).searchParams)
    }
  }
  return destinations.every(target => target.getAll('school_slug').every(slug => slug === 'csg'))
}

function isPublicCsgPage(pathname: string) {
  return window.location.hostname === CSG_LEARN_HOST && surfaceForPath(pathname) === 'public'
}

/** Records a pageview per route change. PostHog itself loads lazily (see lib/posthogClient). */
export function PostHogPageView() {
  const location = useLocation()
  const { isLoading, isSignedIn, user, schoolSlug } = useAuthContext()
  const destinationAllowed = allowsDestination(location.search)
  const anonymous = destinationAllowed && !isLoading && !isSignedIn && !user && !schoolSlug
    && isPublicCsgPage(location.pathname)
  const signedInCsg = isSignedIn && !!user && schoolSlug === 'csg'
  const allowed = anonymous || (destinationAllowed && !isLoading && signedInCsg)

  useLayoutEffect(() => {
    // AuthProvider owns the signed-in CSG identity. Re-evaluate anonymous
    // access even on a fresh mount after navigating away from an error.
    if (!signedInCsg) setPostHogIdentity(anonymous ? { kind: 'anonymous' } : null)
    setPostHogDestinationAllowed(destinationAllowed)

    // Error boundaries unmount the route before reporting the exception.
    // Keep the signed-out session only if the live URL is still eligible:
    // navigation can fail before the destination's effects ever run.
    return () => {
      if (anonymous && (!isPublicCsgPage(window.location.pathname) || !allowsDestination(window.location.search))) {
        setPostHogIdentity(null)
      }
    }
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
