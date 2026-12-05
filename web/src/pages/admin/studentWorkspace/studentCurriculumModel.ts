import { lessonMatchesSearchQuery, parseLessonNumberQuery } from '../../../lib/lessonTitle'
import { getLatestSubmissionIds, isBlankFeedback } from '../../../lib/submissionQueue'
import type {
  CourseOutline,
  CourseOutlineLesson,
  StudentLessonVideoProgress,
  StudentProgressLesson,
  StudentProgressModule,
  StudentProgressResponse,
  Submission,
} from '../../../types/api'

type CourseOutlineMode = CourseOutline['mode']

export type StudentCurriculumStatus =
  | 'not_started'
  | 'in_progress'
  | 'awaiting_review'
  | 'graded'
  | 'done'
  | 'redo'

export type StudentCurriculumStatusFilter =
  | 'all'
  | 'needs_review'
  | 'redo'
  | 'in_progress'
  | 'not_started'
  | 'done'

export interface StudentCurriculumPlanOverride {
  required: boolean
  reason: string | null
}

export interface StudentCurriculumMilestone {
  title: string
  dueOn: string | null
}

export interface StudentCurriculumAttempt {
  submission: Submission
  isLatestForBlock: boolean
}

export interface StudentCurriculumSubmissionPreview {
  repoUrl: string | null
  liveUrl: string | null
  prUrl: string | null
  codeUrl: string | null
  textPreview: string | null
}

export interface StudentCurriculumLessonRow {
  id: number
  title: string
  moduleId: number
  moduleName: string
  groupKey: string
  groupLabel: string | null
  week: number | null
  lessonType: string
  kind: string | null
  assigned: boolean
  available: boolean
  opensOn: string | null
  required: boolean
  planOverride: StudentCurriculumPlanOverride | null
  milestones: StudentCurriculumMilestone[]
  dueOn: string | null
  status: StudentCurriculumStatus
  completedBlocks: number
  totalBlocks: number
  blocks: StudentProgressLesson['blocks']
  attempts: StudentCurriculumAttempt[]
  latestSubmission: Submission | null
  grade: string | null
  hasFeedback: boolean
  submissionPreview: StudentCurriculumSubmissionPreview | null
  lastActivityAt: string | null
  isCurrent: boolean
}

export interface StudentCurriculumGroup {
  key: string
  label: string | null
  week: number | null
  opensOn: string | null
  thisWeek: boolean
  isCurrentGroup: boolean
  lessons: StudentCurriculumLessonRow[]
}

export interface StudentCurriculumModule {
  id: number
  name: string
  number: number
  groups: StudentCurriculumGroup[]
}

export interface StudentCurriculumCounts {
  all: number
  needs_review: number
  redo: number
  in_progress: number
  not_started: number
  done: number
}

export interface StudentCurriculumModel {
  mode: CourseOutlineMode
  currentLessonId: number | null
  modules: StudentCurriculumModule[]
  lessonsById: Map<number, StudentCurriculumLessonRow>
  counts: StudentCurriculumCounts
}

const PASSING_GRADES = new Set(['A', 'B', 'C', 'P'])

function normalizeTextPreview(value: string | null | undefined, maxLength = 96): string | null {
  if (!value) return null
  const collapsed = value.replace(/\s+/g, ' ').trim()
  if (!collapsed) return null
  if (collapsed.length <= maxLength) return collapsed
  return `${collapsed.slice(0, maxLength - 1).trimEnd()}…`
}

function compareSubmissionsNewestFirst(a: Submission, b: Submission): number {
  const timeA = Date.parse(a.created_at) || 0
  const timeB = Date.parse(b.created_at) || 0
  if (timeA !== timeB) return timeB - timeA
  return b.id - a.id
}

function maxTimestamp(values: Array<string | null | undefined>): string | null {
  let latestValue: string | null = null
  let latestMs = -Infinity
  for (const value of values) {
    if (!value) continue
    const ms = Date.parse(value)
    if (!Number.isNaN(ms) && ms > latestMs) {
      latestMs = ms
      latestValue = value
    }
  }
  return latestValue
}

function buildSubmissionPreview(submission: Submission | null): StudentCurriculumSubmissionPreview | null {
  if (!submission) return null
  const repoUrl = submission.repo_url?.trim() || null
  const liveUrl = submission.live_url?.trim() || null
  const prUrl = submission.pr_url?.trim() || null
  const codeUrl = submission.github_code_url?.trim() || null
  const textPreview = normalizeTextPreview(submission.text)
  if (!repoUrl && !liveUrl && !prUrl && !codeUrl && !textPreview) return null
  return { repoUrl, liveUrl, prUrl, codeUrl, textPreview }
}

function selectPrimarySubmission(attempts: StudentCurriculumAttempt[]): Submission | null {
  if (!attempts.length) return null
  const latestPerBlock = attempts.filter((attempt) => attempt.isLatestForBlock).map((attempt) => attempt.submission)
  const candidates = latestPerBlock.length ? latestPerBlock : attempts.map((attempt) => attempt.submission)
  const redo = candidates.find((item) => item.grade === 'R')
  if (redo) return redo
  const ungraded = candidates.find((item) => item.grade === null)
  if (ungraded) return ungraded
  return candidates[0]
}

function resolveLessonStatus(params: {
  progressLesson: StudentProgressLesson | undefined
  outlineLesson: CourseOutlineLesson | undefined
  attempts: StudentCurriculumAttempt[]
  hasVideoActivity: boolean
}): StudentCurriculumStatus {
  const { progressLesson, outlineLesson, attempts, hasVideoActivity } = params
  const latestPerBlock = attempts.filter((attempt) => attempt.isLatestForBlock).map((attempt) => attempt.submission)
  const learnerStatus = outlineLesson?.status ?? progressLesson?.learner_status ?? null
  const reviewStatus = progressLesson?.review_status ?? null

  if (
    learnerStatus === 'redo' ||
    reviewStatus === 'redo_requested' ||
    latestPerBlock.some((submission) => submission.grade === 'R')
  ) {
    return 'redo'
  }

  if (
    learnerStatus === 'awaiting_review' ||
    reviewStatus === 'awaiting_review' ||
    latestPerBlock.some((submission) => submission.grade === null)
  ) {
    return 'awaiting_review'
  }

  const hasPassingGrade = latestPerBlock.some((submission) => submission.grade !== null && PASSING_GRADES.has(submission.grade))
  if (learnerStatus === 'done' || progressLesson?.completed) {
    return hasPassingGrade ? 'graded' : 'done'
  }

  const blocks = progressLesson?.blocks ?? []
  const hasBlockProgress =
    learnerStatus === 'in_progress' ||
    (progressLesson?.completed_blocks ?? 0) > 0 ||
    blocks.some((block) => block.status === 'in_progress' || block.status === 'completed') ||
    hasPassingGrade ||
    hasVideoActivity

  if (hasBlockProgress) {
    if (hasPassingGrade && (progressLesson?.total_blocks ?? 0) <= latestPerBlock.length) return 'graded'
    return 'in_progress'
  }

  return 'not_started'
}

function fallbackMode(progress: StudentProgressResponse): CourseOutlineMode {
  return progress.cohort.course_delivery === 'self_paced' ? 'self_paced' : 'program'
}

export function buildStudentCurriculumModel(params: {
  progress: StudentProgressResponse
  outline: CourseOutline | null
  submissions: Submission[]
  lessonVideos: StudentLessonVideoProgress[]
}): StudentCurriculumModel {
  const { progress, outline, submissions, lessonVideos } = params

  const progressModuleById = new Map<number, StudentProgressModule>()
  const progressLessonById = new Map<number, { mod: StudentProgressModule; lesson: StudentProgressLesson }>()
  for (const mod of progress.modules) {
    progressModuleById.set(mod.id, mod)
    for (const lesson of mod.lessons) {
      progressLessonById.set(lesson.id, { mod, lesson })
    }
  }

  const overrideByLessonId = new Map<number, StudentCurriculumPlanOverride>()
  for (const change of progress.personal_plan?.requirement_changes ?? []) {
    overrideByLessonId.set(change.lesson_id, {
      required: change.required,
      reason: change.reason?.trim() || null,
    })
  }

  const milestonesByLessonId = new Map<number, StudentCurriculumMilestone[]>()
  for (const milestone of progress.personal_plan?.milestones ?? []) {
    for (const lesson of milestone.lessons) {
      const list = milestonesByLessonId.get(lesson.lesson_id) ?? []
      list.push({ title: milestone.title, dueOn: milestone.due_on || null })
      milestonesByLessonId.set(lesson.lesson_id, list)
    }
  }

  const latestSubmissionIds = getLatestSubmissionIds(submissions)
  const submissionsByLessonId = new Map<number, StudentCurriculumAttempt[]>()
  for (const submission of submissions) {
    const list = submissionsByLessonId.get(submission.lesson_id) ?? []
    list.push({ submission, isLatestForBlock: latestSubmissionIds.has(submission.id) })
    submissionsByLessonId.set(submission.lesson_id, list)
  }
  for (const list of submissionsByLessonId.values()) {
    list.sort((a, b) => compareSubmissionsNewestFirst(a.submission, b.submission))
  }

  const videoByBlockId = new Map<number, StudentLessonVideoProgress>()
  for (const video of lessonVideos) {
    videoByBlockId.set(video.content_block_id, video)
  }

  const currentLessonId = outline?.next_lesson?.id ?? progress.continue_lesson?.id ?? null
  const lessonsById = new Map<number, StudentCurriculumLessonRow>()

  function buildRow(input: {
    id: number
    title: string
    moduleId: number
    moduleName: string
    groupKey: string
    groupLabel: string | null
    week: number | null
    outlineLesson?: CourseOutlineLesson
    progressLesson?: StudentProgressLesson
  }): StudentCurriculumLessonRow {
    const { id, title, moduleId, moduleName, groupKey, groupLabel, week, outlineLesson, progressLesson } = input
    const attempts = submissionsByLessonId.get(id) ?? []
    const latestSubmission = selectPrimarySubmission(attempts)
    const blocks = progressLesson?.blocks ?? []
    const lessonVideoRows = blocks.map((block) => videoByBlockId.get(block.id)).filter((item): item is StudentLessonVideoProgress => Boolean(item))
    const hasVideoActivity = lessonVideoRows.some((video) => video.completed || video.progress_percentage > 0 || Boolean(video.last_watched_at))

    const status = resolveLessonStatus({
      progressLesson,
      outlineLesson,
      attempts,
      hasVideoActivity,
    })

    const milestones = milestonesByLessonId.get(id) ?? []
    const milestoneDue = milestones.find((item) => item.dueOn)?.dueOn ?? null
    const windowClose = outlineLesson?.submission_window?.submissions_close_at ?? progressLesson?.submission_window?.submissions_close_at ?? null
    const dueOn = milestoneDue ?? outlineLesson?.due_on ?? (windowClose ? windowClose.slice(0, 10) : null)

    const latestPerBlock = attempts.filter((attempt) => attempt.isLatestForBlock).map((attempt) => attempt.submission)
    const feedbackSource = latestSubmission ? [latestSubmission, ...latestPerBlock] : latestPerBlock
    const hasFeedback = feedbackSource.some((item) => !isBlankFeedback(item.feedback))

    const lastActivityAt = maxTimestamp([
      ...attempts.flatMap((item) => [item.submission.created_at, item.submission.updated_at, item.submission.graded_at]),
      ...blocks.flatMap((block) => [block.completed_at, block.submission?.submitted_at, block.submission?.graded_at]),
      ...lessonVideoRows.flatMap((video) => [video.last_watched_at, video.completed_at]),
    ])

    const row: StudentCurriculumLessonRow = {
      id,
      title,
      moduleId,
      moduleName,
      groupKey,
      groupLabel,
      week,
      lessonType: progressLesson?.lesson_type ?? outlineLesson?.kind ?? 'lesson',
      kind: outlineLesson?.kind ?? null,
      assigned: progressLesson?.assigned ?? true,
      available: outlineLesson?.available ?? progressLesson?.available ?? false,
      opensOn: outlineLesson?.opens_on ?? progressLesson?.unlock_date ?? null,
      required: outlineLesson?.required ?? progressLesson?.required ?? true,
      planOverride: overrideByLessonId.get(id) ?? null,
      milestones,
      dueOn,
      status,
      completedBlocks: progressLesson?.completed_blocks ?? 0,
      totalBlocks: progressLesson?.total_blocks ?? blocks.length,
      blocks,
      attempts,
      latestSubmission,
      grade: latestSubmission?.grade ?? null,
      hasFeedback,
      submissionPreview: buildSubmissionPreview(latestSubmission),
      lastActivityAt,
      isCurrent: currentLessonId !== null && id === currentLessonId,
    }
    lessonsById.set(id, row)
    return row
  }

  const modules: StudentCurriculumModule[] = []
  const seenLessonIds = new Set<number>()
  const moduleIndexById = new Map<number, number>()

  if (outline) {
    for (const outlineMod of outline.modules) {
      const groups: StudentCurriculumGroup[] = outlineMod.groups.map((group) => ({
        key: group.key,
        label: group.label,
        week: group.week,
        opensOn: group.opens_on,
        thisWeek: group.this_week,
        isCurrentGroup: group.current,
        lessons: group.lessons.map((outlineLesson) => {
          seenLessonIds.add(outlineLesson.id)
          const progressEntry = progressLessonById.get(outlineLesson.id)
          return buildRow({
            id: outlineLesson.id,
            title: outlineLesson.title,
            moduleId: outlineMod.id,
            moduleName: outlineMod.name,
            groupKey: group.key,
            groupLabel: group.label,
            week: group.week,
            outlineLesson,
            progressLesson: progressEntry?.lesson,
          })
        }),
      }))

      moduleIndexById.set(outlineMod.id, modules.length)
      modules.push({
        id: outlineMod.id,
        name: outlineMod.name,
        number: outlineMod.number,
        groups,
      })
    }
  }

  // Append any curriculum lessons present in progress.modules that were not in the outline
  // (for example, unassigned modules/lessons or fallback if outline failed to load).
  for (const [modIndex, progressMod] of progress.modules.entries()) {
    const missingLessons = progressMod.lessons.filter((lesson) => !seenLessonIds.has(lesson.id))
    if (!missingLessons.length) continue

    const groupKey = `m${progressMod.id}-other`
    const hasAssignedInMod = moduleIndexById.has(progressMod.id)
    const groupLabel = hasAssignedInMod
      ? 'Not currently assigned'
      : missingLessons.every((lesson) => lesson.assigned === false)
        ? 'Not currently assigned'
        : null

    const rows = missingLessons.map((lesson) => {
      seenLessonIds.add(lesson.id)
      return buildRow({
        id: lesson.id,
        title: lesson.title,
        moduleId: progressMod.id,
        moduleName: progressMod.name,
        groupKey,
        groupLabel,
        week: null,
        progressLesson: lesson,
      })
    })

    const existingIdx = moduleIndexById.get(progressMod.id)
    if (existingIdx !== undefined) {
      modules[existingIdx].groups.push({
        key: groupKey,
        label: groupLabel,
        week: null,
        opensOn: null,
        thisWeek: false,
        isCurrentGroup: rows.some((row) => row.isCurrent),
        lessons: rows,
      })
    } else {
      moduleIndexById.set(progressMod.id, modules.length)
      modules.push({
        id: progressMod.id,
        name: progressMod.name,
        number: modIndex + 1,
        groups: [
          {
            key: groupKey,
            label: groupLabel,
            week: null,
            opensOn: null,
            thisWeek: false,
            isCurrentGroup: rows.some((row) => row.isCurrent),
            lessons: rows,
          },
        ],
      })
    }
  }

  // Ensure module order follows curriculum order from progress.modules when both are present.
  const progressOrder = new Map(progress.modules.map((mod, idx) => [mod.id, idx]))
  modules.sort((a, b) => (progressOrder.get(a.id) ?? a.number) - (progressOrder.get(b.id) ?? b.number))
  modules.forEach((mod, idx) => {
    mod.number = idx + 1
  })

  const allRows = Array.from(lessonsById.values())
  const counts: StudentCurriculumCounts = {
    all: allRows.length,
    needs_review: allRows.filter((row) => row.status === 'awaiting_review').length,
    redo: allRows.filter((row) => row.status === 'redo').length,
    in_progress: allRows.filter((row) => row.status === 'in_progress').length,
    not_started: allRows.filter((row) => row.status === 'not_started').length,
    done: allRows.filter((row) => row.status === 'graded' || row.status === 'done').length,
  }

  return {
    mode: outline?.mode ?? fallbackMode(progress),
    currentLessonId,
    modules,
    lessonsById,
    counts,
  }
}

export function matchesStatusFilter(
  status: StudentCurriculumStatus,
  filter: StudentCurriculumStatusFilter,
): boolean {
  switch (filter) {
    case 'all':
      return true
    case 'needs_review':
      return status === 'awaiting_review'
    case 'redo':
      return status === 'redo'
    case 'in_progress':
      return status === 'in_progress'
    case 'not_started':
      return status === 'not_started'
    case 'done':
      return status === 'graded' || status === 'done'
  }
}

export function filterStudentCurriculumModules(
  modules: StudentCurriculumModule[],
  options: { query: string; statusFilter: StudentCurriculumStatusFilter },
): StudentCurriculumModule[] {
  const { query, statusFilter } = options
  const trimmed = query.trim()
  const parsedNumber = parseLessonNumberQuery(trimmed)
  const lowered = trimmed.toLowerCase()

  const filtered: StudentCurriculumModule[] = []
  for (const mod of modules) {
    const groups: StudentCurriculumGroup[] = []
    for (const group of mod.groups) {
      const matchingLessons = group.lessons.filter((row) => {
        if (!matchesStatusFilter(row.status, statusFilter)) return false
        if (!trimmed) return true
        if (lessonMatchesSearchQuery({ id: row.id, title: row.title }, trimmed)) return true
        if (parsedNumber === null) {
          if (row.moduleName.toLowerCase().includes(lowered)) return true
          if (row.groupLabel && row.groupLabel.toLowerCase().includes(lowered)) return true
        }
        return false
      })
      if (!matchingLessons.length) continue
      // When searching by lesson number, place an exact id match first within its group.
      const orderedLessons =
        parsedNumber !== null
          ? [...matchingLessons].sort((a, b) => (a.id === parsedNumber ? -1 : b.id === parsedNumber ? 1 : 0))
          : matchingLessons
      groups.push({ ...group, lessons: orderedLessons })
    }
    if (!groups.length) continue
    filtered.push({ ...mod, groups })
  }

  if (parsedNumber !== null) {
    // Bubble any module/group holding the exact lesson id match to the top while searching.
    filtered.sort((a, b) => {
      const aHas = a.groups.some((group) => group.lessons.some((lesson) => lesson.id === parsedNumber))
      const bHas = b.groups.some((group) => group.lessons.some((lesson) => lesson.id === parsedNumber))
      return aHas === bHas ? 0 : aHas ? -1 : 1
    })
    for (const mod of filtered) {
      mod.groups.sort((a, b) => {
        const aHas = a.lessons.some((lesson) => lesson.id === parsedNumber)
        const bHas = b.lessons.some((lesson) => lesson.id === parsedNumber)
        return aHas === bHas ? 0 : aHas ? -1 : 1
      })
    }
  }

  return filtered
}
