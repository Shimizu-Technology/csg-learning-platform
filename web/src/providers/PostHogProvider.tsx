import { useEffect, useLayoutEffect } from 'react'
import { useLocation } from 'react-router-dom'
import { useAuthContext } from '../contexts/AuthContext'
import { CSG_LEARN_HOST, surfaceForPath } from '../lib/brand'
import { safeInternalReturnPath } from '../lib/routes'
import { readSchoolInvitation } from '../lib/schoolInvitation'
import { isPostHogEnabled, setPostHogDestinationAllowed, setPostHogIdentity, withPostHog } from '../lib/posthogClient'

export { isPostHogEnabled }

function allowsDestination(search: string) {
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

/** Records a pageview per route change. PostHog itself loads lazily (see lib/posthogClient). */
export function PostHogPageView() {
  const location = useLocation()
  const { isLoading, isSignedIn, user, schoolSlug } = useAuthContext()
  const destinationAllowed = allowsDestination(location.search) && !readSchoolInvitation()
  const anonymous = destinationAllowed && !isLoading && !isSignedIn && !user && !schoolSlug
    && window.location.hostname === CSG_LEARN_HOST
    && surfaceForPath(location.pathname) === 'public'
  const allowed = destinationAllowed
    && (anonymous || (!isLoading && isSignedIn && !!user && schoolSlug === 'csg'))

  useLayoutEffect(() => {
    setPostHogDestinationAllowed(destinationAllowed)
  }, [destinationAllowed])

  useLayoutEffect(() => {
    if (!anonymous) return
    setPostHogIdentity({ kind: 'anonymous' })
    return () => setPostHogIdentity(null)
  }, [anonymous])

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
