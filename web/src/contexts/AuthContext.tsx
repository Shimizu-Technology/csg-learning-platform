import { brand } from '../lib/brand'
import { useViewerTimeZone } from '../lib/useViewerTimeZone'
import { requiresObserverAcknowledgement } from '../lib/observerAcknowledgement'
import { configureSchoolTime, configureViewerTime } from '../lib/schoolTime'
import { applySchoolBrand, awaitSchoolBrandSession, isSchoolBrandPending, resetSchoolBrand, schoolBrandNeedsRecheck, SCHOOL_BRAND_HINT_KEY, useSchoolBrand } from '../lib/schoolBrand'
import { createContext, useContext, useEffect, useLayoutEffect, useState, useCallback, useRef } from 'react'
import type { ReactNode } from 'react'
import { useAuth, useUser } from '@clerk/clerk-react'
import { api, clearApiCache, clearApiCacheForAccount, setApiCacheScope, setApiSchoolSlug, setAuthTokenGetter } from '../lib/api'
import { isPostHogEnabled, releasePostHogViewer, setPostHogIdentity } from '../lib/posthogClient'
import { isAccessDeniedResponse } from '../lib/sessionAccess'
import { clearComposerStateFromWindow } from '../lib/messageComposerState'
import { peekController } from '../lib/peekController'
import { clearRecordRelatedCache } from '../lib/recordRelatedCache'
import { clearRecordSummaryCache } from '../lib/recordSummary'
import { clearRecordQueueCache } from '../lib/recordQueueCache'
import { clearRosters } from '../lib/recordQueue'
import { clearViewerLocalDrafts } from '../pages/admin/lessonEditor/localDraft'
import { clearPlaybackRate } from '../lib/playbackRate'
import { forgetAllGradingDrafts, setGradingDraftViewer } from '../lib/gradingDrafts'
import { resetRealtimeConnection } from '../lib/realtime'
import { setMaintenanceExempt } from '../lib/maintenance'
import { signOutViewer } from '../lib/signOutViewer'
import { applyServerEditorPreferences } from '../lib/editorPreferences'
import { readSchoolSelection, rememberSchoolSelection } from '../lib/schoolContext'
import { clearSchoolInvitation, readSchoolInvitation, type SchoolInvitation } from '../lib/schoolInvitation'
import { handoffMemory } from '../lib/hintHandoff'
import type { SelectableSchool, SessionEnrollment, User } from '../types/api'

type UserData = User

function identifyCsgUser(user: Pick<User, 'id' | 'role'>, enrollments: SessionEnrollment[]) {
  if (!isPostHogEnabled) return
  const activeCohortId = enrollments.find((enrollment) => enrollment.status === 'active')?.cohort.id
  setPostHogIdentity({
    kind: 'user',
    id: String(user.id),
    properties: { role: user.role, ...(activeCohortId ? { cohort_id: activeCohortId } : {}) },
  })
}

/** Peek-card summaries, related panels, record queues and remembered rosters are one viewer's facts: drop them, and any open card, when the account changes. */
function forgetViewerSummaries() {
  clearRecordSummaryCache()
  clearRecordRelatedCache()
  clearRecordQueueCache()
  clearRosters()
  peekController.close()
}

interface AuthContextType {
  deviceZone?: string
  updateTimeZone?: (zone: string | null, source: 'auto' | 'manual') => Promise<void>
  isSignedIn: boolean
  isLoading: boolean
  user: UserData | null
  schoolFeatures?: Record<string, boolean>
  schoolSlug?: string | null
  schools?: SelectableSchool[]
  schoolSelectionRequired?: boolean
  selectSchool?: (slug: string) => Promise<boolean>
  enrollments: SessionEnrollment[]
  sessionError: string | null
  schoolInviteNotice?: number
  sessionErrorCode?: string | null
  /** Sign-up is closed and this email isn't on file. */
  sessionSignupClosed?: boolean
  accessDenied: boolean
  syncSession: () => Promise<boolean>
  signOut?: () => Promise<void>
}

const AuthContext = createContext<AuthContextType>({
  isSignedIn: false,
  isLoading: true,
  user: null,
  enrollments: [],
  sessionError: null,
  sessionErrorCode: null,
  accessDenied: false,
  syncSession: async () => false,
})

export function useAuthContext() {
  return useContext(AuthContext)
}

function ClerkAuthProvider({ children }: { children: ReactNode }) {
  const { getToken, isLoaded, isSignedIn, userId, sessionId, signOut: clerkSignOut } = useAuth()
  const { user: clerkUser } = useUser()
  useSchoolBrand()
  const [user, setUser] = useState<UserData | null>(null)
  const [schools, setSchools] = useState<SelectableSchool[]>([])
  const [schoolSlug, setSchoolSlug] = useState<string | null>(null)
  const [schoolSelectionRequired, setSchoolSelectionRequired] = useState(false)
  const [schoolFeatures, setSchoolFeatures] = useState<Record<string, boolean>>({})
  const [enrollments, setEnrollments] = useState<SessionEnrollment[]>([])
  const [isLoading, setIsLoading] = useState(true)
  const [sessionError, setSessionError] = useState<string | null>(null)
  const [sessionErrorCode, setSessionErrorCode] = useState<string | null>(null)
  const [sessionSignupClosed, setSessionSignupClosed] = useState(false)
  const [schoolInviteNotice, setSchoolInviteNotice] = useState(0)
  const [accessDenied, setAccessDenied] = useState(false)
  const clerkUserId = isSignedIn ? userId ?? clerkUser?.id : null
  const clerkScopeRef = useRef<string | null>(null)
  const cacheScopeRef = useRef<string | null>(null)
  const applicationUserIdRef = useRef<number | null>(null)
  const sessionRequestRef = useRef<AbortController | null>(null)
  const inviteRequestRef = useRef<{
    account: string
    session: string | null | undefined
    invitation: SchoolInvitation
    result: ReturnType<typeof api.createSession>
  } | null>(null)

  const resolvedSchoolRef = useRef<string | null>(null)
  const selectorRef = useRef<string | null>(null)
  const switchingRef = useRef<symbol | null>(null)

  useEffect(() => {
    setAuthTokenGetter(async (forceRefresh = false, reportFailure = false) => {
      try {
        return await getToken({ skipCache: forceRefresh })
      } catch (error) {
        if (reportFailure) throw error
        return null
      }
    })
  }, [getToken])

  // On a full unmount the root error boundary can report one last error.
  // A Clerk account/session change must still revoke before child effects.
  const unmounting = useRef(false)
  useLayoutEffect(() => {
    unmounting.current = false
    return () => { unmounting.current = true }
  }, [])

  useLayoutEffect(() => {
    const scope = clerkUserId ? `clerk:${clerkUserId}` : null
    if (scope !== clerkScopeRef.current) {
      if (clerkScopeRef.current) {
        clearApiCacheForAccount(clerkScopeRef.current.slice('clerk:'.length))
        // Another account took over: nothing may show, or act for, the last one
        // while the new session loads.
        setUser(null)
        setEnrollments([])
        setSessionError(null)
        setSessionErrorCode(null)
        setSessionSignupClosed(false)
        setAccessDenied(false)
      }
      forgetViewerSummaries()
      clerkScopeRef.current = scope
      // Keep the legacy CSG key readable before the session resolves.
      cacheScopeRef.current = scope
      setApiCacheScope(scope)
    }
    resetRealtimeConnection()
    resolvedSchoolRef.current = null
    setApiSchoolSlug(null)
    selectorRef.current = clerkUserId ? readSchoolSelection(clerkUserId) : null
    switchingRef.current = null
    setSchoolSlug(null)
    setSchools([])
    setSchoolSelectionRequired(false)
    // A public error screen may have replaced the pageview component.
    // Revoke its anonymous session whenever Clerk leaves signed-out state.
    if (isSignedIn !== false) setPostHogIdentity(null)
    if (isSignedIn) {
      awaitSchoolBrandSession(clerkUserId)
      setIsLoading(true)
    }
    return () => {
      if (isSignedIn) {
        if (unmounting.current) releasePostHogViewer()
        else setPostHogIdentity(null)
      }
      sessionRequestRef.current?.abort()
      sessionRequestRef.current = null
    }
  }, [clerkUserId, isSignedIn, sessionId])

  // A loaded recorder snapshots the DOM synchronously. Only identify after
  // React has committed the school change and removed the previous school.
  const viewerId = user?.id
  const viewerRole = user?.role
  useLayoutEffect(() => {
    if (!isLoaded || !isSignedIn || isLoading || schoolSlug !== 'csg' || resolvedSchoolRef.current !== 'csg') return
    if (viewerId == null || !viewerRole || applicationUserIdRef.current !== viewerId) return
    identifyCsgUser({ id: viewerId, role: viewerRole }, enrollments)
  }, [isLoaded, isSignedIn, isLoading, schoolSlug, viewerId, viewerRole, enrollments])

  const runSessionSync = useCallback(async (clerkUserId: string, forceTokenRefresh: boolean, signal: AbortSignal, requestedSlug?: string, clerkSession?: string | null) => {
    try {
      const invitation = requestedSlug ? null : readSchoolInvitation()
      let schoolSlug = requestedSlug ?? invitation?.slug ?? selectorRef.current
      let res
      if (invitation) {
        let request = inviteRequestRef.current
        if (request?.account !== clerkUserId || request.session !== clerkSession ||
            request.invitation.slug !== invitation.slug || request.invitation.token !== invitation.token) {
          request = {
            account: clerkUserId, session: clerkSession, invitation,
            result: api.createSession({ forceTokenRefresh, schoolSlug: invitation.slug, schoolInvite: invitation.token }),
          }
          inviteRequestRef.current = request
        }
        try {
          res = await request.result
        } catch (error) {
          if (inviteRequestRef.current === request) inviteRequestRef.current = null
          throw error
        }
        if (signal.aborted) return false
        if (inviteRequestRef.current === request) inviteRequestRef.current = null
        if (res.data?.user || res.errorCode === 'school_invite_invalid' || isAccessDeniedResponse(res)) {
          clearSchoolInvitation(invitation)
        }
        if (res.errorCode === 'school_invite_invalid') {
          setSchoolInviteNotice((notice) => notice + 1)
          schoolSlug = selectorRef.current
          res = await api.createSession({ forceTokenRefresh, signal, schoolSlug })
        }
      } else {
        res = await api.createSession({ forceTokenRefresh, signal, ...(schoolSlug ? { schoolSlug } : {}) })
      }
      if (signal.aborted) return false
      if (res.status === 503 && res.errorCode === 'maintenance' && typeof api.getSession === 'function') {
        // Writes are paused for maintenance: fall back to the read-only session
        // endpoint so learners and staff can reload and keep reading lessons/messages
        // without losing browser-saved drafts.
        res = await api.getSession({ forceTokenRefresh, signal, ...(schoolSlug ? { schoolSlug } : {}) })
        if (signal.aborted) return false
      }
      if (!requestedSlug && schoolSlug && res.status === 403 && res.errorCode === 'school_access_required') {
        // A remembered membership may have been disabled or revoked.
        setPostHogIdentity(null)
        selectorRef.current = null
        rememberSchoolSelection(clerkUserId, null)
        res = await api.createSession({ forceTokenRefresh, schoolSlug: null, signal })
        if (signal.aborted) return false
        if (res.status === 503 && res.errorCode === 'maintenance' && typeof api.getSession === 'function') {
          res = await api.getSession({ forceTokenRefresh, schoolSlug: null, signal })
          if (signal.aborted) return false
        }
      }
      if (requestedSlug && !isAccessDeniedResponse(res) && (!res.data?.user || res.data.school?.slug !== requestedSlug)) {
        if (res.status === 403 && res.errorCode === 'school_access_required') {
          const fresh = await api.getMySchools()
          if (signal.aborted) return false
          setSchools((current) => fresh.data?.schools ?? current.filter((school) => school.slug !== requestedSlug))
        }
        throw new Error(res.error || 'This school is no longer available.')
      }
      if (res.data?.user) {
        const resolvedSlug = res.data.school?.slug ?? null
        // Only the session response authorizes capture, never a membership
        // list, a remembered selector or the default brand.
        if (resolvedSlug !== 'csg') setPostHogIdentity(null)
        const memberships = res.data.schools ?? []
        const selector = resolvedSlug === 'csg' && !schoolSlug && memberships.length < 2 ? null : resolvedSlug
        // The school-keyed routes remount after this commit. Invalidate the old
        // listeners and any in-flight token before changing the API school.
        if (resolvedSchoolRef.current !== resolvedSlug) {
          resetRealtimeConnection()
        }
        resolvedSchoolRef.current = resolvedSlug
        selectorRef.current = selector
        setApiSchoolSlug(selector)
        if (selector || schoolSlug) rememberSchoolSelection(clerkUserId, selector)
        setSchoolSlug(resolvedSlug)
        setSchools(memberships)
        setSchoolSelectionRequired(false)

        const previousUserId = applicationUserIdRef.current
        if (previousUserId !== res.data.user.id) {
          forgetViewerSummaries()
          // Another account took over this browser: the last one's unsaved lesson backups go.
          if (previousUserId !== null) {
            clearViewerLocalDrafts(previousUserId)
            clearPlaybackRate(previousUserId)
          }
        }
        const cacheSchool = resolvedSlug || res.data.school?.brand?.slug || null
        const effectiveRole = res.data.user.role || 'student'
        const isNonCsgSchool = Boolean(cacheSchool && cacheSchool !== 'csg')
        const legacyScope = `clerk:${clerkUserId}`
        const nextScope = isNonCsgSchool ? `${legacyScope}:school:${cacheSchool}:role:${effectiveRole}` : legacyScope
        const previousScope = cacheScopeRef.current
        if (previousScope !== nextScope) {
          // Explicit switches discard the school-scoped caches. Background session
          // refreshes keep learner caches and discard a departing staff scope.
          if (previousScope && previousScope !== legacyScope && (requestedSlug || /:role:(?:admin|instructor|observer)$/.test(previousScope))) {
            clearApiCache(previousScope)
          }
          if (requestedSlug && isNonCsgSchool) clearApiCache(nextScope)
          forgetViewerSummaries()
        }
        cacheScopeRef.current = nextScope
        const roleChanged = isNonCsgSchool
          ? setApiCacheScope(nextScope)
          : setApiCacheScope(nextScope, effectiveRole, Boolean(res.data.school?.id && res.data.school.slug))
        if (roleChanged) forgetViewerSummaries()
        // Only this staff member's grading drafts stay, even when no earlier viewer is known
        // (a fresh tab after someone else used this browser).
        setGradingDraftViewer(res.data.user.id)
        applicationUserIdRef.current = res.data.user.id
        configureSchoolTime(res.data.school)
        // Before the shell renders: this person's school name, logo and accent (or the build brand).
        applySchoolBrand(res.data.school?.brand, res.data.user.clerk_id || clerkUserId)
        setSchoolFeatures(res.data.school?.features || {})
        // Before any editor opens: the account's editor mode and Enter-to-send become this browser's.
        applyServerEditorPreferences(res.data.user.id, res.data.user.editor_preferences)
        setMaintenanceExempt(Boolean(res.data.user.maintenance_exempt))
        setUser(res.data.user)
        setEnrollments(res.data.enrollments)
        setAccessDenied(false)
        setSessionError(null)
        setSessionErrorCode(null)
        setSessionSignupClosed(false)
        return true
      }

      setPostHogIdentity(null)
      const needsSchool = res.status === 403 && res.errorCode === 'school_selection_required'
      const memberships = needsSchool ? res.schools ?? (await api.getMySchools()).data?.schools ?? [] : []
      if (signal.aborted) return false
      if (needsSchool && selectorRef.current) {
        selectorRef.current = null
        rememberSchoolSelection(clerkUserId, null)
      }
      resetRealtimeConnection()
      resolvedSchoolRef.current = null
      setApiSchoolSlug(null)
      setSchoolSlug(null)
      setSchools(memberships)
      setSchoolSelectionRequired(needsSchool)
      const denied = isAccessDeniedResponse(res)
      // Access revoked: no unsaved review stays readable in this browser.
      if (denied) {
        forgetAllGradingDrafts()
        clearPlaybackRate(null)
      }
      // Error and sign-in screens show the build brand after a session failure.
      resetSchoolBrand()
      setMaintenanceExempt(false)
      setUser(null)
      setEnrollments([])
      setAccessDenied((wasDenied) => !needsSchool && (denied || wasDenied))
      if (denied) {
        clearApiCacheForAccount(clerkUserId)
        cacheScopeRef.current = null
        setApiCacheScope(null)
      }
      // A definitive answer replaces an earlier denial; a transient failure keeps it. An account asked to
      // choose a school is on file, so it is no longer refused.
      const definitive = denied || res.errorCode === 'school_access_required'
      setSessionErrorCode((prevCode) => (definitive ? (res.errorCode ?? null) : needsSchool ? null : prevCode))
      setSessionSignupClosed((prev) => (definitive ? res.signupClosed === true : needsSchool ? false : prev))
      setSessionError(res.error || `Could not connect to your ${brand.schoolAbbreviation} account. Check your connection and try again.`)
      return false
    } catch (err) {
      if (signal.aborted) return false
      if (requestedSlug) throw err
      setPostHogIdentity(null)
      console.error('Session sync failed:', err)
      resetSchoolBrand()
      setMaintenanceExempt(false)
      setUser(null)
      setEnrollments([])
      // Keep any existing accessDenied state/code intact so a transient network
      // error during "Check again" does not bounce the user off AccessDeniedCard.
      setSessionError(err instanceof Error ? err.message : `Could not connect to your ${brand.schoolAbbreviation} account.`)
      return false
    } finally {
      if (!signal.aborted) setIsLoading(false)
    }
  }, [])

  const syncSession = useCallback((forceTokenRefresh = false, requestedSlug?: string) => {
    if (!isSignedIn || !clerkUserId || clerkScopeRef.current !== `clerk:${clerkUserId}` || (switchingRef.current && !requestedSlug)) return Promise.resolve(false)
    sessionRequestRef.current?.abort()
    const controller = new AbortController()
    sessionRequestRef.current = controller
    return runSessionSync(clerkUserId, forceTokenRefresh, controller.signal, requestedSlug, sessionId).finally(() => {
      if (sessionRequestRef.current === controller) sessionRequestRef.current = null
    })
  }, [clerkUserId, isSignedIn, runSessionSync, sessionId])

  const selectSchool = useCallback(async (slug: string) => {
    if (switchingRef.current || slug === schoolSlug || !schools.some((school) => school.slug === slug)) return false
    const attempt = Symbol()
    switchingRef.current = attempt
    setPostHogIdentity(null)
    try {
      return await syncSession(false, slug)
    } catch (error) {
      // Rejected switches leave the previous school selected.
      if (switchingRef.current === attempt && resolvedSchoolRef.current === 'csg' && user) {
        identifyCsgUser(user, enrollments)
      }
      throw error
    } finally {
      if (switchingRef.current === attempt) switchingRef.current = null
    }
  }, [schoolSlug, schools, syncSession, user, enrollments])

  useEffect(() => {
    if (!isLoaded) return
    if (!isSignedIn) {
      const signedOutUserId = applicationUserIdRef.current
      applicationUserIdRef.current = null
      forgetViewerSummaries()
      if (signedOutUserId && typeof window !== 'undefined') clearComposerStateFromWindow(signedOutUserId, window)
      // Unsaved lesson and grading backups leave with the viewer; pending backup writes are cancelled.
      clearViewerLocalDrafts(signedOutUserId)
      clearPlaybackRate(signedOutUserId)
      resetSchoolBrand()
      forgetAllGradingDrafts()
      setMaintenanceExempt(false)
      setUser(null)
      setEnrollments([])
      setSessionError(null)
      setSessionErrorCode(null)
      setSessionSignupClosed(false)
      setAccessDenied(false)
      setIsLoading(false)
      return
    }

    void syncSession()
  }, [isLoaded, isSignedIn, sessionId, syncSession])

  useEffect(() => {
    if (!isLoaded || !clerkUserId) return
    const recheck = () => {
      if (switchingRef.current) return
      setPostHogIdentity(null)
      awaitSchoolBrandSession()
      setIsLoading(true)
      void syncSession(true)
    }
    const onPageShow = (event: PageTransitionEvent) => {
      if (event.persisted && (isSchoolBrandPending() || schoolBrandNeedsRecheck(clerkUserId))) recheck()
    }
    const onStorage = (event: StorageEvent) => {
      // A failed sign-out in another tab can put the hint back. Recheck Rails
      // to recover the neutral shell, without applying the hint in React.
      if (event.key === SCHOOL_BRAND_HINT_KEY && event.newValue && isSchoolBrandPending() && !schoolBrandNeedsRecheck(clerkUserId)) recheck()
    }
    window.addEventListener('pageshow', onPageShow)
    window.addEventListener('storage', onStorage)
    return () => {
      window.removeEventListener('pageshow', onPageShow)
      window.removeEventListener('storage', onStorage)
    }
  }, [clerkUserId, isLoaded, syncSession])

  // Code from Hafa Code's Get a hint (lib/hintHandoff) is only for the learner
  // who arrived with it: page memory drops it on sign-out, when another
  // account signs in, and whenever the signed-in account is an observer.
  const handoffAccountRef = useRef<string | null | undefined>(undefined)
  useEffect(() => {
    if (!isLoaded) return
    const account = isSignedIn ? clerkUserId ?? null : null
    const changed = handoffAccountRef.current !== undefined && handoffAccountRef.current !== account
    handoffAccountRef.current = account
    if (!account || changed || user?.role === 'observer') handoffMemory.discard()
  }, [isLoaded, isSignedIn, clerkUserId, user?.role])

  const signOut = useCallback(async () => {
    if (!clerkSignOut) return
    setPostHogIdentity(null)
    sessionRequestRef.current?.abort()
    const attempt = new AbortController()
    sessionRequestRef.current = attempt
    inviteRequestRef.current = null
    if (clerkScopeRef.current) clearApiCacheForAccount(clerkScopeRef.current.slice('clerk:'.length))
    try {
      await signOutViewer(clerkSignOut)
      resetRealtimeConnection()
    } catch (error) {
      // Any new sync, switch or Clerk session invalidates the pending attempt.
      if (!attempt.signal.aborted && resolvedSchoolRef.current === 'csg' && user && applicationUserIdRef.current === user.id) {
        identifyCsgUser(user, enrollments)
      }
      throw error
    } finally {
      if (sessionRequestRef.current === attempt) sessionRequestRef.current = null
    }
  }, [clerkSignOut, user, enrollments])

  const saveTimeZone = useCallback(async (zone: string | null, source: 'auto' | 'manual', explicit: boolean, signal: AbortSignal) => {
    const response = await api.updateTimeZone({ time_zone: zone, time_zone_source: source, explicit }, signal)
    if (signal.aborted) return
    if (!response.data) throw Object.assign(new Error(response.error || 'Could not save your time zone.'), { status: response.status })
    const preference = response.data
    setUser((current) => current && { ...current, ...preference })
  }, [])
  const currentUser = isSignedIn && clerkScopeRef.current === `clerk:${clerkUserId}` ? user : null
  const observerGated = requiresObserverAcknowledgement(currentUser)
  const timeZoneSettings = useViewerTimeZone(observerGated ? null : currentUser, observerGated ? null : clerkUserId, saveTimeZone)
  configureViewerTime(currentUser)

  return (
    <AuthContext.Provider
      value={{
        isSignedIn: isSignedIn ?? false,
        isLoading: !isLoaded || isLoading || isSchoolBrandPending(),
        user,
        ...timeZoneSettings,
        enrollments,
        schoolFeatures,
        schoolSlug,
        schools,
        schoolSelectionRequired,
        selectSchool,
        sessionError,
        sessionErrorCode,
        sessionSignupClosed,
        schoolInviteNotice,
        accessDenied,
        syncSession,
        signOut,
      }}
    >
      {children}
    </AuthContext.Provider>
  )
}

export function AuthProvider({ children }: { children: ReactNode }) {
  return <ClerkAuthProvider>{children}</ClerkAuthProvider>
}
