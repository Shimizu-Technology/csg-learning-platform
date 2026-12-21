import { brand } from '../../lib/brand'
import { PreviewLink, PreviewNavigationContext } from '../../contexts/PreviewNavigationContext'
import { studentPreviewPath } from '../../lib/studentPreviewPath'
import { ContentBlockRenderer } from '../../components/shared/ContentBlockRenderer'
import type { ContentBlock } from '../../types/api'
import { useEffect, useMemo, useState, type MouseEvent } from 'react'
import { Link, useLocation, useNavigate, useParams, useSearchParams } from 'react-router-dom'
import {
  ArrowLeft,
  Bell,
  BookOpenText,
  ExternalLink,
  LayoutDashboard,
  Link2,
  MessageCircle,
  PlayCircle,
  User,
  WifiOff,
} from 'lucide-react'
import { api } from '../../lib/api'
import { SchoolMark } from '../../components/brand/SchoolMark'
import { PlatformByline } from '../../components/brand/PlatformByline'
import { useSchoolBrand } from '../../lib/schoolBrand'
import type { CohortStudent, CohortStudentView as CohortStudentViewData, StudentProgressResponse } from '../../types/api'
import { LoadingSpinner } from '../../components/shared/LoadingSpinner'
import { LessonTitle } from '../../components/shared/LessonTitle'
import { formatLessonTitle } from '../../lib/lessonTitle'
import { EmptyState } from '../../components/shared/EmptyState'
import { Dashboard } from '../student/Dashboard'
import { Materials } from '../student/Materials'
import { CourseOutline } from '../student/CourseOutline'
import { StudentExperienceProvider, studentExperienceOn } from '../../lib/studentExperience'
import { sanitizeUrl } from '../../lib/sanitizeUrl'
import { formatShortDate } from '../../lib/format'
import { Avatar } from '../../components/ui/Avatar'
import { Badge } from '../../components/ui/Badge'
import { Button, LinkButton } from '../../components/ui/Button'
import { MarkdownText } from '../../components/shared/MarkdownRenderer'
import { cohortPath, cohortStudentPath, cohortStudentViewPath, safeInternalReturnPath } from '../../lib/routes'
import { relatedRows, useRecordRelated } from '../../lib/recordRelated'
import { RecordHeader, learnerBreadcrumb } from '../../components/shared/RecordHeader'
import { RelatedPanel } from '../../components/shared/RelatedPanel'

function formatDate(dateStr?: string | null) {
  return formatShortDate(dateStr, 'Not scheduled')
}

type PreviewSection = 'dashboard' | 'materials' | 'recordings' | 'resources' | 'messages' | 'announcements' | 'profile'

const sectionConfig: Record<PreviewSection, { label: string; icon: typeof LayoutDashboard }> = {
  dashboard: { label: 'Today', icon: LayoutDashboard },
  materials: { label: 'Learn', icon: BookOpenText },
  recordings: { label: 'Recordings', icon: PlayCircle },
  resources: { label: 'Resources', icon: Link2 },
  messages: { label: 'Messages', icon: MessageCircle },
  announcements: { label: 'Updates', icon: Bell },
  profile: { label: 'Profile', icon: User },
}

const sections: PreviewSection[] = ['dashboard', 'materials', 'recordings', 'resources', 'messages', 'announcements', 'profile']

export function previewSectionsForCohort(cohortType?: string): PreviewSection[] {
  return cohortType === 'alumni' ? sections.filter((section) => section !== 'recordings') : sections
}

export function CohortStudentView() {
  const { id } = useParams<{ id: string }>()
  const location = useLocation()
  const navigate = useNavigate()
  const [searchParams] = useSearchParams()
  const studentId = Number(searchParams.get('student_id')) || null
  const [data, setData] = useState<CohortStudentViewData | null>(null)
  const [students, setStudents] = useState<CohortStudent[]>([])
  const [selectedStudent, setSelectedStudent] = useState<CohortStudent | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    if (!id) return

    let active = true
    setLoading(true)
    Promise.all([
      api.getCohortStudentView(Number(id)),
      api.getCohort(Number(id)),
      studentId ? api.getStudentProgress(studentId, Number(id)) : Promise.resolve(null),
    ]).then(([viewResult, cohortResult, progressResult]) => {
      if (!active) return
      if (viewResult.data?.student_view && cohortResult.data?.cohort) {
        const cohortStudents = cohortResult.data.cohort.students
        const student = studentId ? cohortStudents.find((item) => item.user_id === studentId) || null : null
        setStudents(cohortStudents)
        setSelectedStudent(student)
        if (studentId && !student) {
          setData(null)
          setError('This student is not enrolled in the selected cohort.')
        } else if (student && !progressResult?.data) {
          setData(null)
          setError(progressResult?.error || 'Unable to load this student’s enrollment progress.')
        } else {
          setData(progressResult?.data && student ? mergeStudentProgress(viewResult.data.student_view, progressResult.data) : viewResult.data.student_view)
          setError(null)
        }
      } else {
        setData(null)
        setError(viewResult.error || cohortResult.error || 'Unable to load this cohort student view.')
      }
      setLoading(false)
    }).catch(() => {
      if (!active) return
      setData(null); setError('Unable to load this student view. Try again.'); setLoading(false)
    })
    return () => { active = false }
  }, [id, studentId, attempt])

  const activeSection = useMemo<PreviewSection>(() => {
    const tail = location.pathname.split('/student-view/')[1]?.split('/')[0] || 'dashboard'
    const requestedSection = ['lessons', 'modules'].includes(tail) ? 'materials' : sections.includes(tail as PreviewSection) ? tail as PreviewSection : 'dashboard'
    return previewSectionsForCohort(data?.cohort.cohort_type).includes(requestedSection) ? requestedSection : 'materials'
  }, [data?.cohort.cohort_type, location.pathname])

  useEffect(() => {
    const requestedSection = location.pathname.split('/student-view/')[1]?.split('/')[0]
    if (!data || data.cohort.id !== Number(id) || data.cohort.cohort_type !== 'alumni' || requestedSection !== 'recordings') return

    navigate(
      {
        pathname: `/admin/cohorts/${data.cohort.id}/student-view/materials`,
        search: location.search,
      },
      { replace: true },
    )
  }, [data, id, location.pathname, location.search, navigate])

  if (loading || (data && (data.cohort.id !== Number(id) || (selectedStudent?.user_id ?? null) !== studentId))) return <LoadingSpinner message="Loading cohort student view..." />

  if (error || !data) {
    return (
      <EmptyState
        icon={WifiOff}
        title="Could not load student view"
        description={error || 'The cohort student view is unavailable right now.'}
        action={<Button onClick={() => setAttempt(value => value + 1)}>Retry student view</Button>}
      />
    )
  }

  return (
    <PreviewNavigationContext.Provider value={path => studentPreviewPath(path, data.cohort.id, studentId)}>
      <PreviewShell data={data} activeSection={activeSection} students={students} selectedStudent={selectedStudent}>
        <PreviewContent data={data} activeSection={activeSection} />
      </PreviewShell>
    </PreviewNavigationContext.Provider>
  )
}

function PreviewShell({
  data,
  activeSection,
  children,
  students,
  selectedStudent,
}: {
  data: CohortStudentViewData
  activeSection: PreviewSection
  children: React.ReactNode
  students: CohortStudent[]
  selectedStudent: CohortStudent | null
}) {
  const brand = useSchoolBrand()
  const basePath = cohortStudentViewPath(data.cohort.id)
  const navigate = useNavigate()
  const previewName = selectedStudent?.full_name || selectedStudent?.email || 'View as student'
  const studentQuery = selectedStudent ? `?student_id=${selectedStudent.user_id}` : ''
  const sectionPath = (section: PreviewSection) => `${section === 'dashboard' ? basePath : `${basePath}/${section}`}${studentQuery}`
  const availableSections = previewSectionsForCohort(data.cohort.cohort_type)

  function keepPreviewNavigationContained(event: MouseEvent<HTMLDivElement>) {
    const link = (event.target as HTMLElement).closest('a')
    if (!link || link.target === '_blank' || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    const url = new URL(link.href, window.location.origin)
    if (url.origin !== window.location.origin || url.pathname.startsWith(basePath) || url.pathname.startsWith('/admin/')) return
    event.preventDefault()
    navigate(studentPreviewPath(`${url.pathname}${url.search}${url.hash}`, data.cohort.id, selectedStudent?.user_id))
  }

  return (
    <div onClickCapture={keepPreviewNavigationContained} className="min-h-screen bg-surface-page text-ink">
      <aside className="hidden lg:fixed lg:inset-y-0 lg:flex lg:w-64 lg:flex-col lg:border-r lg:border-line lg:bg-surface-raised">
        <div className="flex h-14 items-center border-b border-line px-6">
          <div className="flex min-w-0 items-center gap-2 text-ink">
            <SchoolMark size={28} />
            <span className="truncate font-semibold">{brand.productName}</span>
          </div>
        </div>
        <nav className="flex-1 space-y-1 p-4">
          {availableSections.map((section) => {
            const item = sectionConfig[section]
            const active = section === activeSection
            const Icon = item.icon
            return (
              <Link
                key={section}
                to={sectionPath(section)}
                aria-current={active ? 'page' : undefined}
                className={`flex min-h-11 items-center gap-3 rounded-xl px-3 py-2.5 text-sm font-semibold transition-colors duration-150 ${
                  active
                    ? 'nav-selected'
                    : 'text-ink-secondary hover:bg-surface-sunken hover:text-ink'
                }`}
              >
                <Icon className="h-5 w-5" aria-hidden="true" />
                {item.label}
              </Link>
            )
          })}
        </nav>
        <div className="border-t border-line p-4">
          <Link
            to={selectedStudent ? cohortStudentPath(data.cohort.id, selectedStudent.user_id) : cohortPath(data.cohort.id)}
            className="flex min-h-11 items-center gap-3 rounded-xl px-3 py-2 text-sm font-semibold text-ink-secondary transition-colors duration-150 hover:bg-surface-sunken hover:text-ink"
          >
            <ArrowLeft className="h-5 w-5" aria-hidden="true" />
            {selectedStudent ? "Back to student overview" : "Back to cohort"}
          </Link>
        </div>
        <div className="border-t border-line p-4">
          <div className="flex items-center gap-3 rounded-xl bg-surface-sunken px-3 py-3">
            <Avatar name={selectedStudent ? previewName : 'Student'} size="md" />
            <div className="min-w-0 flex-1">
              <p className="truncate text-sm font-medium text-ink" title={previewName}>{previewName}</p>
              <p className="truncate text-xs text-ink-muted">Student</p>
            </div>
          </div>
        </div>
        <div className="px-4 pb-3 text-center">
          {brand.source === 'school' && brand.platformByline ? (
            <PlatformByline byline={brand.platformByline} url={brand.operatorUrl} />
          ) : (
            <span className="text-xs text-ink-muted">Built by <span className="font-medium">{brand.operatorName}</span></span>
          )}
        </div>
      </aside>

      <header className="sticky top-0 z-40 border-b border-line bg-surface-raised lg:hidden">
        <div className="flex h-14 items-center gap-2 px-4">
          <SchoolMark size={28} />
          <span className="font-semibold text-ink">{brand.productName}</span>
        </div>
        <nav className="flex gap-2 overflow-x-auto px-4 pb-3">
          {availableSections.map((section) => {
            const item = sectionConfig[section]
            const active = section === activeSection
            const Icon = item.icon
            return (
              <Link
                key={section}
                to={sectionPath(section)}
                aria-current={active ? 'page' : undefined}
                className={`inline-flex min-h-11 shrink-0 items-center gap-2 px-3 py-2 text-sm font-semibold transition-colors duration-150 ${
                  active ? 'tab-selected' : 'text-ink-secondary hover:text-ink'
                }`}
              >
                <Icon className="h-4 w-4" aria-hidden="true" />
                {item.label}
              </Link>
            )
          })}
        </nav>
      </header>

      <main className="min-w-0 lg:ml-64">
        <div className="p-4 lg:p-8 xl:p-10">
          <PreviewBanner data={data} students={students} selectedStudent={selectedStudent} />
          <div className="mt-6">{children}</div>
        </div>
      </main>
    </div>
  )
}

function PreviewBanner({ data, students, selectedStudent }: { data: CohortStudentViewData; students: CohortStudent[]; selectedStudent: CohortStudent | null }) {
  const navigate = useNavigate()
  const location = useLocation()
  return (
    <div className="overflow-hidden rounded-2xl border border-info-line bg-info-soft">
      <div className="px-4 py-4 sm:px-5">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
        <div className="min-w-0">
          <p className="text-xs font-semibold text-info-ink">{selectedStudent ? 'View as student · read-only' : 'View as a new student · read-only'}</p>
          <h1 className="mt-1 text-xl font-bold text-ink [overflow-wrap:anywhere]">{data.cohort.name}</h1>
          <p className="text-sm text-ink-secondary [overflow-wrap:anywhere]">
            {selectedStudent ? `${selectedStudent.full_name || selectedStudent.email} · actual learning progress and access, with private messages hidden` : `Shared student template for ${data.cohort.curriculum_name} · not a specific student's account`} · generated {formatDate(data.generated_at)}
          </p>
        </div>
        <div className="flex flex-col gap-2 sm:min-w-64"><select aria-label="Preview student enrollment" value={selectedStudent?.user_id || ''} onChange={(event) => { const value = Number(event.target.value); navigate(value ? `${location.pathname}?student_id=${value}` : location.pathname) }} className="app-control w-full font-semibold"><option value="">Cohort template</option>{students.map((student) => <option key={student.user_id} value={student.user_id}>{student.full_name || student.email}</option>)}</select><LinkButton to={selectedStudent ? cohortStudentPath(data.cohort.id, selectedStudent.user_id) : cohortPath(data.cohort.id)} variant="secondary"><ArrowLeft className="h-4 w-4" aria-hidden="true" />{selectedStudent ? "Back to student overview" : "Back to cohort"}</LinkButton></div>
      </div>
      </div>
    </div>
  )
}

function mergeStudentProgress(view: CohortStudentViewData, progress: StudentProgressResponse): CohortStudentViewData {
  const progressModules = new Map(progress.modules.map((module) => [module.id, module]))
  const assignments = new Map(progress.enrollment.module_assignments.map((assignment) => [assignment.module_id, assignment]))
  // The cohort template can omit lesson-only assignments. Start from the selected
  // enrollment so its available lessons and next task never disappear in preview.
  const dashboardModules = progress.modules.filter((module) => assignments.has(module.id) || module.lessons.some((lesson) => lesson.assigned || lesson.lesson_assignment)).map((module) => {
    const assignment = assignments.get(module.id)
    const lessons = module.lessons.filter((lesson) => lesson.assigned ?? (Boolean(assignment) || Boolean(lesson.lesson_assignment))).map((lesson) => ({
      id: lesson.id, title: lesson.title, lesson_type: lesson.lesson_type, required: lesson.required,
      release_day: lesson.release_day, available: lesson.available, unlock_date: lesson.unlock_date,
      completed: lesson.completed, total_blocks: lesson.total_blocks, completed_blocks: lesson.completed_blocks,
      submitted_without_review: lesson.submitted_without_review,
      review_status: lesson.submitted_without_review ? null : lesson.review_status, submission_window: lesson.submission_window,
      learner_status: lesson.submitted_without_review ? 'done' as const : lesson.learner_status ?? undefined,
    }))
    return { id: module.id, name: module.name, module_type: module.module_type, position: module.position,
      progress_percentage: module.progress_percentage, completed_blocks: module.completed_blocks, total_blocks: module.total_blocks,
      completed_lessons: module.completed_lessons, total_lessons: module.total_lessons,
      assigned: Boolean(assignment), unlocked: assignment?.unlocked || false,
      available: lessons.some((lesson) => lesson.available), unlock_date: assignment?.next_unlock_date || null, lessons }
  })
  const modules = view.modules.map((module) => {
    const actual = progressModules.get(module.id)
    if (!actual) return module
    return { ...module, available: actual.lessons.some((lesson) => lesson.available), lessons: module.lessons.map((lesson) => ({ ...lesson, required: actual.lessons.find((item) => item.id === lesson.id)?.required ?? lesson.required, available: actual.lessons.find((item) => item.id === lesson.id)?.available ?? lesson.available })) }
  })
  // LearnerProgress supplies the selected enrollment's next step.
  const continueLesson = progress.continue_lesson
  return {
    ...view,
    modules,
    weekly_plan: progress.weekly_plan ?? view.weekly_plan,
    dashboard: {
      ...view.dashboard,
      ...(progress.review_offer !== undefined ? {
        review_offer: progress.review_offer, instructor_response_target: progress.instructor_response_target,
        review_response_time: progress.review_response_time,
      } : {}),
      enrollment_status: progress.enrollment.status,
      personal_plan: progress.personal_plan,
      capabilities: progress.weekly_plan?.capabilities ?? view.dashboard.capabilities,
      action_items: progress.weekly_plan ? (progress.weekly_plan.redos || []).slice(0, 5).map((redo) => ({
        type: 'redo', submission_id: redo.submission_id, content_block_id: redo.content_block_id,
        cohort_id: progress.cohort.id, lesson_id: redo.lesson_id, lesson_title: redo.lesson_title,
        content_block_title: redo.title, feedback: redo.feedback, submissions_closed: redo.state === 'closed',
      })) : view.dashboard.action_items,
      user: { id: progress.user.id, full_name: progress.user.full_name, role: 'student' },
      course_access: progress.cohort.course_delivery ? {
        course_delivery: progress.cohort.course_delivery,
        access_expires_at: progress.enrollment.access_expires_at || null,
        support_expires_at: progress.enrollment.support_expires_at || null,
      } : undefined,
      overall_progress: progress.overall_progress,
      modules: dashboardModules,
      continue_lesson: continueLesson ? { id: continueLesson.id, title: continueLesson.title } : null,
    },
  }
}

function PreviewContent({ data, activeSection }: { data: CohortStudentViewData; activeSection: PreviewSection }) {
  const location = useLocation()
  const lessonPath = (id: number) => `/admin/cohorts/${data.cohort.id}/student-view/lessons/${id}${location.search}`
  const lessonId = Number(location.pathname.match(/\/student-view\/lessons\/(\d+)\/?$/)?.[1])
  const moduleId = Number(location.pathname.match(/\/student-view\/modules\/(\d+)\/?$/)?.[1])
  if (lessonId) return <PreviewLesson key={`${lessonId}-${location.search}`} lessonId={lessonId} data={data} />
  if (moduleId) return <PreviewModule moduleId={moduleId} data={data} />
  if (activeSection === 'dashboard') {
    return (
      <Dashboard
        previewData={data.dashboard}
        previewWeeklyPlan={data.weekly_plan}
        previewLessonPath={lessonPath}
        disableStaffRedirect
      />
    )
  }

  if (activeSection === 'materials') {
    // A learner's preview shows their cohort's experience; the cohort template keeps today's Learn
    // until the template has its own outline (follow-up to W8 PR 8.1).
    const studentId = Number(new URLSearchParams(location.search).get('student_id')) || null
    if (studentId && data.cohort.features && studentExperienceOn(data.cohort.features)) {
      return <StudentExperienceProvider v2><CourseOutline previewStudentId={studentId} previewCohortId={data.cohort.id} /></StudentExperienceProvider>
    }
    return (
      <Materials
        previewData={data.dashboard}
        previewLessonPath={lessonPath}
        disableStaffRedirect
      />
    )
  }
  if (activeSection === 'resources') return <ResourcesPreview data={data} />
  if (activeSection === 'recordings') return <RecordingsPreview data={data} />
  if (activeSection === 'announcements') return <AnnouncementsPreview data={data} />
  if (activeSection === 'messages') return <MessagesPreview data={data} />
  return <ProfilePreview data={data} />
}

function PreviewModule({ moduleId, data }: { moduleId: number; data: CohortStudentViewData }) {
  const location = useLocation()
  const module = data.dashboard.modules?.find(item => item.id === moduleId)
  const base = cohortStudentViewPath(data.cohort.id)
  const back = `${base}/materials${location.search}`
  if (!module) return <EmptyState icon={BookOpenText} title="Module not assigned" description="This module is not assigned to this student." action={<LinkButton to={back} variant="secondary">Back to Learn</LinkButton>} />
  return <section className="space-y-5"><RecordHeader back={{ to: back, label: 'Back to Learn', fallback: true }} type="Module" title={module.name} copyPath={false} /><div className="app-surface divide-y divide-line">{module.lessons.map(lesson => <div key={lesson.id} className="p-4">{lesson.available ? <PreviewLink to={`/lessons/${lesson.id}`} className="app-link inline-flex min-h-11 items-center"><LessonTitle id={lesson.id}>{lesson.title}</LessonTitle></PreviewLink> : <p className="py-3 text-ink-muted"><LessonTitle id={lesson.id}>{lesson.title}</LessonTitle> · Not open yet</p>}</div>)}</div></section>
}

function ResourcesPreview({ data }: { data: CohortStudentViewData }) {
  return (
    <div className="mx-auto max-w-5xl space-y-6">
      <div>
        <p className="app-eyebrow">Support your learning</p>
        <h1 className="app-title">Class resources</h1>
        <p className="mt-1 text-sm text-ink-muted">Important links for this class.</p>
      </div>
      {data.resources.length === 0 ? (
        <EmptyState icon={Link2} title="No resources yet" description="Class resources will appear here once an instructor adds them." />
      ) : (
        <div className="space-y-3">
          {data.resources.map((resource) => (
            <a
              key={resource.id}
              href={sanitizeUrl(resource.url)}
              target="_blank"
              rel="noopener noreferrer"
              className="app-surface pressable block p-5 hover:border-line-strong hover:bg-surface-sunken"
            >
              <div className="flex items-start justify-between gap-4">
                <div className="min-w-0">
                  <h2 className="text-base font-semibold text-ink">{resource.title}</h2>
                  {resource.description && <p className="mt-1 text-sm text-ink-secondary">{resource.description}</p>}
                  <p className="mt-1 break-all text-xs text-ink-muted">{resource.url}</p>
                </div>
                <ExternalLink className="mt-1 h-4 w-4 shrink-0 text-ink-muted" aria-hidden="true" />
              </div>
            </a>
          ))}
        </div>
      )}
    </div>
  )
}

function AnnouncementsPreview({ data }: { data: CohortStudentViewData }) {
  return (
    <div className="mx-auto max-w-6xl space-y-6">
      <div>
        <p className="app-eyebrow">Communication</p>
        <h1 className="app-title">Updates</h1>
        <p className="mt-1 text-sm text-ink-muted">Pinned and recent updates from this cohort and {brand.schoolAbbreviation}.</p>
      </div>
      {data.announcements.length === 0 ? (
        <div className="app-surface p-8 text-center text-sm text-ink-muted">
          No updates for this cohort yet.
        </div>
      ) : (
        <div className="grid gap-4 lg:grid-cols-[minmax(0,1fr)_320px]">
          <div className="space-y-3">
            {data.announcements.map((announcement) => (
              <article key={announcement.id} className="app-surface p-4">
                <div className="flex flex-wrap items-center gap-2">
                  <h2 className="text-base font-semibold text-ink">{announcement.title}</h2>
                  {announcement.pinned && (
                    <Badge>Pinned</Badge>
                  )}
                </div>
                <p className="mt-1 text-xs tabular-nums text-ink-muted">
                  {announcement.author?.full_name || announcement.cohort_name || `${brand.schoolAbbreviation}`} · {formatDate(announcement.published_at)}
                </p>
                <div className="mt-3 text-sm leading-6 text-ink-secondary [overflow-wrap:anywhere]"><MarkdownText content={announcement.body} /></div>
              </article>
            ))}
          </div>
          <aside className="app-surface p-4 lg:sticky lg:top-6 lg:self-start">
            <h2 className="text-base font-semibold text-ink">Inbox status</h2>
            <div className="mt-3 rounded-xl bg-surface-sunken px-3 py-2 text-ink-secondary">
              <p className="font-medium">On Today</p>
              <p className="mt-2 text-sm leading-6">Pinned updates stay on Today. Other updates leave Today once the student has read them.</p>
            </div>
          </aside>
        </div>
      )}
    </div>
  )
}

function RecordingsPreview({ data }: { data: CohortStudentViewData }) {
  return (
    <div className="mx-auto max-w-6xl space-y-5">
      <div>
        <p className="app-eyebrow">Review and revisit</p>
        <h1 className="app-title">Class recordings</h1>
        <p className="mt-1 text-sm tabular-nums text-ink-muted">{data.recordings.items.length} recording{data.recordings.items.length === 1 ? '' : 's'} available</p>
      </div>
      {data.recordings.items.length === 0 ? (
        <EmptyState icon={PlayCircle} title="No recordings yet" description="Class recordings will appear here once an instructor adds them." />
      ) : (
        <div className="app-surface p-3">
          <div className="space-y-1">
            {data.recordings.items.map((recording, index) => (
              <div key={`${recording.source}-${recording.id}`} className="rounded-xl px-3 py-2.5">
                <div className="flex items-start gap-2.5">
                  <span className="mt-0.5 w-5 shrink-0 text-right text-xs font-medium tabular-nums text-ink-muted">{index + 1}</span>
                  <div className="min-w-0 flex-1">
                    <p className="truncate text-sm font-medium leading-snug text-ink" title={recording.title}>{recording.title}</p>
                    <p className="mt-0.5 text-xs capitalize tabular-nums text-ink-muted">
                      {recording.source} · {formatDate(recording.recorded_date || recording.date)}
                    </p>
                  </div>
                  {recording.url && (
                    <a href={sanitizeUrl(recording.url)} target="_blank" rel="noopener noreferrer" aria-label={`Open ${recording.title} in a new tab`} className="inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-xl text-ink-secondary transition-colors duration-150 hover:bg-surface-sunken hover:text-ink">
                      <ExternalLink className="h-4 w-4" aria-hidden="true" />
                    </a>
                  )}
                </div>
              </div>
            ))}
          </div>
        </div>
      )}
    </div>
  )
}

function MessagesPreview({ data }: { data: CohortStudentViewData }) {
  return (
    <div className="mx-auto max-w-5xl">
      <div className="app-surface p-8 text-center">
        <MessageCircle className="mx-auto h-10 w-10 text-ink-muted" aria-hidden="true" />
        <h1 className="mt-3 text-xl font-semibold text-ink">Messages</h1>
        <p className="mx-auto mt-2 max-w-xl text-sm leading-6 text-ink-secondary">
          Students’ messages are private, so they don’t appear when you view as a student. The sidebar stays in place so you can see what students see.
        </p>
        <p className="mt-4 text-sm font-medium text-ink-secondary">{data.cohort.name}</p>
      </div>
    </div>
  )
}

function ProfilePreview({ data }: { data: CohortStudentViewData }) {
  return (
    <div className="mx-auto max-w-2xl">
      <div className="app-surface p-6">
        <div className="flex items-center gap-4">
          <Avatar name="Student" size="lg" />
          <div className="min-w-0">
            <h1 className="text-xl font-semibold text-ink">Student profile</h1>
            <p className="text-sm text-ink-muted">{data.cohort.name}</p>
          </div>
        </div>
      </div>
    </div>
  )
}

export function PreviewLesson({ lessonId, data }: { lessonId: number; data: CohortStudentViewData }) {
  const [lesson, setLesson] = useState<{
    title: string
    requires_github?: boolean
    requires_submission?: boolean
    repository_name?: string | null
    instructor?: { full_name?: string | null } | null
    review_offer?: 'project' | 'check_card' | 'none' | null
    instructor_response_target?: string | null
    capabilities?: { read_only?: boolean } | null
    submission_window?: { submissions_closed?: boolean; submissions_close_at?: string | null; week_number?: number | null }
    content_blocks: ContentBlock[]
  } | null>(null)
  const [error, setError] = useState('')
  const location = useLocation()
  const module = (data.dashboard.modules || []).find((item) => item.lessons.some((entry) => entry.id === lessonId))
  const listedLesson = module?.lessons.find((item) => item.id === lessonId)
  const available = listedLesson?.available
  // As one enrolled student the related rows are that student's; the cohort template has no work or help to show.
  const params = new URLSearchParams(location.search)
  const studentId = Number(params.get('student_id')) || null
  const related = useRecordRelated('lesson', available && studentId ? lessonId : null, { cohortId: data.cohort.id, studentId })
  useEffect(() => {
    let active = true
    const previewOptions = studentId ? { view: 'student' as const, studentId } : { view: 'student' as const }
    if (available) void api.getLesson(lessonId, data.cohort.id, previewOptions).then((result) => {
      if (!active) return
      if (result.data) setLesson({ ...result.data.lesson, content_blocks: result.data.lesson.content_blocks.map((block) => ({ ...block, lesson_id: lessonId, solution: null, metadata: block.metadata || {} })) })
      else setError(result.error || 'Could not load lesson.')
    }).catch(() => { if (active) setError('Could not load lesson. Return to Learn and try again.') })
    return () => { active = false }
  }, [available, lessonId, data.cohort.id, studentId])
  const studentQuery = studentId ? `?student_id=${studentId}` : ''
  const base = cohortStudentViewPath(data.cohort.id)
  const curriculumReturn = safeInternalReturnPath(params.get('return_to'), '')
  const fromCurriculum = studentId !== null &&
    curriculumReturn.split(/[?#]/)[0] === cohortStudentPath(data.cohort.id, studentId, 'curriculum')
  if (!available) {
    return (
      <section className="space-y-4">
        {fromCurriculum && (
          <LinkButton to={curriculumReturn} variant="secondary">
            Back to curriculum
          </LinkButton>
        )}
        <p>This lesson is not available to this student yet.</p>
      </section>
    )
  }
  if (error) return <p role="alert">{error}</p>
  if (!lesson) return <LoadingSpinner />
  const previewLesson = (id: number, anchor?: string) => `${base}/lessons/${id}${studentQuery}${anchor ? `#${anchor}` : ''}`
  // Rows open preview sections, never the staff or real learner pages.
  const rows = related.related ? relatedRows(related.related, { viewer: 'student', returnTo: `${location.pathname}${location.search}`, learnerLesson: previewLesson })
    .map((row) => row.key === 'recordings' ? { ...row, to: `${base}/recordings${studentQuery}` } : row.key === 'help' ? { ...row, onSelect: undefined } : row) : []
  const previewV2 = studentExperienceOn(data.cohort.features)
  // Previewing the class rather than one student, only the lesson list carries the deadline.
  const submissionWindow = lesson.submission_window ?? listedLesson?.submission_window
  return <StudentExperienceProvider v2={previewV2}>
    <section className="space-y-5">
      <RecordHeader
        back={fromCurriculum
          ? { to: curriculumReturn, label: 'Back to curriculum', fallback: false }
          : { to: `${base}/materials${studentQuery}`, label: 'Back to Learn', fallback: true }}
        breadcrumb={learnerBreadcrumb({ cohort: { label: data.cohort.name, to: `${base}${studentQuery}` }, learn: `${base}/materials${studentQuery}`, module: module?.name ? { label: module.name } : null, lesson: formatLessonTitle(lessonId, lesson.title) })}
        type={<>Lesson{module?.name ? <> · {module.name}</> : null}</>}
        title={<LessonTitle id={lessonId}>{lesson.title}</LessonTitle>}
        titleText={formatLessonTitle(lessonId, lesson.title)}
        copyPath={false}
      />
      {lesson.content_blocks.map((block) => (
        <ContentBlockRenderer
          key={block.id}
          block={block}
          cohortId={data.cohort.id}
          requiresGithub={lesson.requires_github}
          requiresSubmission={lesson.requires_submission}
          repositoryName={lesson.repository_name}
          submissionsLocked={Boolean(submissionWindow?.submissions_closed)}
          submissionsCloseAt={submissionWindow?.submissions_close_at}
          submissionWeekNumber={submissionWindow?.week_number ?? undefined}
          reviewerName={lesson.instructor?.full_name || undefined}
          courseReview={lesson.review_offer !== undefined || lesson.instructor_response_target !== undefined ? { review_offer: lesson.review_offer, instructor_response_target: lesson.instructor_response_target } : undefined}
          studentPreview={!lesson.capabilities?.read_only}
          readOnly
        />
      ))}
      {studentId && <RelatedPanel rows={rows} loading={related.loading} error={related.error} truncateValues={previewV2} />}
    </section>
  </StudentExperienceProvider>
}
