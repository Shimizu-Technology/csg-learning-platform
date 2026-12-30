import { useEffect, useLayoutEffect } from 'react'
import { useLocation } from 'react-router-dom'
import { useAuthContext } from '../contexts/AuthContext'
import { surfaceForPath } from '../lib/brand'
import { readSchoolInvitation } from '../lib/schoolInvitation'
import { isPostHogEnabled, setPostHogIdentity, withPostHog } from '../lib/posthogClient'

export { isPostHogEnabled }

/** Records a pageview per route change. PostHog itself loads lazily (see lib/posthogClient). */
export function PostHogPageView() {
  const location = useLocation()
  const { isLoading, isSignedIn, user, schoolSlug } = useAuthContext()
  const anonymous = !isLoading && !isSignedIn && !user && !schoolSlug
    && window.location.hostname === 'learn.codeschoolofguam.com'
    && surfaceForPath(location.pathname) === 'public'
    && !readSchoolInvitation()
  const destination = new URLSearchParams(location.search).get('school_slug')
  const allowed = (!destination || destination === 'csg')
    && (anonymous || (!isLoading && isSignedIn && !!user && schoolSlug === 'csg'))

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
