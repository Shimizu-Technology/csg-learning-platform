import { brand } from '../lib/brand'
import { configureSchoolTime } from '../lib/schoolTime'
import { applySchoolBrand, awaitSchoolBrandSession, isSchoolBrandPending, resetSchoolBrand, schoolBrandNeedsRecheck, SCHOOL_BRAND_HINT_KEY, useSchoolBrand } from '../lib/schoolBrand'
import { createContext, useContext, useEffect, useLayoutEffect, useState, useCallback, useRef } from 'react'
import type { ReactNode } from 'react'
import { useAuth, useUser } from '@clerk/clerk-react'
import { api, clearApiCache, clearApiCacheForAccount, setApiCacheScope, setAuthTokenGetter } from '../lib/api'
import { isPostHogEnabled, setPostHogIdentity } from '../lib/posthogClient'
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
import { signOutViewer } from '../lib/signOutViewer'
import { applyServerEditorPreferences } from '../lib/editorPreferences'
import type { SessionEnrollment, User } from '../types/api'

type UserData = User

/** Peek-card summaries, related panels, record queues and remembered rosters are one viewer's facts: drop them, and any open card, when the account changes. */
function forgetViewerSummaries() {
  clearRecordSummaryCache()
  clearRecordRelatedCache()
  clearRecordQueueCache()
  clearRosters()
  peekController.close()
}

interface AuthContextType {
  isSignedIn: boolean
  isLoading: boolean
  user: UserData | null
  schoolFeatures?: Record<string, boolean>
  enrollments: SessionEnrollment[]
  sessionError: string | null
  sessionErrorCode?: string | null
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
  signOut: async () => {},
})

export function useAuthContext() {
  return useContext(AuthContext)
}

function ClerkAuthProvider({ children }: { children: ReactNode }) {
  const { getToken, isLoaded, isSignedIn, userId, sessionId, signOut: clerkSignOut } = useAuth()
  const { user: clerkUser } = useUser()
  useSchoolBrand()
  const [user, setUser] = useState<UserData | null>(null)
  const [schoolFeatures, setSchoolFeatures] = useState<Record<string, boolean>>({})
  const [enrollments, setEnrollments] = useState<SessionEnrollment[]>([])
  const [isLoading, setIsLoading] = useState(true)
  const [sessionError, setSessionError] = useState<string | null>(null)
  const [sessionErrorCode, setSessionErrorCode] = useState<string | null>(null)
  const [accessDenied, setAccessDenied] = useState(false)
  const clerkUserId = isSignedIn ? userId ?? clerkUser?.id : null
  const clerkAccountRef = useRef<string | null>(null)
  const cacheScopeRef = useRef<string | null>(null)
  const applicationUserIdRef = useRef<number | null>(null)
  const sessionRequestRef = useRef<{ controller: AbortController; promise: Promise<boolean> } | null>(null)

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

  useLayoutEffect(() => {
    const previousAccount = clerkAccountRef.current
    if (!clerkUserId) {
      if (cacheScopeRef.current) clearApiCache(cacheScopeRef.current)
      if (previousAccount) clearApiCacheForAccount(previousAccount)
      if (previousAccount || cacheScopeRef.current) forgetViewerSummaries()
      clerkAccountRef.current = null
      cacheScopeRef.current = null
      setApiCacheScope(null)
    } else if (clerkUserId !== previousAccount) {
      if (previousAccount) {
        if (cacheScopeRef.current) clearApiCache(cacheScopeRef.current)
        clearApiCacheForAccount(previousAccount)
      }
      forgetViewerSummaries()
      clerkAccountRef.current = clerkUserId
      // Keep the legacy CSG cache key readable on first post-deploy load;
      // syncSession switches to a school+role key only for non-CSG schools.
      const initialScope = `clerk:${clerkUserId}`
      cacheScopeRef.current = initialScope
      setApiCacheScope(initialScope)
    }
    if (isSignedIn) {
      awaitSchoolBrandSession(clerkUserId)
      setIsLoading(true)
    }
    return () => {
      sessionRequestRef.current?.controller.abort()
      sessionRequestRef.current = null
    }
  }, [clerkUserId, isSignedIn, sessionId])

  const runSessionSync = useCallback(async (clerkUserId: string, forceTokenRefresh: boolean, signal: AbortSignal) => {
    try {
      const res = await api.createSession({ forceTokenRefresh, signal })
      if (signal.aborted) return false
      if (res.data?.user) {
        const previousUserId = applicationUserIdRef.current
        if (previousUserId !== res.data.user.id) {
          forgetViewerSummaries()
          // Another account took over this browser: the last one's unsaved lesson backups go.
          if (previousUserId !== null) {
            clearViewerLocalDrafts(previousUserId)
            clearPlaybackRate(previousUserId)
          }
        }
        const schoolSlug = res.data.school?.slug || res.data.school?.brand?.slug || null
        const effectiveRole = res.data.user.role || 'student'
        const isNonCsgSchool = Boolean(schoolSlug && schoolSlug !== 'csg')
        const nextScope = isNonCsgSchool
          ? `clerk:${clerkUserId}:school:${schoolSlug}:role:${effectiveRole}`
          : `clerk:${clerkUserId}`
        if (cacheScopeRef.current && cacheScopeRef.current !== nextScope) {
          // Only drop a departing non-CSG staff scope; never delete a usable learner scope.
          if (/:role:(?:admin|instructor)$/.test(cacheScopeRef.current)) {
            clearApiCache(cacheScopeRef.current)
          }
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
        setUser(res.data.user)
        setEnrollments(res.data.enrollments)
        setAccessDenied(false)
        setSessionError(null)
        setSessionErrorCode(null)
        if (isPostHogEnabled) {
          const activeCohortId = res.data.enrollments.find((enrollment) => enrollment.status === 'active')?.cohort.id
          setPostHogIdentity({
            kind: 'user',
            id: String(res.data.user.id),
            properties: { role: res.data.user.role, ...(activeCohortId ? { cohort_id: activeCohortId } : {}) },
          })
        }
        return true
      }

      const denied = isAccessDeniedResponse(res)
      // Access revoked: no unsaved review stays readable in this browser.
      if (denied) {
        forgetAllGradingDrafts()
        clearPlaybackRate(null)
      }
      // Error and sign-in screens show the build brand after a session failure.
      resetSchoolBrand()
      setUser(null)
      setEnrollments([])
      setAccessDenied((wasDenied) => denied || wasDenied)
      if (denied) {
        if (cacheScopeRef.current) clearApiCache(cacheScopeRef.current)
        clearApiCacheForAccount(clerkUserId)
        cacheScopeRef.current = null
        setApiCacheScope(null)
      }
      setSessionErrorCode((prevCode) => (denied ? (res.errorCode ?? null) : prevCode))
      setSessionError(res.error || `Could not connect to your ${brand.schoolAbbreviation} account. Check your connection and try again.`)
      return false
    } catch (err) {
      if (signal.aborted) return false
      console.error('Session sync failed:', err)
      resetSchoolBrand()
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

  const syncSession = useCallback((forceTokenRefresh = false) => {
    if (!isSignedIn || !clerkUserId) return Promise.resolve(false)
    if (sessionRequestRef.current) return sessionRequestRef.current.promise

    const controller = new AbortController()
    const promise = runSessionSync(clerkUserId, forceTokenRefresh, controller.signal).finally(() => {
      if (sessionRequestRef.current?.controller === controller) sessionRequestRef.current = null
    })
    sessionRequestRef.current = { controller, promise }
    return promise
  }, [clerkUserId, isSignedIn, runSessionSync])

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
      setUser(null)
      setEnrollments([])
      setSessionError(null)
      setSessionErrorCode(null)
      setAccessDenied(false)
      setIsLoading(false)
      // Signed out: drop any identity persisted from an earlier session before
      // queued events flush. Recording it does not load analytics by itself.
      if (isPostHogEnabled) setPostHogIdentity({ kind: 'anonymous' })
      return
    }

    void syncSession()
  }, [isLoaded, isSignedIn, sessionId, syncSession])

  useEffect(() => {
    if (!isLoaded || !clerkUserId) return
    const recheck = () => {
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

  const signOut = useCallback(async () => {
    if (clerkSignOut) await signOutViewer(clerkSignOut)
  }, [clerkSignOut])

  return (
    <AuthContext.Provider
      value={{
        isSignedIn: isSignedIn ?? false,
        isLoading: !isLoaded || isLoading || isSchoolBrandPending(),
        user,
        enrollments,
        schoolFeatures,
        sessionError,
        sessionErrorCode,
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
