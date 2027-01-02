import { recordingPlays } from '../../lib/recordingPlays'
import { connectYouTubePlayback } from '../../lib/youtubePlayback'
import { PausedLearningBanner, useSelectedCoursePaused } from '../../components/student/PausedLearningBanner'
import { PageHeader, ScopeControl, cohortScopeOptions } from '../../components/ui/PageHeader'
import { activityReturnPath } from '../../lib/routes'
import { RESTORE_LIST_STATE } from '../../lib/navigationContext'
import { urlParsers, useUrlSearch, useUrlState } from '../../lib/useUrlState'
import { useEffect, useLayoutEffect, useMemo, useState, useCallback, useRef } from 'react'
import { Link, Navigate, useLocation, useNavigate } from 'react-router-dom'
import { ArrowLeft, PlayCircle, ExternalLink, CalendarDays, Search, ChevronDown, ChevronUp, CheckCircle2, Clock, Film, RefreshCw, WifiOff, Link2, Check } from 'lucide-react'
import { api } from '../../lib/api'
import { sanitizeUrl } from '../../lib/sanitizeUrl'
import { isAlumniOnlyEnrollment } from '../../lib/enrollments'
import { LoadingSpinner } from '../../components/shared/LoadingSpinner'
import { EmptyState } from '../../components/shared/EmptyState'
import { VideoPlayer, type VideoPlayerHandle } from '../../components/shared/VideoPlayer'
import { ContextualHelp } from '../../components/student/ContextualHelp'
import { useAuthContext } from '../../contexts/AuthContext'
import { useCohortContext } from '../../contexts/CohortContext'
import { Badge } from '../../components/ui/Badge'
import { AnchorButton, Button } from '../../components/ui/Button'
import { useMediaQuery } from '../../lib/useMediaQuery'
import type { LearnerCapabilities, RecordingEntry, RecordingItem as ApiRecordingItem, StudentLibraryRecording as ApiS3Recording } from '../../types/api'
import { useBackLink, legacyInboxReturnContext } from '../../lib/recordOrigin'
import { useStudentExperience } from '../../lib/studentExperience'
import { formatShortDate } from '../../lib/format'

interface LegacyRecording {
  learning_path?: string;
  learning_label?: string;
  legacy_item_key?: string | null;
  id: number | string
  cohort_id?: number
  title: string
  url: string
  date: string | null
  duration_display?: string | null
  description: string | null
  source: 'youtube' | 'vimeo' | 'loom' | 'direct' | 'external'
  watch_progress: S3Recording['watch_progress']
}

interface S3Recording {
  learning_path?: string;
  learning_label?: string;
  legacy_item_key?: string | null;
  id: number
  cohort_id?: number
  title: string
  description: string | null
  duration_seconds: number | null
  duration_display: string | null
  file_size_display: string
  recorded_date: string | null
  created_at: string
  source: 'uploaded'
  watch_progress: {
    last_position_seconds: number
    total_watched_seconds: number
    progress_percentage: number
    completed: boolean
    last_watched_at: string | null
  } | null
}

type RecordingItem = LegacyRecording | S3Recording
const RECORDING_TABS = ['all', 'uploaded', 'youtube', 'external'] as const
type RecordingTab = typeof RECORDING_TABS[number]
/*
 * The source tab, search and the open recording live in the URL (L-0.6), so a
 * copied link and Back reopen the same video. `recording` is the id (uploaded)
 * or the legacy item key, the same value notification links use (#247).
 */
const RECORDING_KEY = /^[A-Za-z0-9_.:-]{1,120}$/
const RECORDINGS_URL = {
  source: urlParsers.oneOf(RECORDING_TABS, 'all'),
  recording: { parse: (raw: string | null) => (raw && RECORDING_KEY.test(raw) ? raw : null), serialize: (value: string | null) => (value && RECORDING_KEY.test(value) ? value : null) },
}
const recordingKey = (item: { id: number | string; legacy_item_key?: string | null }) => item.legacy_item_key || String(item.id)
const matchesRecording = (item: { id: number | string; legacy_item_key?: string | null }, key: string) => String(item.id) === key || item.legacy_item_key === key
/** The recording the URL names, or with none the default: the newest upload, else the first linked one. */
function recordingFor(key: string | null, uploaded: RecordingItem[], linked: RecordingItem[]): RecordingItem | null {
  if (key) return [...uploaded, ...linked].find((item) => matchesRecording(item, key)) ?? null
  return uploaded[0] ?? linked[0] ?? null
}

function formatDate(dateStr: string | null) {
  if (!dateStr) return null
  return formatShortDate(dateStr)
}

function formatTimestamp(seconds: number) {
  const safe = Math.max(0, Math.floor(seconds))
  const h = Math.floor(safe / 3600)
  const m = Math.floor((safe % 3600) / 60)
  const s = safe % 60
  if (h > 0) return `${h}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`
  return `${m}:${String(s).padStart(2, '0')}`
}

type WatchStatusFilter = 'all' | 'unwatched' | 'in_progress' | 'watched'

function extractYouTubeId(url: string): string | null {
  try {
    const u = new URL(url)
    const host = u.hostname.toLowerCase()
    const pathParts = u.pathname.split('/').filter(Boolean)

    if (host.includes('youtu.be')) return pathParts[0] || null
    if (!host.includes('youtube.com')) return null

    if (u.searchParams.get('v')) return u.searchParams.get('v')
    if (['embed', 'shorts', 'live'].includes(pathParts[0])) return pathParts[1] || null
  } catch { /* not a valid URL */ }
  return null
}

function normalizeLegacyRecording(recording: RecordingEntry | ApiRecordingItem): LegacyRecording {
  const url = 'url' in recording ? recording.url || '' : ''
  const source = recording.source && recording.source !== 'uploaded'
    ? recording.source
    : extractYouTubeId(url) ? 'youtube' : 'external'
  return {
    id: typeof recording.id === 'number' ? recording.id : String(recording.id),
    learning_path: recording.learning_path,
    learning_label: recording.learning_label,
    legacy_item_key: recording.legacy_item_key,
    cohort_id: recording.cohort_id,
    title: recording.title,
    url,
    date: recording.date ?? recording.recorded_date ?? null,
    duration_display: 'duration_display' in recording ? recording.duration_display : undefined,
    description: recording.description,
    source,
    watch_progress: 'watch_progress' in recording ? recording.watch_progress ?? null : null,
  }
}

function normalizeUploadedRecording(recording: ApiS3Recording | ApiRecordingItem): S3Recording {
  return {
    id: Number(recording.id),
    learning_path: recording.learning_path,
    learning_label: recording.learning_label,
    legacy_item_key: recording.legacy_item_key,
    cohort_id: recording.cohort_id,
    title: recording.title,
    description: recording.description,
    duration_seconds: recording.duration_seconds ?? null,
    duration_display: recording.duration_display ?? null,
    file_size_display: recording.file_size_display ?? '',
    recorded_date: recording.recorded_date ?? null,
    created_at: recording.created_at ?? '',
    source: 'uploaded',
    watch_progress: recording.watch_progress ?? null,
  }
}

export function Recordings() {
  const { v2 } = useStudentExperience()
  const location = useLocation()
  const activityReturn = activityReturnPath(new URLSearchParams(location.search).get('return_to'))
  const [{ source: requestedTab, recording: requestedRecording }, setUrlState] = useUrlState(RECORDINGS_URL)
  // Read at load time only: choosing a recording updates the URL without fetching the list again.
  const requestedAtLoad = useRef(requestedRecording)
  requestedAtLoad.current = requestedRecording
  const requestGeneration = useRef(0)
  const { user, enrollments, schoolFeatures } = useAuthContext()
  const { selectedCohortId, cohorts = [] } = useCohortContext()
  const navigate = useNavigate()
  const legacyInbox = v2 ? legacyInboxReturnContext(location.state) : null
  const legacyReturnTo = legacyInbox?.returnTo
  useEffect(() => {
    if (legacyReturnTo) navigate(`${location.pathname}${location.search}`, { replace: true, state: { returnTo: legacyReturnTo, returnLabel: 'Notifications' } })
  }, [legacyReturnTo, location.pathname, location.search, navigate])
  const isStaff = Boolean(user?.is_staff)
  const paused = useSelectedCoursePaused(selectedCohortId)
  const todayPath = isStaff ? '/admin' : v2 && selectedCohortId ? `/dashboard?cohort_id=${selectedCohortId}` : '/dashboard'
  const originBack = useBackLink({ returnTo: todayPath, returnLabel: 'Today' }, { legacyInbox: v2 })
  const backTo = v2 || isStaff ? originBack.to : todayPath
  const backLabel = v2 || isStaff ? originBack.label : 'Back to Today'
  const isAlumniLibrary = !isStaff && isAlumniOnlyEnrollment(enrollments)
  const [legacyRecordings, setLegacyRecordings] = useState<LegacyRecording[]>([])
  const [s3Recordings, setS3Recordings] = useState<S3Recording[]>([])
  const [loading, setLoading] = useState(true)
  const [capabilities, setCapabilities] = useState<LearnerCapabilities | undefined>()
  const [pause, setPause] = useState<{ cohortId: number; since: string | null } | null>(null)
  const pausedBanner = paused && <PausedLearningBanner cohortId={selectedCohortId} pausedSince={pause?.cohortId === selectedCohortId ? pause?.since ?? null : null} />
  const [loadError, setLoadError] = useState<string | null>(null)
  const [showingSavedData, setShowingSavedData] = useState(false)
  const [selectedItem, setSelectedItem] = useState<RecordingItem | null>(null)
  const [query, setQuery] = useUrlSearch('q')
  const [statusFilter, setStatusFilter] = useState<WatchStatusFilter>('all')
  const [playlistCollapsed, setPlaylistCollapsed] = useState(false)
  const playerRef = useRef<VideoPlayerHandle>(null)
  const [copyFeedback, setCopyFeedback] = useState<{ key: string; kind: 'copied' | 'fallback'; text: string } | null>(null)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const copyAttemptRef = useRef(0)
  const selectedKey = selectedItem ? recordingKey(selectedItem) : null
  useLayoutEffect(() => {
    copyAttemptRef.current += 1
    if (copyTimerRef.current) {
      clearTimeout(copyTimerRef.current)
      copyTimerRef.current = null
    }
    setCopyFeedback(null)
  }, [selectedKey])
  useEffect(() => () => {
    copyAttemptRef.current += 1
    if (copyTimerRef.current) clearTimeout(copyTimerRef.current)
  }, [])
  // The playlist only collapses on phones and tablets; on wide desktop it sits beside the player.
  const isDesktop = useMediaQuery('(min-width: 1280px)')
  // A tab with nothing in it (or one this cohort doesn't use) shows All.
  const activeTab: RecordingTab = requestedTab === 'all' || allRecordingsForTab(requestedTab, s3Recordings, legacyRecordings).length > 0 ? requestedTab : 'all'
  const setActiveTab = (tab: RecordingTab) => setUrlState({ source: tab })
  const selectRecording = (item: RecordingItem) => {
    setSelectedItem(item)
    // Replaces: picking a video is like scrolling the playlist, and Back still leaves the page.
    setUrlState({ recording: recordingKey(item) }, { history: 'replace' })
  }

  const loadRecordings = useCallback(() => {
    const generation = ++requestGeneration.current
    setLoading(true)
    setCapabilities(undefined)
    if (!isStaff && selectedCohortId) api.getDashboard(selectedCohortId).then((res) => {
      if (generation !== requestGeneration.current || !res.data || res.fromCache) return
      const dashboard = res.data.dashboard
      setCapabilities(dashboard.capabilities)
      if (dashboard.cohort?.id === selectedCohortId) setPause({ cohortId: selectedCohortId, since: dashboard.paused_since ?? null })
    }).catch(() => { /* No verified capabilities: playback remains read only. */ })
    setLegacyRecordings([])
    setS3Recordings([])
    setSelectedItem(null)
    setLoadError(null)
    setShowingSavedData(false)

    api.getRecordings(selectedCohortId ?? undefined).then((res) => {
      if (generation !== requestGeneration.current) return
      if (res.data) {
        const normalizedItems = res.data.items || []
        const legacy: LegacyRecording[] = normalizedItems.length > 0
          ? normalizedItems
              .filter((recording) => recording.source !== 'uploaded')
              .map(normalizeLegacyRecording)
          : (res.data.recordings || []).map(normalizeLegacyRecording)
        const s3: S3Recording[] = normalizedItems.length > 0
          ? normalizedItems
              .filter((recording) => recording.source === 'uploaded')
              .map(normalizeUploadedRecording)
          : (res.data.s3_recordings || []).map(normalizeUploadedRecording)
        setLegacyRecordings(legacy)
        setS3Recordings(s3)
        setSelectedItem(recordingFor(requestedAtLoad.current, s3, legacy))
        setShowingSavedData(Boolean(res.fromCache))
        setLoadError(res.fromCache ? res.error : null)
      } else {
        setLoadError(res.error || 'Unable to load recordings right now.')
      }
      setLoading(false)
    }).catch((error: unknown) => {
      if (generation !== requestGeneration.current) return
      setLoadError(error instanceof Error ? error.message : 'Unable to load recordings right now.')
      setLoading(false)
    })
  }, [selectedCohortId, isStaff])

  // Only the alumni library waits for a named recording; choosing one never reloads the list.
  const waitingForRecording = isAlumniLibrary && !requestedRecording
  useEffect(() => {
    if (waitingForRecording) return
    loadRecordings()
    return () => { requestGeneration.current += 1 }
  }, [waitingForRecording, loadRecordings])

  // Back or a link changed the recording in the URL: open it from the loaded list. With no
  // recording in the URL (Back to plain /recordings) that is the default the page opened on.
  useEffect(() => {
    if (loading) return
    const target = recordingFor(requestedRecording, s3Recordings, legacyRecordings)
    if ((target ? recordingKey(target) : null) === (selectedItem ? recordingKey(selectedItem) : null)) return
    setSelectedItem(target)
  }, [requestedRecording, loading])

  const allRecordings = useMemo<RecordingItem[]>(() => {
    if (activeTab === 'uploaded') return s3Recordings
    if (activeTab === 'youtube') return legacyRecordings.filter((recording) => recording.source === 'youtube')
    if (activeTab === 'external') return legacyRecordings.filter((recording) => recording.source === 'external')
    return [...s3Recordings, ...legacyRecordings]
  }, [s3Recordings, legacyRecordings, activeTab])

  const hasWatchProgress = useMemo(
    () => [...s3Recordings, ...legacyRecordings].some((item) => item.watch_progress != null),
    [s3Recordings, legacyRecordings],
  )

  const continueWatching = useMemo<RecordingItem | null>(() => {
    // Only uploaded recordings resume at their saved timestamp in VideoPlayer.
    const inProgress = s3Recordings.filter(
      (item) => item.watch_progress && !item.watch_progress.completed && item.watch_progress.progress_percentage > 0,
    )
    if (inProgress.length === 0) return null
    return [...inProgress].sort((a, b) =>
      (b.watch_progress?.last_watched_at || '').localeCompare(a.watch_progress?.last_watched_at || ''),
    )[0]
  }, [s3Recordings])

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase()
    return allRecordings.filter((r) => {
      if (statusFilter === 'watched' && !r.watch_progress?.completed) return false
      if (statusFilter === 'in_progress' && !(r.watch_progress && !r.watch_progress.completed && r.watch_progress.progress_percentage > 0)) return false
      if (statusFilter === 'unwatched' && Boolean(r.watch_progress && (r.watch_progress.completed || r.watch_progress.progress_percentage > 0))) return false
      if (!q) return true
      return r.title.toLowerCase().includes(q) || (r.description || '').toLowerCase().includes(q)
    })
  }, [allRecordings, query, statusFilter])

  const handleProgressUpdate = useCallback((data: Partial<NonNullable<S3Recording['watch_progress']>>) => {
    if (!selectedItem || typeof selectedItem.id !== 'number') return
    const update = <T extends RecordingItem>(r: T): T => {
      if (r.id !== selectedItem.id) return r
      const base = r.watch_progress || { last_position_seconds: 0, total_watched_seconds: 0, progress_percentage: 0, completed: false, last_watched_at: null }
      return { ...r, watch_progress: { ...base, ...data } }
    }
    if (selectedItem.source === 'uploaded') setS3Recordings(prev => prev.map(update) as S3Recording[])
    else setLegacyRecordings(prev => prev.map(update) as LegacyRecording[])
  }, [selectedItem])

  const liveSelectedItem = useMemo<RecordingItem | null>(() => {
    if (!selectedItem) return null
    if (selectedItem.source === 'uploaded') {
      return s3Recordings.find(r => r.id === selectedItem.id) || selectedItem
    }
    return legacyRecordings.find(r => r.id === selectedItem.id) || selectedItem
  }, [legacyRecordings, selectedItem, s3Recordings])

  const selectedId = typeof liveSelectedItem?.id === 'number' ? liveSelectedItem.id : null
  const recordingCohortId = liveSelectedItem?.cohort_id ?? null
  const plays = useMemo(() => {
    if (isStaff || !schoolFeatures?.public_recording_links || !recordingCohortId || !selectedId) return
    return recordingPlays(playId => { void api.reportRecordingPlay(recordingCohortId, selectedId, playId) })
  }, [isStaff, schoolFeatures?.public_recording_links, recordingCohortId, selectedId])
  const selectedHelpContext = useMemo(() => {
    if (!liveSelectedItem || !recordingCohortId) return null
    if (typeof liveSelectedItem.id === 'number') return { source: 'primary' as const, id: liveSelectedItem.id }
    const ordinal = Number(String(liveSelectedItem.id).split('-').at(-1))
    if (!Number.isInteger(ordinal) || ordinal < 1) return null
    return { source: 'legacy' as const, id: ordinal - 1 }
  }, [liveSelectedItem, recordingCohortId])

  const fetchSelectedStreamUrl = useCallback(async () => {
    if (!recordingCohortId || !selectedId) return null
    const res = await api.getRecordingStreamUrl(recordingCohortId, selectedId)
    return res.data?.stream_url || null
  }, [recordingCohortId, selectedId])

  const saveSelectedProgress = useCallback((data: import('../../components/shared/VideoPlayer').VideoProgressData) => {
    if (!selectedId || capabilities?.can_submit !== true || capabilities.read_only) return
    const generation = requestGeneration.current
    api.updateWatchProgress({ recording_id: selectedId, ...data }).then(res => {
      if (generation === requestGeneration.current && res.data?.watch_progress) handleProgressUpdate(res.data.watch_progress)
    })
  }, [selectedId, handleProgressUpdate, capabilities])

  if (isAlumniLibrary && !requestedRecording) return <Navigate to="/materials" replace />
  if (loading) return <LoadingSpinner message="Loading recordings..." />

  const todayBack = v2 ? <Link to={backTo} state={RESTORE_LIST_STATE} className="app-link inline-flex min-h-11 items-center">{backLabel}</Link> : undefined

  const activityBack = activityReturn ? <Link to={activityReturn} state={RESTORE_LIST_STATE} className="app-link inline-flex min-h-11 items-center">Back to Activity</Link> : todayBack

  const staffScope = isStaff && cohorts.length > 0 ? (
    <ScopeControl
      value={selectedCohortId ? String(selectedCohortId) : ''}
      options={cohortScopeOptions(cohorts)}
      onChange={(value) => {
        const nextId = value ? Number(value) : null
        const params = new URLSearchParams(location.search)
        if (nextId) params.set('cohort_id', String(nextId))
        else params.delete('cohort_id')
        params.delete('recording')
        const search = params.toString()
        navigate(
          { pathname: location.pathname, search: search ? `?${search}` : '' },
          { replace: true, state: location.state },
        )
      }}
    />
  ) : undefined

  if (requestedRecording && !selectedItem && !loadError) {
    return (
      <div className="app-page">
        {isStaff && (
          <PageHeader
            title="Class recordings"
            scope={staffScope}
          />
        )}
        <EmptyState
          headingLevel={isStaff ? 2 : 1}
          action={activityBack}
          icon={Film}
          title="Recording unavailable"
          description="This recording is no longer available in the cohort named in this link."
        />
      </div>
    )
  }

  const totalCount = s3Recordings.length + legacyRecordings.length
  if (loadError && totalCount === 0) {
    return (
      <div className="app-page">
        {isStaff && (
          <PageHeader
            title="Class recordings"
            scope={staffScope}
          />
        )}
        <EmptyState
          headingLevel={isStaff ? 2 : 1}
          icon={WifiOff}
          title="Could not load recordings"
          description={loadError}
          action={
            <div>{activityBack}<Button onClick={loadRecordings}>
              <RefreshCw className="h-4 w-4" aria-hidden="true" />
              Try again
            </Button></div>
          }
        />
      </div>
    )
  }

  if (totalCount === 0) {
    return (
      <div className="app-page">
        {pausedBanner}
        {isStaff && (
          <PageHeader
            title="Class recordings"
            description="0 recordings available"
            scope={staffScope}
          />
        )}
        <EmptyState headingLevel={isStaff ? 2 : 1}
          icon={PlayCircle}
          action={activityBack}
          title={paused ? 'No recordings available before your pause' : 'No recordings yet'}
          description={paused ? 'Recordings published before you paused appear here.' : isStaff ? 'Choose another cohort above or upload recordings from a cohort page.' : 'Class recordings will appear here once your instructor adds them.'}
        />
      </div>
    )
  }

  const sourceGroupCount = [
    s3Recordings.length > 0,
    legacyRecordings.some((recording) => recording.source === 'youtube'),
    legacyRecordings.some((recording) => recording.source === 'external'),
  ].filter(Boolean).length
  const showTabs = sourceGroupCount > 1
  const Header = v2 || isStaff ? 'div' : 'header'
  const watchedSummary = isStaff ? '' : ` · ${[...s3Recordings, ...legacyRecordings].filter(r => r.watch_progress?.completed).length} watched`

  return (
    <div className="app-page">
      {pausedBanner}
      {!paused && capabilities?.read_only && <p className="rounded-2xl border border-line bg-surface-sunken p-4 font-semibold text-ink">Past course · review only</p>}
      {showingSavedData && (
        <div className="rounded-2xl border border-warning-line bg-warning-soft px-4 py-3 text-sm text-warning-ink">
          Showing saved recordings while your connection catches up.
        </div>
      )}
      <Header>
        <Link to={activityReturn || backTo} state={activityReturn ? RESTORE_LIST_STATE : undefined} className="mb-2 inline-flex min-h-11 items-center gap-1 rounded-xl px-2 text-sm font-semibold text-ink-secondary transition-colors duration-150 hover:bg-surface-sunken hover:text-ink active:bg-line/70">
          <ArrowLeft className="h-4 w-4" aria-hidden="true" />
          {activityReturn ? 'Back to activity' : backLabel}
        </Link>
        {v2 || isStaff ? (
          <PageHeader
            eyebrow={isStaff ? undefined : 'Replay and review'}
            title="Class recordings"
            description={<>{totalCount} recording{totalCount !== 1 ? 's' : ''} available{watchedSummary}</>}
            scope={staffScope}
          />
        ) : <>
        <p className="app-eyebrow">Replay and review</p>
        <h1 className="app-title mt-2">Class recordings</h1>
        <p className="app-description mt-2 tabular-nums">
          {totalCount} recording{totalCount !== 1 ? 's' : ''} available
          {watchedSummary}
        </p>
        </>}
      </Header>

      {!isStaff && continueWatching && recordingKey(continueWatching) !== (liveSelectedItem ? recordingKey(liveSelectedItem) : null) && (
        <section
          aria-label="Continue watching"
          className="app-surface flex flex-wrap items-center justify-between gap-4 p-4"
        >
          <div className="flex min-w-0 flex-1 items-center gap-3">
            <span className="flex h-11 w-11 shrink-0 items-center justify-center rounded-xl bg-surface-sunken text-ink">
              <PlayCircle className="h-5 w-5" aria-hidden="true" />
            </span>
            <div className="min-w-0 flex-1">
              <p className="text-xs font-semibold uppercase tracking-wide text-ink-muted">Continue watching</p>
              <p className="truncate text-sm font-semibold text-ink">{continueWatching.title}</p>
              <div className="mt-1.5 flex items-center gap-2">
                <div className="h-1.5 w-28 overflow-hidden rounded-full bg-line">
                  <div className="h-full rounded-full bg-action-primary" style={{ width: `${Math.round(continueWatching.watch_progress?.progress_percentage ?? 0)}%` }} />
                </div>
                <span className="text-xs tabular-nums text-ink-secondary">
                  {Math.round(continueWatching.watch_progress?.progress_percentage ?? 0)}%
                  {continueWatching.watch_progress?.last_position_seconds ? ` · ${formatTimestamp(continueWatching.watch_progress.last_position_seconds)}` : ''}
                </span>
              </div>
            </div>
          </div>
          <Button variant="primary" size="sm" onClick={() => selectRecording(continueWatching)}>
            Resume
          </Button>
        </section>
      )}

      <div className="flex flex-col gap-5 xl:flex-row">
        {/* Player area */}
        <div className="flex-1 min-w-0">
          {liveSelectedItem && liveSelectedItem.source === 'uploaded' && recordingCohortId ? (
            <div className="space-y-4">
              <VideoPlayer
                ref={playerRef}
                key={liveSelectedItem.id}
                title={liveSelectedItem.title}
                initialPosition={(selectedItem as S3Recording | null)?.watch_progress?.last_position_seconds || 0}
                initialTotalWatched={(selectedItem as S3Recording | null)?.watch_progress?.total_watched_seconds || 0}
                fetchStreamUrl={fetchSelectedStreamUrl}
                onSaveProgress={saveSelectedProgress}
                trackProgress={!isStaff && capabilities?.can_submit === true && !capabilities.read_only}
                onPlaybackStateChange={({ currentTime, playing }) => plays?.sample(currentTime, playing)}
                onSeeking={plays?.seek}
                onEnded={() => plays?.end(liveSelectedItem.duration_seconds ?? playerRef.current?.getDuration() ?? 0)}
                enablePageShortcuts
              />
              <div className="app-surface p-5">
                <div className="flex items-start justify-between gap-3">
                  <h2 className="min-w-0 text-lg font-semibold text-ink [overflow-wrap:anywhere]">{liveSelectedItem.title}</h2>
                  {liveSelectedItem.watch_progress?.completed && (
                    <Badge tone="success" icon={<CheckCircle2 className="h-3.5 w-3.5" aria-hidden="true" />}>Watched</Badge>
                  )}
                </div>
                <div className="mt-2 flex flex-wrap items-center gap-3 text-sm tabular-nums text-ink-secondary">
                  {liveSelectedItem.recorded_date && (
                    <span className="inline-flex items-center gap-1">
                      <CalendarDays className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
                      {formatDate(liveSelectedItem.recorded_date)}
                    </span>
                  )}
                  {liveSelectedItem.duration_display && <Badge icon={<Clock className="size-3" aria-hidden="true" />}>{liveSelectedItem.duration_display}</Badge>}
                  <span className="inline-flex items-center gap-1">
                    <Film className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
                    {liveSelectedItem.file_size_display}
                  </span>
                </div>
                {liveSelectedItem.watch_progress && !liveSelectedItem.watch_progress.completed && liveSelectedItem.watch_progress.progress_percentage > 0 && (
                  <div className="mt-3">
                    <div className="mb-1 flex items-center justify-between text-xs tabular-nums text-ink-secondary">
                      <span>{Math.round(liveSelectedItem.watch_progress.progress_percentage)}% watched</span>
                    </div>
                    <div className="h-1.5 overflow-hidden rounded-full bg-line">
                      <div className="h-full rounded-full bg-ink-secondary transition-[width] duration-200" style={{ width: `${liveSelectedItem.watch_progress.progress_percentage}%` }} />
                    </div>
                  </div>
                )}
                {liveSelectedItem.description && (
                  <p className="mt-3 text-sm leading-relaxed text-ink-secondary">{liveSelectedItem.description}</p>
                )}
              </div>
            </div>
          ) : liveSelectedItem && liveSelectedItem.source !== 'uploaded' ? (
            <LegacyPlayer recording={liveSelectedItem} plays={plays} />
          ) : null}
          {v2 && liveSelectedItem?.learning_path && <Link to={liveSelectedItem.learning_path} className="app-link mt-3 inline-flex min-h-11 items-center">{liveSelectedItem.learning_label || 'Open Learn'}</Link>}
          {liveSelectedItem && recordingCohortId && selectedHelpContext && (
            <div className="mt-3 flex flex-wrap items-center justify-end gap-2">
              {liveSelectedItem.source === 'uploaded' && (() => {
                const currentKey = recordingKey(liveSelectedItem)
                const activeFeedback = copyFeedback?.key === currentKey ? copyFeedback : null
                return (
                  <Button
                    variant="quiet"
                    size="sm"
                    onClick={async () => {
                      const attempt = ++copyAttemptRef.current
                      const ts = formatTimestamp(playerRef.current?.getCurrentTime() ?? liveSelectedItem.watch_progress?.last_position_seconds ?? 0)
                      let copied = false
                      try {
                        if (navigator.clipboard?.writeText) {
                          await navigator.clipboard.writeText(`${ts} — ${liveSelectedItem.title}`)
                          copied = true
                        }
                      } catch {
                        copied = false
                      }
                      if (copyAttemptRef.current !== attempt) return
                      setCopyFeedback({ key: currentKey, kind: copied ? 'copied' : 'fallback', text: ts })
                      if (copyTimerRef.current) clearTimeout(copyTimerRef.current)
                      copyTimerRef.current = setTimeout(() => {
                        if (copyAttemptRef.current === attempt) setCopyFeedback(null)
                      }, 3000)
                    }}
                  >
                    {activeFeedback?.kind === 'copied' ? <Check className="h-4 w-4 text-success-ink" aria-hidden="true" /> : <Link2 className="h-4 w-4" aria-hidden="true" />}
                    {activeFeedback?.kind === 'copied'
                      ? `Copied ${activeFeedback.text}`
                      : activeFeedback?.kind === 'fallback'
                        ? `Timestamp: ${activeFeedback.text}`
                        : 'Copy timestamp'}
                  </Button>
                )
              })()}
              <ContextualHelp
                capabilities={capabilities}
                key={`${liveSelectedItem.source}-${liveSelectedItem.id}`}
                cohortId={recordingCohortId}
                contextType="recording"
                contextSource={selectedHelpContext.source}
                contextId={selectedHelpContext.id}
                contextLabel={liveSelectedItem.title}
                contextPath={`${window.location.origin}/recordings?cohort_id=${recordingCohortId}&recording=${encodeURIComponent(String(liveSelectedItem.id))}`}
              />
            </div>
          )}
        </div>

        {/* Playlist sidebar */}
        <div className="shrink-0 xl:w-80">
          <div className="app-surface overflow-hidden xl:sticky xl:top-4 xl:flex xl:max-h-[calc(100dvh-2rem)] xl:flex-col">
            {isDesktop ? (
              <h2 className="flex min-h-11 shrink-0 items-center border-b border-line px-4 py-3 text-sm font-semibold tabular-nums text-ink">
                Playlist · {filtered.length}
              </h2>
            ) : (
              <h2>
                <button
                  type="button"
                  aria-expanded={!playlistCollapsed}
                  onClick={() => setPlaylistCollapsed(!playlistCollapsed)}
                  className="flex min-h-11 w-full items-center justify-between border-b border-line px-4 py-3 transition-colors duration-150 active:bg-surface-sunken"
                >
                  <span className="text-sm font-semibold tabular-nums text-ink">
                    Playlist · {filtered.length}
                  </span>
                  <span className="text-ink-muted" aria-hidden="true">
                    {playlistCollapsed ? <ChevronDown className="h-4 w-4" /> : <ChevronUp className="h-4 w-4" />}
                  </span>
                </button>
              </h2>
            )}

            <div className={`${playlistCollapsed ? 'hidden' : 'flex'} min-h-0 flex-1 flex-col xl:flex`}>
              {showTabs && (
                <div className="flex shrink-0 border-b border-line" role="group" aria-label="Recording source">
                  {(['all', 'uploaded', 'youtube', 'external'] as const)
                    .filter((tab) => tab === 'all' || allRecordingsForTab(tab, s3Recordings, legacyRecordings).length > 0)
                    .map(tab => (
                    <button
                      key={tab}
                      type="button"
                      aria-pressed={activeTab === tab}
                      onClick={() => setActiveTab(tab)}
                      className={`min-h-11 flex-1 px-3 py-2 text-xs font-semibold transition-colors duration-150 active:bg-surface-sunken ${
                        activeTab === tab ? 'tab-selected' : 'text-ink-secondary hover:text-ink'
                      }`}
                    >
                      {tab === 'all' ? 'All' : tab === 'uploaded' ? 'Uploaded' : tab === 'youtube' ? 'YouTube' : 'External'}
                    </button>
                  ))}
                </div>
              )}

              {!isStaff && hasWatchProgress && (
                <div className="flex shrink-0 flex-wrap gap-1.5 border-b border-line px-3 py-2.5" role="group" aria-label="Watch status">
                  {([
                    ['all', 'All'],
                    ['unwatched', 'Unwatched'],
                    ['in_progress', 'In progress'],
                    ['watched', 'Watched'],
                  ] as const).map(([value, label]) => (
                    <button
                      key={value}
                      type="button"
                      aria-pressed={statusFilter === value}
                      onClick={() => setStatusFilter(value)}
                      className={`min-h-11 rounded-full border px-3 text-xs font-semibold transition-colors duration-150 lg:min-h-9 ${
                        statusFilter === value
                          ? 'border-primary-soft-line bg-primary-soft text-primary-soft-ink'
                          : 'border-line bg-surface-raised text-ink-secondary hover:bg-surface-sunken hover:text-ink'
                      }`}
                    >
                      {label}
                    </button>
                  ))}
                </div>
              )}

              {allRecordings.length > 6 && (
                <div className="shrink-0 px-3 pt-3">
                  <div className="relative">
                    <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-ink-muted" aria-hidden="true" />
                    <input
                      type="text"
                      value={query}
                      onChange={(e) => setQuery(e.target.value)}
                      placeholder="Search recordings..."
                      aria-label="Search recordings"
                      className="app-control w-full pl-9"
                    />
                  </div>
                </div>
              )}

              <div className="max-h-112 min-h-0 flex-1 overflow-y-auto p-2 xl:max-h-none">
                {filtered.length === 0 ? (
                  <div className="py-6 text-center">
                    <p className="text-sm text-ink-secondary">No recordings match these filters.</p>
                    {(query || statusFilter !== 'all') && (
                      <Button variant="quiet" size="sm" className="mt-2" onClick={() => { setQuery(''); setStatusFilter('all') }}>
                        Clear filters
                      </Button>
                    )}
                  </div>
                ) : (
                  <div className="space-y-1">
                    {filtered.map((recording, idx) => {
                      const isActive = selectedItem?.id === recording.id && selectedItem?.source === recording.source
                      const isS3 = recording.source === 'uploaded'
                      const s3Rec = isS3 ? recording as S3Recording : null
                      const progress = recording.watch_progress
                      return (
                        <button
                          key={`${recording.source}-${recording.id}`}
                          type="button"
                          aria-current={isActive ? 'true' : undefined}
                          onClick={() => selectRecording(recording)}
                          className={`pressable min-h-11 w-full rounded-xl px-3 py-2.5 text-left ${
                            isActive
                              ? 'nav-selected'
                              : 'hover:bg-surface-sunken'
                          }`}
                        >
                          <div className="flex items-start gap-2.5">
                            <span className="mt-0.5 w-5 shrink-0 text-right text-xs font-medium tabular-nums text-ink-muted">
                              {idx + 1}
                            </span>
                            <div className="min-w-0 flex-1">
                              <p className={`truncate text-sm leading-snug text-ink ${isActive ? 'font-semibold' : 'font-medium'}`}>
                                {recording.title}
                              </p>
                              <div className="mt-0.5 flex flex-wrap items-center gap-2 tabular-nums">
                                {isS3 && s3Rec?.recorded_date && (
                                  <span className="text-xs text-ink-muted">{formatDate(s3Rec.recorded_date)}</span>
                                )}
                                {!isS3 && (recording as LegacyRecording).date && (
                                  <span className="text-xs text-ink-muted">{formatDate((recording as LegacyRecording).date)}</span>
                                )}
                                {recording.duration_display && <Badge icon={<Clock className="size-3" aria-hidden="true" />}>{recording.duration_display}</Badge>}
                                {!isS3 && (
                                  <span className="flex items-center gap-0.5 text-xs text-ink-muted">
                                    <ExternalLink className="h-3 w-3 shrink-0" aria-hidden="true" />
                                    {recording.source === 'youtube' ? 'YouTube' : recording.source === 'direct' ? 'Direct video' : recording.source === 'external' ? 'External' : recording.source[0].toUpperCase() + recording.source.slice(1)}
                                  </span>
                                )}
                              </div>
                              {progress && !progress.completed && progress.progress_percentage > 0 && (
                                <div className="mt-1.5 h-1 overflow-hidden rounded-full bg-line">
                                  <div className="h-full rounded-full bg-ink-secondary" style={{ width: `${progress.progress_percentage}%` }} />
                                </div>
                              )}
                            </div>
                            {progress?.completed ? (
                              <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0 text-success-ink" aria-label="Watched" />
                            ) : isActive ? (
                              <PlayCircle className="mt-0.5 h-4 w-4 shrink-0 text-ink-secondary" aria-hidden="true" />
                            ) : null}
                          </div>
                        </button>
                      )
                    })}
                  </div>
                )}
              </div>
            </div>
          </div>
        </div>
      </div>
    </div>
  )
}

function LegacyPlayer({ recording, plays }: { recording: LegacyRecording; plays?: ReturnType<typeof recordingPlays> }) {
  const youtubeId = extractYouTubeId(recording.url)
  const userId = useAuthContext().user?.id
  const iframeRef = useRef<HTMLIFrameElement>(null)
  useEffect(() => {
    if (!youtubeId || !iframeRef.current) return
    return connectYouTubePlayback(iframeRef.current, recording.id, userId, plays?.youtube)
  }, [recording.id, userId, youtubeId, plays])
  if (youtubeId) {
    return (
      <div className="space-y-4">
        <div className="relative w-full overflow-hidden rounded-2xl border border-line bg-media" style={{ paddingBottom: '56.25%' }}>
          <iframe
            ref={iframeRef}
            key={youtubeId}
            className="absolute inset-0 h-full w-full"
            src={`https://www.youtube-nocookie.com/embed/${youtubeId}?rel=0&modestbranding=1&enablejsapi=1&origin=${window.location.origin}`}
            title={recording.title}
            allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share"
            allowFullScreen
          />
        </div>
        <div className="app-surface p-5">
          <h2 className="min-w-0 text-lg font-semibold text-ink [overflow-wrap:anywhere]">{recording.title}</h2>
          <div className="mt-2 flex flex-wrap items-center gap-3 text-sm tabular-nums text-ink-secondary">
            {recording.date && (
              <span className="inline-flex items-center gap-1">
                <CalendarDays className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
                {formatDate(recording.date)}
              </span>
            )}
            {recording.duration_display && <Badge icon={<Clock className="size-3" aria-hidden="true" />}>{recording.duration_display}</Badge>}
            <a
              href={sanitizeUrl(recording.url)}
              target="_blank"
              rel="noopener noreferrer"
              className="app-link inline-flex min-h-11 items-center gap-1 lg:min-h-0"
            >
              <ExternalLink className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
              {recording.source === 'youtube' ? 'Watch on YouTube' : 'Open recording'}
            </a>
          </div>
          {recording.description && (
            <p className="mt-3 text-sm leading-relaxed text-ink-secondary">{recording.description}</p>
          )}
        </div>
      </div>
    )
  }

  return (
    <div className="space-y-4">
      <div className="flex items-center justify-center rounded-2xl border border-line bg-surface-sunken py-24">
        <div className="text-center">
          <PlayCircle className="mx-auto mb-3 h-12 w-12 text-ink-disabled" aria-hidden="true" />
          <p className="mb-3 text-sm text-ink-secondary">This recording can't be embedded.</p>
          <AnchorButton
            variant="primary"
            href={sanitizeUrl(recording.url)}
            target="_blank"
            rel="noopener noreferrer"
          >
            <ExternalLink className="h-4 w-4" aria-hidden="true" />
            Open recording
          </AnchorButton>
        </div>
      </div>
      <div className="app-surface p-5">
        <h2 className="min-w-0 text-lg font-semibold text-ink [overflow-wrap:anywhere]">{recording.title}</h2>
        {recording.duration_display && <Badge className="mt-2" icon={<Clock className="size-3" aria-hidden="true" />}>{recording.duration_display}</Badge>}
        {recording.description && (
          <p className="mt-2 text-sm text-ink-secondary">{recording.description}</p>
        )}
      </div>
    </div>
  )
}

function allRecordingsForTab(tab: RecordingTab, uploaded: S3Recording[], legacy: LegacyRecording[]): RecordingItem[] {
  if (tab === 'uploaded') return uploaded
  if (tab === 'youtube') return legacy.filter((recording) => recording.source === 'youtube')
  if (tab === 'external') return legacy.filter((recording) => recording.source !== 'youtube')
  return [...uploaded, ...legacy]
}
