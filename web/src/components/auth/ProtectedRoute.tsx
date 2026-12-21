import { mailtoHref } from '../../lib/mailto'
import { NoAccess } from '../shared/NoAccess'
import { brand } from '../../lib/brand'
import { requiresObserverAcknowledgement } from '../../lib/observerAcknowledgement'
import { handoffMemory, signInRedirectTarget } from '../../lib/hintHandoff'
import { Fragment, useEffect, useRef, useState } from 'react'
import { Navigate, Outlet, useLocation, useNavigate } from 'react-router-dom'
import { BookOpen, Loader2, LogOut, Mail, RefreshCw, WifiOff } from 'lucide-react'
import { useAuthContext } from '../../contexts/AuthContext'
import { LoadingSpinner } from '../shared/LoadingSpinner'
import { MessagesLoadingShell } from '../shared/MessagesLoadingShell'
import { EmptyState } from '../shared/EmptyState'
import { AnchorButton, Button, LinkButton } from '../ui/Button'
import { CommunityStandardsGate } from './CommunityStandardsGate'
import { ObserverAcknowledgementGate } from './ObserverAcknowledgementGate'
import { SchoolSelectionPage } from './SchoolPicker'
import { MaintenanceBanner } from '../shared/MaintenanceBanner'

// The platform owner's worrying-message alert and weekly review open at any
// school: the API serves only the owner, whatever school is selected. A
// school in their link (an older push or email) is dropped instead of
// switching schools or showing No access.
const SCHOOL_INDEPENDENT_PATH = /^\/hint-helper\/(?:alerts\/[1-9]\d*|review(?:\/[1-9]\d*)?)$/

interface ProtectedRouteProps {
  requiredRole?: 'admin' | 'instructor' | 'staff'
  children?: React.ReactNode
  noAccessElement?: React.ReactNode
}

export default function ProtectedRoute({ children, requiredRole, noAccessElement }: ProtectedRouteProps) {
  const { isSignedIn, isLoading, user, sessionError, sessionErrorCode, accessDenied, syncSession, signOut, schools, schoolSelectionRequired, schoolSlug, selectSchool } = useAuthContext()
  const location = useLocation()
  const navigate = useNavigate()
  const linkedSchool = new URLSearchParams(location.search).get('school_slug')
  const schoolIndependent = SCHOOL_INDEPENDENT_PATH.test(location.pathname)
  const requestedSchool = schoolIndependent ? null : linkedSchool
  const [failedLocation, setFailedLocation] = useState<string | null>(null)
  const switching = useRef(false)
  const canSwitch = !!requestedSchool && !!schools?.some((school) => school.slug === requestedSchool)
  // Flag-off sessions have no resolved school or selectable memberships.
  const legacySession = !!user && !schoolSlug && !schoolSelectionRequired && !schools?.length
  const destinationMatches = requestedSchool === schoolSlug || legacySession
  useEffect(() => {
    if (!isSignedIn || isLoading || accessDenied || !requestedSchool) return
    if (destinationMatches) {
      const params = new URLSearchParams(location.search)
      params.delete('school_slug')
      navigate({ pathname: location.pathname, search: params.toString(), hash: location.hash }, { replace: true, state: location.state })
      return
    }
    if (!canSwitch || !selectSchool || failedLocation === location.key || switching.current) return
    switching.current = true
    void selectSchool(requestedSchool).then((switched) => {
      if (!switched) setFailedLocation(location.key)
    }).catch(() => setFailedLocation(location.key)).finally(() => { switching.current = false })
  }, [isSignedIn, isLoading, accessDenied, requestedSchool, destinationMatches, canSwitch, selectSchool, failedLocation, location, navigate])
  useEffect(() => {
    if (!schoolIndependent || !linkedSchool) return
    const params = new URLSearchParams(location.search)
    params.delete('school_slug')
    navigate({ pathname: location.pathname, search: params.toString(), hash: location.hash }, { replace: true, state: location.state })
  }, [schoolIndependent, linkedSchool, location, navigate])
  // Hafa Code's attached code is for a learner's exercise. An account that
  // didn't load or an observer never reaches one, so it is dropped unread.
  const handoffUnusable = !isLoading && isSignedIn && !accessDenied && ((!user && !schoolSelectionRequired) || user?.role === 'observer')
  useEffect(() => { if (handoffUnusable) handoffMemory.discard() }, [handoffUnusable])
  const [retrying, setRetrying] = useState(false)
  const [signingOut, setSigningOut] = useState(false)

  const handleRetry = async () => {
    setRetrying(true)
    try {
      await syncSession()
    } finally {
      setRetrying(false)
    }
  }

  const handleSignOut = async () => {
    if (typeof signOut !== 'function') return
    setSigningOut(true)
    try {
      await signOut()
    } finally {
      setSigningOut(false)
    }
  }

  if (isLoading) {
    if (location.pathname.startsWith('/messages')) {
      return <MessagesLoadingShell />
    }

    return <LoadingSpinner message="Loading..." fullScreen={false} />
  }

  if (!isSignedIn || accessDenied) {
    return <Navigate to={`/sign-in?${new URLSearchParams({ redirect_url: signInRedirectTarget(location) })}`} replace />
  }

  if (requestedSchool && destinationMatches) return <LoadingSpinner message="Opening notification..." fullScreen={false} />

  if (requestedSchool && !destinationMatches && (user || schoolSelectionRequired)) {
    if (canSwitch && selectSchool && failedLocation !== location.key) return <LoadingSpinner message="Opening school..." fullScreen={false} />
    return <NoAccess />
  }

  if (schoolSelectionRequired && schools?.length) return <SchoolSelectionPage />

  if (!user) {
    const noCourse = sessionErrorCode === 'school_access_required'
    return (
      <div className="flex min-h-svh flex-col bg-surface-page">
        <MaintenanceBanner />
        <main className="flex flex-1 items-center justify-center px-4">
          <EmptyState
          headingLevel={1}
          icon={noCourse ? BookOpen : WifiOff}
          title={noCourse ? 'You’re not in a course yet' : 'Could not connect to your account'}
          description={noCourse ? 'Choose a course to start, or finish a checkout you already began. If your school invited you, sign in with the email on the invitation.' : sessionError || `We could not load your ${brand.schoolAbbreviation} account yet. Check your connection and try again.`}
          action={
            <>
              {noCourse && <LinkButton to="/courses">See courses</LinkButton>}
              <Button variant={noCourse ? 'secondary' : undefined} onClick={() => void handleRetry()} disabled={retrying || signingOut}>
                {retrying ? <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" /> : <RefreshCw className="h-4 w-4" aria-hidden="true" />}
                {retrying ? 'Trying...' : noCourse ? 'Check again' : 'Try again'}
              </Button>
              <Button variant="secondary" onClick={() => void handleSignOut()} disabled={retrying || signingOut}>
                {signingOut ? <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" /> : <LogOut className="h-4 w-4" aria-hidden="true" />}
                {signingOut ? 'Signing out…' : 'Sign out'}
              </Button>
              <AnchorButton
                variant="quiet"
                href={mailtoHref(brand.supportEmail, `${brand.productName} account connection help`)}
              >
                <Mail className="h-4 w-4" aria-hidden="true" />
                Contact support
              </AnchorButton>
            </>
          }
          />
        </main>
      </div>
    )
  }

  const acknowledgement = user.observer_acknowledgement
  if (requiresObserverAcknowledgement(user)) {
    return (
      <ObserverAcknowledgementGate
        key={`${user.id}:${schoolSlug}:${acknowledgement?.version}`}
        acknowledgement={acknowledgement}
        accountEmail={user.email}
        canSwitchSchools={Boolean(schools && schools.length > 1)}
        onSignOut={handleSignOut}
        refresh={syncSession}
      />
    )
  }

  if (user.community_policy && !user.community_policy.accepted) {
    return (
      <CommunityStandardsGate
        key={schoolSlug}
        version={user.community_policy.version}
        accountEmail={user.email}
        onSignOut={handleSignOut}
        onAccepted={syncSession}
      />
    )
  }

  if (requiredRole && user) {
    const hasAccess =
      requiredRole === 'staff' ? user.is_staff :
      requiredRole === 'admin' ? user.is_admin :
      user.role === requiredRole

    if (!hasAccess) {
      return <>{noAccessElement ?? <NoAccess />}</>
    }
  }

  // Keyed by viewer: switching accounts in place remounts every viewer-scoped editor and draft.
  const sessionKey = schoolSlug ? `${user.id}:${schoolSlug}` : user.id
  return children ? <Fragment key={sessionKey}>{children}</Fragment> : <Outlet key={sessionKey} />
}
