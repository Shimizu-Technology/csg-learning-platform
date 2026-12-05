import { AttendanceHistory } from '../../components/attendance/AttendanceHistory'
import { AttendanceSummary } from '../../components/attendance/AttendanceSummary'
import type { AttendanceHistory as AttendanceHistoryData, AttendanceLearner } from '../../types/attendance'
import { showsTimeZoneSettings } from '../../lib/schoolTime'
import { TimeZoneSettings } from '../../components/shared/TimeZoneSettings'
import { useEffect, useState } from 'react'
import { Link, useLocation, useNavigate } from 'react-router-dom'
import { Eye } from 'lucide-react'
import { useAuthContext } from '../../contexts/AuthContext'
import { api, type ApiResponse } from '../../lib/api'
import { useSchoolBrand } from '../../lib/schoolBrand'
import { LoadingSpinner } from '../../components/shared/LoadingSpinner'
import { LessonTitle } from '../../components/shared/LessonTitle'
import { LoadError } from '../../components/shared/LoadError'
import { MarkdownRenderer } from '../../components/shared/MarkdownRenderer'

type Cohort = {
  id: number
  name: string
  curriculum_name: string
  active_count: number
  grade_progress_csv_available: boolean
  attendance_available?: boolean
  modules: { id: number; name: string; lessons: { id: number; title: string }[] }[]
}
type Person = { id: number; full_name: string }
type FileItem = { id: number; title: string; kind: string; external_url?: string }
type Recording = { id: number; title: string; source: string; url?: string }
type Submission = {
  id: number
  user_name: string
  content_block_title: string
  grade?: string
  feedback?: string
  text?: string
  rubric?: { criteria: { id: number; title: string; rating?: string; feedback?: string }[] }
}

const sections = ['Roster', 'Grading', 'Files', 'Recordings', 'Meetings']
const linkStyle = 'inline-flex min-h-11 items-center rounded-xl px-3 py-2 font-semibold text-link underline underline-offset-4'
const card = 'rounded-2xl border border-line bg-surface-raised p-4 sm:p-6'
const cohortPath = (id: string | number) => `/cohorts/${id}`

function externalLink(value: string | undefined) {
  if (!value) return undefined
  try {
    const url = new URL(value)
    return url.protocol === 'https:' || url.protocol === 'http:' ? url.href : undefined
  } catch {
    return undefined
  }
}

export function ObserverWorkspace() {
  const { schoolSlug, schools, selectSchool, signOut, user, deviceZone, updateTimeZone } = useAuthContext()
  const showProfile = Boolean(user && updateTimeZone && showsTimeZoneSettings(Boolean(schoolSlug), user.time_zone, deviceZone))
  const [failedSchoolSlug, setFailedSchoolSlug] = useState<string | null>(null)
  const [switchingSchool, setSwitchingSchool] = useState(false)
  const brand = useSchoolBrand()
  const { pathname, search } = useLocation()
  const navigate = useNavigate()
  const query = new URLSearchParams(search)
  const path = pathname.replace(/^\/admin(?=\/|$)/, '') || '/'
  const cohortId = path.match(/^\/cohorts\/(\d+)(?:\/|$)/)?.[1] ?? query.get('cohort_id')?.match(/^\d+$/)?.[0]
  const back = cohortId ? cohortPath(cohortId) : '/dashboard'
  const tab = path === back ? query.get('tab') : null
  const tabPaths = { overview: '', learning: '', students: '/roster', files: '/files', schedule: '/schedule', recordings: '/recordings' }
  const view = tab ? (Object.hasOwn(tabPaths, tab) ? `${path}${tabPaths[tab as keyof typeof tabPaths]}` : `${path}/unavailable`) : path

  async function switchSchool(slug: string) {
    setFailedSchoolSlug(null)
    setSwitchingSchool(true)
    try {
      if (await selectSchool?.(slug)) {
        void navigate('/dashboard')
      } else {
        setFailedSchoolSlug(slug)
      }
    } catch {
      setFailedSchoolSlug(slug)
    } finally {
      setSwitchingSchool(false)
    }
  }

  return (
    <div className="min-h-svh bg-surface-page text-ink">
      <header className="border-b border-line bg-surface-raised">
        <div className="mx-auto flex max-w-5xl flex-wrap items-center justify-between gap-x-4 px-4 py-3 sm:px-8">
          <Link className="flex min-h-11 items-center gap-3 font-bold" to="/dashboard">
            {brand.logoSrc && <img src={brand.logoSrc} alt="" className="size-8 object-contain" />}
            {brand.schoolName}
          </Link>
          <div className="flex flex-wrap items-center gap-x-3">
            <span className="inline-flex items-center gap-2 text-sm text-ink-secondary"><Eye size={16} aria-hidden /> View only</span>
            {schools && schools.length > 1 && (
              <select aria-label="Switch school" value={schoolSlug ?? ''} disabled={switchingSchool}
                onChange={(event) => void switchSchool(event.target.value)}
                className="min-h-11 max-w-44 rounded-xl border border-line bg-surface-raised px-2 text-sm">
                {schools.map((school) => <option value={school.slug} key={school.slug}>{school.name}</option>)}
              </select>
            )}
            {showProfile && <Link to="/profile" className={linkStyle}>Profile</Link>}
            <button type="button" className={linkStyle} onClick={() => void signOut?.()}>Sign out</button>
          </div>
        </div>
      </header>
      <main className="mx-auto max-w-5xl space-y-5 px-4 py-7 sm:px-8 sm:py-10">
        {failedSchoolSlug && <div role="alert" className={card}>
          <p>Couldn’t switch schools.</p>
          <button type="button" className={linkStyle} onClick={() => void switchSchool(failedSchoolSlug)}>Try again</button>
        </div>}
        {view === '/profile' && showProfile && <TimeZoneSettings />}
        {(view !== '/profile' || !showProfile) && <ObserverPage key={`${schoolSlug}:${view}:${cohortId ?? ''}`} path={view} back={back} cohortId={cohortId} />}
      </main>
    </div>
  )
}

function ViewOnly({ back }: { back: string }) {
  return <section className={card}>
    <h1 className="text-2xl font-bold">View only</h1>
    <p className="mt-2 text-ink-secondary">This page isn't available with observer access.</p>
    <Link className={linkStyle} to={back}>Back to cohort overview</Link>
  </section>
}

function Read<T>({ endpoint, back, children }: { endpoint: string; back: string; children: (data: T) => React.ReactNode }) {
  const { syncSession } = useAuthContext()
  const [response, setResponse] = useState<ApiResponse<T>>()
  useEffect(() => {
    const controller = new AbortController()
    void api.getObserverData<T>(endpoint, controller.signal).then((result) => {
      if (!controller.signal.aborted) setResponse(result)
    })
    return () => controller.abort()
  }, [endpoint])
  if (!response) return <LoadingSpinner message="Loading…" fullScreen={false} />
  if (response.errorCode === 'observer_acknowledgement_required') return (
    <p role="status">{response.error} <button type="button" className={linkStyle} onClick={() => void syncSession()}>Refresh access</button></p>
  )
  if (response.status === 404 || response.errorCode === 'observer_read_only') return <ViewOnly back={back} />
  if (!response.data) return <p role="status">This information could not be loaded.</p>
  return children(response.data)
}

function AttendanceNotifications() {
  type Notices = { notifications: { id: number; title: string; body: string; path: string }[] }
  const [response, setResponse] = useState<ApiResponse<Notices>>()
  const [attempt, setAttempt] = useState(0)
  useEffect(() => {
    const controller = new AbortController()
    void api.getObserverData<Notices>('/observer/attendance/notifications', controller.signal)
      .then((result) => {
        if (!controller.signal.aborted) setResponse(result)
      }).catch(() => {
        if (!controller.signal.aborted) setResponse({ data: null, error: 'Attendance notifications could not be loaded.' })
      })
    return () => controller.abort()
  }, [attempt])
  if (response?.errorCode === 'feature_disabled') return null
  const notices = response?.data?.notifications
  if (notices?.length === 0) return null
  return <section className={card}>
    <h2 className="text-xl font-bold">Attendance notifications</h2>
    {!response && <LoadingSpinner message="Loading attendance notifications…" fullScreen={false} />}
    {response && !notices && <LoadError error={response.error || 'Attendance notifications could not be loaded.'} retry={() => {
      setResponse(undefined)
      setAttempt((value) => value + 1)
    }} />}
    {notices && <ul className="divide-y divide-line">
      {notices.map((notice) => <li key={notice.id}>
        <Link className={linkStyle} to={notice.path}>{notice.title}</Link>
        <p className="px-3 pb-2 text-sm text-ink-secondary">{notice.body}</p>
      </li>)}
    </ul>}
  </section>
}

function ObserverPage({ path, cohortId, back }: { path: string; cohortId?: string; back: string }) {
  const [page, setPage] = useState(1)
  const cohort = cohortId ? `/cohorts/${cohortId}` : ''
  const query = cohortId ? `?cohort_id=${cohortId}` : ''
  const neutralBack = path === cohort ? '/dashboard' : back
  if (['/', '/dashboard', '/cohorts'].includes(path)) {
    return <>
      <h1 className="text-3xl font-bold">School overview</h1>
      <Read<{ cohort_count: number; learner_count: number }> endpoint="/dashboard" back="/cohorts">
        {(summary) => <p className="text-ink-secondary">{summary.cohort_count} {summary.cohort_count === 1 ? 'cohort' : 'cohorts'} · {summary.learner_count} {summary.learner_count === 1 ? 'learner' : 'learners'}</p>}
      </Read>
      <Read<{ cohorts: Cohort[] }> endpoint="/cohorts" back="/dashboard">
        {({ cohorts }) => cohorts.length ? <>
          {cohorts.some((item) => item.attendance_available) && <AttendanceNotifications />}
          <div className="grid gap-4 sm:grid-cols-2">
          {cohorts.map((item) => <section key={item.id} className={card}>
            <h2 className="text-xl font-bold"><Link className={linkStyle} to={cohortPath(item.id)}>{item.name}</Link></h2>
            <p className="text-sm text-ink-secondary">{item.curriculum_name} · {item.active_count} active learners</p>
          </section>)}
        </div></> : <p>No cohorts yet.</p>}
      </Read>
    </>
  }

  if (path === cohort && cohortId) {
    return <Read<{ cohort: Cohort }> endpoint={cohort} back={neutralBack}>{({ cohort: item }) => <>
      <Link className={linkStyle} to="/dashboard">School overview</Link>
      <h1 className="text-3xl font-bold">{item.name}</h1>
      <nav aria-label="Cohort views" className="flex flex-wrap gap-2">
        {(item.attendance_available ? [...sections, 'Attendance'] : sections).map((section) => <Link className={`${linkStyle} border border-line`} to={`${cohort}/${section.toLowerCase()}`} key={section}>{section}</Link>)}
      </nav>
      <section className={`${card} space-y-4`}>
        <h2 className="text-xl font-bold">Curriculum outline</h2>
        {item.modules.map((module) => <div key={module.id}>
          <h3><Link className={linkStyle} to={`/modules/${module.id}${query}`}>{module.name}</Link></h3>
          <Link className={linkStyle} to={`${cohort}/modules/${module.id}/grading`}>View {module.name} grades</Link>
          <ul>{module.lessons.map((lesson) => <li key={lesson.id}><Link className={linkStyle} to={`/lessons/${lesson.id}${query}`}><LessonTitle id={lesson.id}>{lesson.title}</LessonTitle></Link></li>)}</ul>
        </div>)}
      </section>
    </>}</Read>
  }

  const attendanceLearner = path.match(/^\/cohorts\/\d+\/attendance\/learners\/(\d+)$/)?.[1]
  if (cohortId && attendanceLearner) {
    return <Read<AttendanceHistoryData> endpoint={`/observer${cohort}/attendance/learners/${attendanceLearner}`} back={`${back}/attendance`}>
      {(data) => <Page title={data.full_name} back={`${back}/attendance`} backLabel="Back to attendance"><AttendanceHistory data={data} cohortId={Number(cohortId)} showFlag /></Page>}
    </Read>
  }
  if (cohortId && path === `${cohort}/attendance`) {
    return <Read<{ learners: AttendanceLearner[] }> endpoint={`/observer${cohort}/attendance/summary`} back={back}>
      {({ learners }) => <Page title="Attendance" back={back}>
        <section className={card}><AttendanceSummary learners={learners} learnerLink={(learner) =>
          <Link className={linkStyle} to={`${cohort}/attendance/learners/${learner.enrollment_id}`}>{learner.full_name}</Link>
        } /></section>
      </Page>}
    </Read>
  }

  const moduleId = path.match(/^\/modules\/(\d+)$/)?.[1]
  const gridModule = path.match(/^\/cohorts\/\d+\/modules\/(\d+)\/grading$/)?.[1]
  if (moduleId) return <Read<{ module: { name: string; lessons: { id: number; title: string }[] } }> endpoint={`/modules/${moduleId}${query}`} back={back}>
    {({ module }) => <Page title={module.name} back={back}>
      <Rows empty="No published lessons." items={module.lessons.map((item) => ({
        id: item.id, label: item.title, detail: '', path: `/lessons/${item.id}${query}`,
      }))} />
    </Page>}
  </Read>
  if (gridModule) return <Read<{ module_name: string; students: { user_id: number; full_name: string; graded: number; submitted: number }[]; submissions: Submission[] }>
    endpoint={`${cohort}/modules/${gridModule}/submissions`} back={back}>
    {(grid) => <Page title={`${grid.module_name} grading`} back={back}>
      <Rows empty="No learners enrolled." items={grid.students.map((item) => ({
        id: item.user_id, label: item.full_name, detail: `${item.submitted} submitted · ${item.graded} graded`, path: `${cohort}/roster/${item.user_id}`,
      }))} />
      <h2 className="text-xl font-bold">Submissions</h2>
      <Rows empty="No submissions." items={grid.submissions.map((item) => ({
        id: item.id, label: item.content_block_title, detail: `${item.user_name} · ${item.grade || 'Awaiting grade'}`, path: `/submissions/${item.id}${query}`,
      }))} />
    </Page>}
  </Read>
  const lesson = path.match(/^\/lessons\/(\d+)$/)?.[1]
  const submission = path.match(/^\/submissions\/(\d+)$/)?.[1]
  const learner = path.match(/^\/cohorts\/\d+\/(?:roster|students)\/(\d+)$/)?.[1]
  const file = path.match(/^\/cohorts\/\d+\/files\/(\d+)$/)?.[1]
  if (lesson) {
    return <Read<{ lesson: { title: string; content_blocks: { id: number; title?: string; body?: string; video_url?: string; has_s3_video?: boolean; knowledge_check?: { prompt: string; options: string[] } }[] } }> endpoint={`/lessons/${lesson}${query}`} back={back}>
      {({ lesson: detail }) => <Page title={detail.title} back={back}>
        {detail.content_blocks.map((block) => <section key={block.id} className={card}>
          {block.title && <h2 className="text-lg font-bold">{block.title}</h2>}
          {block.body && <MarkdownRenderer content={block.body} />}
          {block.knowledge_check && <div className="space-y-2">
            <p>{block.knowledge_check.prompt}</p>
            <ul className="list-disc pl-5">
              {block.knowledge_check.options.map((option, index) => <li key={index}>{option}</li>)}
            </ul>
          </div>}
          {block.has_s3_video ? <Download label="Watch video" back={back} load={async () => {
            const result = await api.getContentBlockVideoStream(block.id, cohortId ? Number(cohortId) : undefined)
            const url = externalLink(result.data?.stream_url)
            if (url) window.location.assign(url)
            return result
          }} /> : block.video_url && <a className={linkStyle} href={externalLink(block.video_url)}>Watch video</a>}
        </section>)}
      </Page>}
    </Read>
  }
  if (submission) {
    return <Read<{ submission: Submission }> endpoint={`/submissions/${submission}`} back={back}>
      {({ submission: item }) => <Page title={item.content_block_title} back={back}>
        <p>{item.user_name} · {item.grade || 'Awaiting grade'}</p>
        {item.text && <section className={card}><MarkdownRenderer content={item.text} variant="written" /></section>}
        {item.feedback && <section className={card}><h2 className="font-bold">Feedback</h2><MarkdownRenderer content={item.feedback} variant="written" /></section>}
        {item.rubric?.criteria.map((criterion) => <section key={criterion.id} className={card}>
          <h2 className="font-bold">{criterion.title}</h2>
          <p>{criterion.rating}</p><p>{criterion.feedback}</p>
        </section>)}
      </Page>}
    </Read>
  }
  if (learner) {
    return <Read<{ overall: { percentage: number }; modules: { id: number; name: string; progress_percentage: number; lessons: { id: number; title: string; completed: boolean }[] }[] }>
      endpoint={`/progress/student/${learner}${query}`} back={back}>
      {(progress) => <Page title="Learner progress" back={back}>
        <p>{progress.overall.percentage}% complete</p>
        {progress.modules.map((module) => <section key={module.id} className={card}>
          <h2 className="font-bold">{module.name} · {module.progress_percentage}%</h2>
          <ul>{module.lessons.map((item) => <li key={item.id}><Link className={linkStyle} to={`/lessons/${item.id}${query}`}>{item.title}</Link>{item.completed ? 'Complete' : ''}</li>)}</ul>
        </section>)}
      </Page>}
    </Read>
  }
  if (file && cohortId) return <Read<{ file: FileItem; doc_content: string }> endpoint={`${cohort}/files/${file}/doc`} back={back}>
    {(doc) => <Page title={doc.file.title} back={back}><section className={card}><MarkdownRenderer content={doc.doc_content} /></section></Page>}
  </Read>
  if (cohortId && path === `${cohort}/roster`) {
    return <Read<{ enrollments: { id: number; status: string; user: Person }[] }> endpoint={`${cohort}/enrollments`} back={back}>
      {({ enrollments }) => <Page title="Roster" back={back}><Rows empty="No learners enrolled." items={enrollments.map((entry) => ({
        id: entry.id, label: entry.user.full_name, detail: entry.status, path: `${cohort}/roster/${entry.user.id}`,
      }))} /></Page>}
    </Read>
  }
  if (path === '/grading' || (cohortId && path === `${cohort}/grading`)) {
    const endpoint = `/grading_queue?filter=all${cohortId ? `&cohort_id=${cohortId}` : ''}&page=${page}`
    return <Read<{ submissions: Submission[]; meta?: { has_prev_page: boolean; has_next_page: boolean } }> key={endpoint} endpoint={endpoint} back={back}>
      {({ submissions, meta }) => <Page title="Grading" back={back}>
        {cohortId && <Read<{ cohort: Cohort }> endpoint={cohort} back="/dashboard">{({ cohort: item }) =>
          item.grade_progress_csv_available ? <Download label="Download grades CSV" back={back} load={async () => {
            const result = await api.exportCohortGradeProgressCsv(item.id)
            if (!result.data) return result
            const url = URL.createObjectURL(result.data.blob)
            const link = document.createElement('a')
            link.href = url
            link.download = result.data.filename
            link.click()
            window.setTimeout(() => URL.revokeObjectURL(url), 1000)
            return result
          }} /> : null
        }</Read>}
        <Rows empty="No submissions." items={submissions.map((item) => ({
          id: item.id, label: item.content_block_title, detail: `${item.user_name} · ${item.grade || 'Awaiting grade'}`, path: `/submissions/${item.id}${query}`,
        }))} />
        {meta?.has_prev_page && <button type="button" className={linkStyle} onClick={() => setPage(page - 1)}>Previous page</button>}
        {meta?.has_next_page && <button type="button" className={linkStyle} onClick={() => setPage(page + 1)}>Next page</button>}
      </Page>}
    </Read>
  }
  if (cohortId && path === `${cohort}/files`) {
    return <Read<{ class_files: FileItem[] }> endpoint={`${cohort}/files`} back={back}>
      {({ class_files: files }) => <Page title="Class files" back={back}>
        {files.length === 0 && <p>No class files.</p>}
        <ul className={card}>{files.map((item) => <li key={item.id}>
          {item.kind === 'doc' ? <Link className={linkStyle} to={`${cohort}/files/${item.id}`}>{item.title}</Link>
            : item.kind === 'link' ? <a className={linkStyle} href={externalLink(item.external_url)}>{item.title}</a>
              : <Download label={`Download ${item.title}`} back={back} load={async () => {
                const result = await api.downloadCohortFile(Number(cohortId), item.id)
                const url = externalLink(result.data?.url)
                if (url) window.location.assign(url)
                return result
              }} />}
        </li>)}</ul>
      </Page>}
    </Read>
  }
  if (cohortId && path === `${cohort}/recordings`) {
    return <Read<{ recordings: Recording[] }> endpoint={`${cohort}/recordings`} back={back}>
      {({ recordings }) => <Page title="Recordings" back={back}>
        {recordings.length === 0 && <p>No published recordings.</p>}
        <ul className={card}>{recordings.map((item) => <li key={item.id}>
          {item.source === 'uploaded' ? <Download label={`Open ${item.title}`} back={back} load={async () => {
            const result = await api.getRecordingStreamUrl(Number(cohortId), item.id)
            const url = externalLink(result.data?.stream_url)
            if (url) window.location.assign(url)
            return result
          }} /> : <a className={linkStyle} href={externalLink(item.url)}>{item.title}</a>}
        </li>)}</ul>
      </Page>}
    </Read>
  }
  if (cohortId && [`${cohort}/meetings`, `${cohort}/schedule`].includes(path)) {
    return <Page title="Meetings" back={back}>
      <h2 className="text-xl font-bold">Live class schedule</h2>
      <Read<{ upcoming: { office_hour_id: number; title: string; starts_at: string; timezone: string }[] }> endpoint={`${cohort}/office_hours`} back={back}>
        {({ upcoming }) => <Rows empty="No upcoming classes." items={upcoming.map((item) => ({ id: `${item.office_hour_id}-${item.starts_at}`, label: item.title, detail: formatTime(item.starts_at, item.timezone) }))} />}
      </Read>
      <h2 className="text-xl font-bold">1:1 booking history</h2>
      <Read<{ cohorts: { bookings: { id: number; student_name: string; starts_at: string; status: string }[] }[] }> endpoint={`/staff/private_meetings${query}`} back={back}>
        {({ cohorts }) => <Rows empty="No bookings." items={cohorts.flatMap((item) => item.bookings.map((booking) => ({
          id: booking.id, label: booking.student_name, detail: `${formatTime(booking.starts_at)} · ${booking.status}`,
        })))} />}
      </Read>
    </Page>
  }
  return <ViewOnly back={neutralBack} />
}

function formatTime(value: string, timeZone?: string) {
  return new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short', timeZone }).format(new Date(value))
}

function Page({ title, back, backLabel = 'Back to cohort overview', children }: { title: string; back: string; backLabel?: string; children: React.ReactNode }) {
  return <>
    <Link className={linkStyle} to={back}>{backLabel}</Link>
    <h1 className="text-3xl font-bold">{title}</h1>
    {children}
  </>
}

function Rows({ items, empty }: { items: { id: number | string; label: string; detail: string; path?: string }[]; empty: string }) {
  if (!items.length) return <p className="text-ink-secondary">{empty}</p>
  return <ul className={`${card} divide-y divide-line`}>{items.map((item) => <li key={item.id} className="break-words py-2">
    {item.path ? <Link className={linkStyle} to={item.path}>{item.label}</Link> : <span className="font-semibold">{item.label}</span>}
    <p className="text-sm text-ink-secondary">{item.detail}</p>
  </li>)}</ul>
}

function Download({ label, load, back }: { label: string; load: () => Promise<ApiResponse<unknown>>; back: string }) {
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<ApiResponse<unknown>>()
  if (error?.errorCode === 'observer_read_only' || error?.status === 404) return <ViewOnly back={back} />
  return <>
    <button className={linkStyle} type="button" disabled={loading} onClick={async () => {
      setLoading(true)
      setError(undefined)
      try {
        const response = await load()
        if (!response.data) setError(response)
      } finally {
        setLoading(false)
      }
    }}>{loading ? 'Opening…' : label}</button>
    {error && <span role="status">Could not open this download.</span>}
  </>
}
