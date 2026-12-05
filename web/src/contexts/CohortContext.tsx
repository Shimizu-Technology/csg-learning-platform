import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { useLocation, useNavigate } from 'react-router-dom'
import { useAuthContext } from './AuthContext'
import { api } from '../lib/api'
import { requiresObserverAcknowledgement } from '../lib/observerAcknowledgement'
import type { AccessibleCohort } from '../types/api'
import { recordPath } from '../lib/routes'

type CohortSelectionOptions = { searchParams?: URLSearchParams; state?: unknown }

interface CohortContextValue {
  cohorts: AccessibleCohort[]
  selectedCohort: AccessibleCohort | null
  selectedCohortId: number | null
  loading: boolean
  error: string | null
  /** The signed-in viewer's cohort list has loaded (or failed), so `selectedCohort` is final. */
  ready?: boolean
  setSelectedCohort: (id: number | null, options?: CohortSelectionOptions) => void
  selectCohort: (id: number | null) => void
  refreshCohorts: () => Promise<void>
}

const CohortContext = createContext<CohortContextValue>({
  cohorts: [], selectedCohort: null, selectedCohortId: null, loading: false, error: null, ready: true,
  setSelectedCohort: () => {}, selectCohort: () => {}, refreshCohorts: async () => {},
})

export function useCohortContext() { return useContext(CohortContext) }

function cohortIdFromLocation(pathname: string, search: string): number | null {
  const match = pathname.match(/^\/(?:admin\/)?cohorts\/(\d+)(?:\/|$)/)
  const candidate = match ? Number(match[1]) : Number(new URLSearchParams(search).get('cohort_id'))
  return Number.isInteger(candidate) && candidate > 0 ? candidate : null
}

export function CohortProvider({ children }: { children: ReactNode }) {
  const { user, schoolSlug } = useAuthContext()
  const [switchNotice, setSwitchNotice] = useState<string | null>(null)
  const location = useLocation()
  const navigate = useNavigate()
  const [cohorts, setCohorts] = useState<AccessibleCohort[]>([])
  const [cohortsOwnerId, setCohortsOwnerId] = useState<number | null>(null)
  const [preferredId, setPreferredId] = useState<number | null>(null)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const requestGenerationRef = useRef(0)
  const syncedExplicitId = useRef<number | null>(null)
  const previousEffectiveSelection = useRef<{ userId: number | undefined; id: number | null } | null>(null)
  const userId = requiresObserverAcknowledgement(user) ? undefined : user?.id
  const isStaff = Boolean(user?.is_staff)
  const schoolSuffix = schoolSlug && schoolSlug !== 'csg' ? `:school:${schoolSlug}` : ''
  const storageKey = userId ? `csg-selected-cohort:${userId}${schoolSuffix}` : null

  const loadCohorts = useCallback(async (signal?: AbortSignal) => {
    if (!userId) return
    const requestGeneration = ++requestGenerationRef.current
    setLoading(true)
    const result = await api.getAccessibleCohorts(signal)
    if (signal?.aborted || requestGeneration !== requestGenerationRef.current) return
    if (result.data && !result.error && !result.fromCache) {
      setCohorts(result.data.cohorts)
      setCohortsOwnerId(userId)
      setError(null)
    } else {
      // Access lists must be current. A cached list cannot authorize a cohort.
      setCohorts([])
      setCohortsOwnerId(null)
      setError(result.error || 'Could not load your cohorts.')
    }
    setLoading(false)
  }, [userId])
  const refreshCohorts = useCallback(() => loadCohorts(), [loadCohorts])

  useEffect(() => {
    syncedExplicitId.current = null
    if (!storageKey) {
      requestGenerationRef.current += 1
      setCohorts([])
      setCohortsOwnerId(null)
      setPreferredId(null)
      setLoading(false)
      setError(null)
      return
    }
    let stored: number | null = null
    try {
      if (isStaff) localStorage.removeItem(storageKey)
      const candidate = isStaff ? 0 : Number(localStorage.getItem(storageKey))
      if (Number.isInteger(candidate) && candidate > 0) stored = candidate
    } catch { /* Storage can be unavailable. */ }
    setPreferredId(stored)
    const controller = new AbortController()
    void loadCohorts(controller.signal)
    return () => controller.abort()
  }, [storageKey, isStaff, loadCohorts])

  useEffect(() => {
    if (!userId) return
    const onFocus = () => { void refreshCohorts() }
    window.addEventListener('focus', onFocus)
    return () => window.removeEventListener('focus', onFocus)
  }, [userId, isStaff, refreshCohorts])

  const visibleCohorts = cohortsOwnerId === userId ? cohorts : []
  const explicitId = cohortIdFromLocation(location.pathname, location.search)
  let storedId: number | null = null
  if (storageKey && !isStaff) try {
    const candidate = Number(localStorage.getItem(storageKey))
    if (Number.isInteger(candidate) && candidate > 0) storedId = candidate
  } catch { /* Storage can be unavailable. */ }
  const selectedCohort = useMemo(() => {
    if (explicitId) return visibleCohorts.find((cohort) => cohort.id === explicitId) || null
    const id = explicitId || (!isStaff ? preferredId : null)
    return visibleCohorts.find((cohort) => cohort.id === id) || (!isStaff ? visibleCohorts.find((cohort) => !['completed', 'archived'].includes(cohort.status)) || visibleCohorts[0] || null : null)
  }, [visibleCohorts, explicitId, preferredId, isStaff])
  const selectedCohortId = explicitId || (isStaff ? null : cohortsOwnerId === userId ? selectedCohort?.id || null : preferredId || storedId)

  useEffect(() => {
    if (isStaff) return
    if (!explicitId) syncedExplicitId.current = null
    if (!selectedCohort || !storageKey) {
      if (cohortsOwnerId === userId) previousEffectiveSelection.current = { userId, id: null }
      return
    }
    if (explicitId && syncedExplicitId.current !== explicitId) {
      syncedExplicitId.current = explicitId
      const previous = previousEffectiveSelection.current
      if (previous && previous.userId === userId && previous.id !== selectedCohort.id) setSwitchNotice(`Switched to ${selectedCohort.name}`)
      setPreferredId(selectedCohort.id)
    }
    previousEffectiveSelection.current = { userId, id: selectedCohort.id }
    try { localStorage.setItem(storageKey, String(selectedCohort.id)) } catch { /* Storage can be unavailable. */ }
  }, [selectedCohort, storageKey, explicitId, preferredId, userId, cohortsOwnerId, isStaff])

  useEffect(() => {
    if (!switchNotice) return
    const timer = window.setTimeout(() => setSwitchNotice(null), 4500)
    return () => window.clearTimeout(timer)
  }, [switchNotice])

  const setSelectedCohort = useCallback((id: number | null, options?: CohortSelectionOptions) => {
    const syncExplicitQuery = (cohortId: number | null) => {
      const search = options?.searchParams
        ? new URLSearchParams(options.searchParams)
        : new URLSearchParams(location.search)
      if (!isStaff && !options?.searchParams && !search.has('cohort_id')) return
      if (cohortId === null) search.delete('cohort_id')
      else search.set('cohort_id', String(cohortId))
      const nextSearch = search.toString()
      navigate({ pathname: location.pathname, search: nextSearch ? `?${nextSearch}` : '' }, { replace: true, state: options?.state })
    }

    if (id === null && isStaff) {
      setPreferredId(null)
      if (storageKey) try { localStorage.removeItem(storageKey) } catch { /* Storage can be unavailable. */ }
      syncExplicitQuery(null)
      return
    }
    const cohort = visibleCohorts.find((item) => item.id === id)
    if (!cohort) return
    if (!isStaff) setPreferredId(cohort.id)
    if (storageKey && !isStaff) try { localStorage.setItem(storageKey, String(cohort.id)) } catch { /* Storage can be unavailable. */ }
    syncExplicitQuery(cohort.id)
  }, [visibleCohorts, isStaff, storageKey, location.pathname, location.search, navigate])

  const selectCohort = useCallback((id: number | null) => {
    if (id === null && isStaff) {
      setSelectedCohort(null)
      navigate('/admin')
      return
    }
    const cohort = visibleCohorts.find((item) => item.id === id)
    if (!cohort) return
    setSelectedCohort(cohort.id)
    navigate(!isStaff && (cohort.capabilities?.features || cohort.features)?.student_experience_v2 === true
      ? `/dashboard?cohort_id=${cohort.id}`
      : recordPath({ type: 'cohort', id: cohort.id }, { viewer: user }) || '/dashboard')
  }, [visibleCohorts, isStaff, navigate, setSelectedCohort, user])

  const ready = !userId || cohortsOwnerId === userId || Boolean(error)
  const value = useMemo(() => ({ cohorts: visibleCohorts, selectedCohort, selectedCohortId, loading, error, ready, setSelectedCohort, selectCohort, refreshCohorts }),
    [visibleCohorts, selectedCohort, selectedCohortId, loading, error, ready, setSelectedCohort, selectCohort, refreshCohorts])
  return <CohortContext.Provider value={value}>{children}{switchNotice && <div role="status" className="pointer-events-none fixed bottom-6 left-1/2 z-50 max-w-[90vw] -translate-x-1/2 rounded-xl border border-line bg-surface-raised px-4 py-3 text-sm text-ink shadow-lg">{switchNotice}</div>}</CohortContext.Provider>
}
