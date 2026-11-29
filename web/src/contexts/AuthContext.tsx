import { brand } from '../lib/brand'
import { configureSchoolTime } from '../lib/schoolTime'
import { applySchoolBrand, resetSchoolBrand, resolveSchoolBrandIdentity } from '../lib/schoolBrand'
import { createContext, useContext, useEffect, useState, useCallback, useRef } from 'react'
import type { ReactNode } from 'react'
import { useAuth, useUser } from '@clerk/clerk-react'
import { api, clearApiCache, setApiCacheScope, setAuthTokenGetter } from '../lib/api'
import { isPostHogEnabled, setPostHogIdentity } from '../lib/posthogClient'
import { isAccessDeniedResponse } from '../lib/sessionAccess'
import { clearComposerStateFromWindow } from '../lib/messageComposerState'
import { peekController } from '../lib/peekController'
import { clearRecordRelatedCache } from '../lib/recordRelatedCache'
import { clearRecordSummaryCache } from '../lib/recordSummary'
import { clearRecordQueueCache } from '../lib/recordQueueCache'
import { clearRosters } from '../lib/recordQueue'
import { clearViewerLocalDrafts } from '../pages/admin/lessonEditor/localDraft'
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
  const { getToken, isLoaded, isSignedIn, signOut: clerkSignOut } = useAuth()
  const { user: clerkUser } = useUser()
  const [user, setUser] = useState<UserData | null>(null)
  const [schoolFeatures, setSchoolFeatures] = useState<Record<string, boolean>>({})
  const [enrollments, setEnrollments] = useState<SessionEnrollment[]>([])
  const [isLoading, setIsLoading] = useState(true)
  const [sessionError, setSessionError] = useState<string | null>(null)
  const [sessionErrorCode, setSessionErrorCode] = useState<string | null>(null)
  const [accessDenied, setAccessDenied] = useState(false)
  const clerkUserId = clerkUser?.id
  const cacheScopeRef = useRef<string | null>(null)
  const clerkUserIdRef = useRef<string | null>(null)
  const applicationUserIdRef = useRef<number | null>(null)
  const sessionRequestGenerationRef = useRef(0)

  useEffect(() => {
    setAuthTokenGetter(async (forceRefresh = false) => {
      try {
        return await getToken({ skipCache: forceRefresh })
      } catch {
        return null
      }
    })
  }, [getToken])

  useEffect(() => {
    const scope = clerkUserId ? `clerk:${clerkUserId}` : null
    if (!scope && cacheScopeRef.current) {
      clearApiCache(cacheScopeRef.current)
    }
    if (scope !== cacheScopeRef.current) forgetViewerSummaries()
    // Another account (or none) in this browser: the last one's school brand goes first.
    if (cacheScopeRef.current && scope !== cacheScopeRef.current) resetSchoolBrand()
    cacheScopeRef.current = scope
    clerkUserIdRef.current = clerkUserId ?? null
    setApiCacheScope(scope)
    // Identity known: a remembered brand applies only if it is this user's.
    if (clerkUserId) resolveSchoolBrandIdentity(clerkUserId)
  }, [clerkUserId])

  const syncSession = useCallback(async () => {
    if (!isSignedIn) return false
    const requestGeneration = ++sessionRequestGenerationRef.current

    try {
      const res = await api.createSession()
      if (requestGeneration !== sessionRequestGenerationRef.current) return false
      if (res.data?.user) {
        if (applicationUserIdRef.current !== res.data.user.id) {
          forgetViewerSummaries()
          // Another account took over this browser: the last one's unsaved lesson backups go.
          if (applicationUserIdRef.current !== null) clearViewerLocalDrafts(applicationUserIdRef.current)
        }
        // Only this staff member's grading drafts stay, even when no earlier viewer is known
        // (a fresh tab after someone else used this browser).
        setGradingDraftViewer(res.data.user.id)
        applicationUserIdRef.current = res.data.user.id
        configureSchoolTime(res.data.school)
        // Before the shell renders: this person's school name, logo and accent (or the build brand).
        applySchoolBrand(res.data.school?.brand, clerkUserIdRef.current)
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
      if (denied) forgetAllGradingDrafts()
      // No session, no school brand: error and sign-in screens show the build brand.
      resetSchoolBrand()
      setUser(null)
      setEnrollments([])
      setAccessDenied((wasDenied) => denied || wasDenied)
      if (denied && cacheScopeRef.current) clearApiCache(cacheScopeRef.current)
      setSessionErrorCode((prevCode) => (denied ? (res.errorCode ?? null) : prevCode))
      setSessionError(res.error || `Could not connect to your ${brand.schoolAbbreviation} account. Check your connection and try again.`)
      return false
    } catch (err) {
      if (requestGeneration !== sessionRequestGenerationRef.current) return false
      console.error('Session sync failed:', err)
      resetSchoolBrand()
      setUser(null)
      setEnrollments([])
      // Keep any existing accessDenied state/code intact so a transient network
      // error during "Check again" does not bounce the user off AccessDeniedCard.
      setSessionError(err instanceof Error ? err.message : `Could not connect to your ${brand.schoolAbbreviation} account.`)
      return false
    }
  }, [isSignedIn])

  useEffect(() => {
    if (!isLoaded) return
    if (!isSignedIn) {
      sessionRequestGenerationRef.current += 1
      const signedOutUserId = applicationUserIdRef.current
      applicationUserIdRef.current = null
      forgetViewerSummaries()
      if (signedOutUserId && typeof window !== 'undefined') clearComposerStateFromWindow(signedOutUserId, window)
      // Unsaved lesson and grading backups leave with the viewer; pending backup writes are cancelled.
      clearViewerLocalDrafts(signedOutUserId)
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

    syncSession().finally(() => setIsLoading(false))
  }, [isLoaded, isSignedIn, clerkUserId, syncSession])

  const signOut = useCallback(async () => {
    if (clerkSignOut) await signOutViewer(clerkSignOut)
  }, [clerkSignOut])

  return (
    <AuthContext.Provider
      value={{
        isSignedIn: isSignedIn ?? false,
        isLoading: !isLoaded || isLoading,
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
