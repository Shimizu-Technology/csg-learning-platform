import {
  Activity,
  BarChart3,
  BookOpen,
  CalendarDays,
  FolderOpen,
  GraduationCap,
  Lightbulb,
  MessageSquareText,
  PlayCircle,
  Settings2,
  Users,
} from 'lucide-react'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useLocation, useSearchParams } from 'react-router-dom'
import { useAuthContext } from '../../../contexts/AuthContext'
import { useCohortContext } from '../../../contexts/CohortContext'
import { api } from '../../../lib/api'
import { TERMS } from '../../../lib/glossary'
import { unavailableResponse } from '../../../lib/loadFailure'
import { useBackLink } from '../../../lib/recordOrigin'
import { useRecordRelated } from '../../../lib/recordRelated'
import { type CohortWorkspaceTab } from '../../../lib/routes'
import type { CohortDetail, CohortHome, LearningInsights } from '../../../types/api'

export const DELIVERY_LABELS: Record<string, string> = {
  program: TERMS.liveProgram,
  guided: TERMS.smallClass,
  self_paced: TERMS.selfPaced,
}

export type CohortTab = CohortWorkspaceTab

export const tabs: Array<{ id: CohortTab; label: string; icon: typeof Users }> = [
  { id: 'overview', label: 'Overview', icon: GraduationCap },
  { id: 'students', label: 'Students', icon: Users },
  { id: 'learning', label: 'Learning', icon: BookOpen },
  { id: 'insights', label: 'Insights', icon: BarChart3 },
  { id: 'activity', label: 'Activity', icon: Activity },
  { id: 'recordings', label: 'Recordings', icon: PlayCircle },
  { id: 'files', label: 'Files', icon: FolderOpen },
  { id: 'schedule', label: 'Schedule', icon: CalendarDays },
  { id: 'communication', label: 'Communication', icon: MessageSquareText },
  { id: 'hint-helper', label: 'Hint helper', icon: Lightbulb },
  { id: 'settings', label: 'Settings', icon: Settings2 },
  { id: 'team', label: 'Teaching team', icon: Users },
]
export function useCohortWorkspace({ cohortId }: { cohortId: number }) {
  const [searchParams] = useSearchParams()
  const { user, schoolFeatures, schoolSlug } = useAuthContext()
  const { cohorts } = useCohortContext()
  const [cohort, setCohort] = useState<CohortDetail | null>(null)
  const features = cohorts?.find((cohort) => cohort.id === cohortId)?.features || schoolFeatures
  const cohortEmailEnabled = Boolean(schoolSlug && schoolFeatures?.cohort_emails === true)
  const historyScope = schoolSlug && user?.is_admin && !cohortEmailEnabled && Number.isInteger(cohortId) && cohortId > 0
    ? `${schoolSlug}:${user.id}:${cohortId}`
    : null
  const [historyProbe, setHistoryProbe] = useState<{ scope: string; outcome: 'available' | 'error' } | null>(null)
  const [historyAttempt, setHistoryAttempt] = useState(0)
  useEffect(() => {
    if (!historyScope) return

    const controller = new AbortController()
    void api.getCohortEmailHistory(cohortId, { limit: 1 }, controller.signal).then((result) => {
      if (controller.signal.aborted) return

      if (unavailableResponse(result) || result.status === 401 || result.errorKind === 'auth') {
        setHistoryProbe(null)
      } else {
        const available = result.data && !result.error && !result.fromCache
        setHistoryProbe({ scope: historyScope, outcome: available ? 'available' : 'error' })
      }
    }).catch(() => {
      if (!controller.signal.aborted) setHistoryProbe({ scope: historyScope, outcome: 'error' })
    })
    return () => controller.abort()
  }, [cohortId, historyScope, historyAttempt])
  const historyOutcome = historyProbe?.scope === historyScope ? historyProbe?.outcome : undefined
  const showCohortEmailHistory = Boolean(schoolSlug && user?.is_admin && (cohortEmailEnabled || historyOutcome === 'available'))
  const retryCohortEmailHistory = historyOutcome === 'error' ? () => setHistoryAttempt((attempt) => attempt + 1) : undefined
  const calendarRole = Boolean(schoolSlug && (user?.role === 'instructor' || user?.role === 'admin'))
  const calendarEnabled = calendarRole && schoolFeatures?.calendar_subscriptions === true
  const scheduleSetupEnabled = Boolean(schoolSlug && user?.is_staff && schoolFeatures?.class_templates === true)
  const skipDatesEnabled = Boolean(schoolSlug && user?.is_admin && (cohort?.features?.learning_skip_dates ?? features?.learning_skip_dates) === true)
  const enabled = (key: string) => features?.[key] !== false
  const scheduleContentEnabled = enabled('office_hours') || enabled('private_meetings') || features?.attendance === true || skipDatesEnabled
  // With calendars off (or a stale session flag) and nothing else on the
  // Schedule tab, ask the server whether this staff member still holds a
  // teaching link. A paused link keeps the tab so it can be revoked.
  const calendarProbeScope = calendarRole && !calendarEnabled && !scheduleSetupEnabled && !scheduleContentEnabled &&
    Number.isInteger(cohortId) && cohortId > 0
    ? `${schoolSlug}:${user?.id}:${cohortId}`
    : null
  const [calendarProbe, setCalendarProbe] = useState<{ scope: string; visible: boolean } | null>(null)
  useEffect(() => {
    if (!calendarProbeScope) return

    const controller = new AbortController()
    void api.getCalendarSubscription(controller.signal, cohortId).then((result) => {
      if (controller.signal.aborted) return

      const visible = Boolean(result.data && (result.data.paused || result.data.available))
      setCalendarProbe({ scope: calendarProbeScope, visible })
    }).catch(() => {
      if (!controller.signal.aborted) setCalendarProbe({ scope: calendarProbeScope, visible: false })
    })
    return () => controller.abort()
  }, [calendarProbeScope, cohortId])
  const calendarVisible = calendarEnabled || Boolean(calendarProbeScope && calendarProbe?.scope === calendarProbeScope && calendarProbe.visible)
  const canEditQuietWindow = Boolean(schoolSlug && (user?.is_admin || user?.role === 'instructor'))
  // The server says when this viewer may read the cohort's hint helper conversations (the switch is server-only).
  const hintHelperEnabled = cohort?.study_helper_conversations_available === true
  const visibleTabs = tabs.filter(
    (tab) =>
      (tab.id !== 'team' || user?.is_admin) &&
      (tab.id !== 'settings' || user?.is_admin || canEditQuietWindow) &&
      (tab.id !== 'recordings' || enabled('recordings')) &&
      (tab.id !== 'hint-helper' || hintHelperEnabled) &&
      (tab.id !== 'schedule' || scheduleSetupEnabled || scheduleContentEnabled || calendarVisible) &&
      (tab.id !== 'communication' || enabled('class_channels') || enabled('announcements') || cohortEmailEnabled || showCohortEmailHistory || retryCohortEmailHistory),
  )
  const requestedTab = searchParams.get('tab')
  // An unknown tab, or one this viewer can't open (Teaching team is admin-only), shows the overview.
  const activeTab =
    visibleTabs.some((tab) => tab.id === requestedTab)
      ? (requestedTab as CohortTab)
      : 'overview'
  const [home, setHome] = useState<CohortHome | null>(null)
  const [homeLoading, setHomeLoading] = useState(true)
  const [homeError, setHomeError] = useState<string | null>(null)
  const [homeAttempt, setHomeAttempt] = useState(0)
  const retryHome = () => setHomeAttempt((value) => value + 1)
  const location = useLocation()
  // The cohort page reads no return_to beyond Activity; other origins arrive as router state.
  const back = useBackLink({ returnTo: '/admin/cohorts', returnLabel: 'Cohorts' }, { accept: 'activity' })
  const related = useRecordRelated('cohort', Number.isInteger(cohortId) && cohortId > 0 ? cohortId : null)
  const [loadAttempt, setLoadAttempt] = useState(0)
  const [loading, setLoading] = useState(true)
  const [noAccess, setNoAccess] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [insights, setInsights] = useState<LearningInsights | null>(null)
  const [insightsLoading, setInsightsLoading] = useState(false)
  const [insightsError, setInsightsError] = useState<string | null>(null)

  const cohortRequest = useRef(0)
  const readCohort = useCallback(async (initialLoad: boolean) => {
    const request = ++cohortRequest.current
    if (initialLoad) setLoading(true)

    try {
      const result = await api.getCohort(cohortId)
      if (request !== cohortRequest.current) return false

      if (initialLoad) {
        setNoAccess(unavailableResponse(result))
        setError(result.data ? null : result.error || 'Could not load this cohort.')
      }
      if (!result.data || (!initialLoad && (result.error || result.fromCache))) return false

      setCohort(result.data.cohort)
      return true
    } catch {
      if (initialLoad && request === cohortRequest.current) setError('Could not load this cohort.')
      return false
    } finally {
      if (request === cohortRequest.current) setLoading(false)
    }
  }, [cohortId])

  useEffect(() => {
    if (!Number.isInteger(cohortId) || cohortId <= 0) {
      setError('This cohort address is invalid.')
      setLoading(false)
      return
    }
    void readCohort(true)
    return () => { cohortRequest.current += 1 }
  }, [cohortId, loadAttempt, readCohort])

  const refreshCohort = useCallback(() => readCohort(false), [readCohort])

  useEffect(() => {
    if (!Number.isInteger(cohortId) || cohortId <= 0) {
      setHomeLoading(false)
      return
    }
    let active = true
    setHomeLoading(true)
    setHomeError(null)
    void api
      .getCohortHome(cohortId)
      .then((result) => {
        if (!active) return
        if (result.data && !result.error && !result.fromCache) setHome(result.data.home)
        else {
          setHome(null)
          setHomeError(result.error || 'Could not load cohort updates.')
        }
      })
      .catch(() => {
        if (active) {
          setHome(null)
          setHomeError('Could not load cohort updates.')
        }
      })
      .finally(() => {
        if (active) setHomeLoading(false)
      })
    return () => {
      active = false
    }
  }, [cohortId, homeAttempt, loadAttempt])

  const loadInsights = useCallback(async () => {
    setInsightsLoading(true)
    setInsightsError(null)
    const result = await api.getLearningInsights(cohortId)
    if (result.data && !result.error && !result.fromCache) setInsights(result.data.learning_insights)
    else setInsightsError(result.error || 'Could not load learning evidence.')
    setInsightsLoading(false)
  }, [cohortId])

  useEffect(() => {
    if (activeTab === 'insights' && !insights && !insightsLoading && !insightsError) void loadInsights()
  }, [activeTab, insights, insightsLoading, insightsError, loadInsights])

  const activeStudents = useMemo(
    () => cohort?.students.filter((student) => student.status === 'active') || [],
    [cohort],
  )

  return {
    searchParams,
    user,
    enabled,
    cohortEmailEnabled,
    showCohortEmailHistory,
    retryCohortEmailHistory,
    scheduleSetupEnabled,
    scheduleContentEnabled,
    skipDatesEnabled,
    visibleTabs,
    canEditQuietWindow,
    activeTab,
    cohort,
    refreshCohort,
    home,
    homeLoading,
    homeError,
    retryHome,
    location,
    back,
    related,
    setLoadAttempt,
    loading,
    noAccess,
    error,
    insights,
    insightsLoading,
    insightsError,
    loadInsights,
    activeStudents,
  }
}
