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
  reviewSubmission: Submission | null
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

function selectReviewSubmission(attempts: StudentCurriculumAttempt[]): Submission | null {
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
    const latestSubmission = attempts[0]?.submission ?? null
    const reviewSubmission = selectReviewSubmission(attempts)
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
    const dueOn = milestoneDue ?? outlineLesson?.due_on ?? windowClose

    const hasFeedback = !isBlankFeedback(latestSubmission?.feedback)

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
      assigned: outlineLesson?.assigned ?? progressLesson?.assigned ?? true,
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
      reviewSubmission,
      grade: latestSubmission?.grade ?? null,
      hasFeedback,
      submissionPreview: buildSubmissionPreview(latestSubmission),
      lastActivityAt,
      isCurrent: currentLessonId !== null && id === currentLessonId,
    }
    lessonsById.set(id, row)
    return row
  }

  const mode: CourseOutlineMode = outline?.mode ?? fallbackMode(progress)
  const isProgramMode = mode === 'program'

  // Index outline lessons and module/week metadata so assigned lessons keep their exact
  // outline status, dates, and current/this-week flags while every curriculum lesson stays
  // in its true course position and week/part group.
  const outlineLessonById = new Map<
    number,
    {
      lesson: CourseOutlineLesson
      week: number | null
      opensOn: string | null
      thisWeek: boolean
      current: boolean
      groupKey: string
    }
  >()
  const outlineGroupByModWeek = new Map<
    string,
    { key: string; opensOn: string | null; thisWeek: boolean; current: boolean }
  >()
  if (outline) {
    for (const outlineMod of outline.modules) {
      for (const group of outlineMod.groups) {
        if (group.week !== null) {
          outlineGroupByModWeek.set(`${outlineMod.id}:${group.week}`, {
            key: group.key,
            opensOn: group.opens_on,
            thisWeek: group.this_week,
            current: group.current,
          })
        }
        for (const outlineLesson of group.lessons) {
          outlineLessonById.set(outlineLesson.id, {
            lesson: outlineLesson,
            week: group.week,
            opensOn: group.opens_on,
            thisWeek: group.this_week,
            current: group.current,
            groupKey: group.key,
          })
        }
      }
    }
  }

  const outlineModuleById = new Map(outline ? outline.modules.map((mod) => [mod.id, mod]) : [])

  // Compute true course-order modules and lessons from progress.modules (sorted by module
  // position; lessons ordered by release_day, position, id). Fall back to outline.modules
  // only if progress.modules has no entries.
  const orderedProgressModules = [...progress.modules].sort((a, b) => a.position - b.position)
  const modules: StudentCurriculumModule[] = []
  const seenLessonIds = new Set<number>()

  // Track 1-based course positions across all curriculum lessons for self-paced/library parts.
  let coursePosition = 0

  for (const [modIndex, progressMod] of orderedProgressModules.entries()) {
    const orderedLessons = [...progressMod.lessons].sort((a, b) => {
      if (a.release_day !== b.release_day) return a.release_day - b.release_day
      if (a.position !== b.position) return a.position - b.position
      return a.id - b.id
    })
    if (!orderedLessons.length) continue

    const outlineMod = outlineModuleById.get(progressMod.id)
    const outlineModLessonIds = outlineMod
      ? new Set(outlineMod.groups.flatMap((group) => group.lessons.map((lesson) => lesson.id)))
      : null
    const outlineCoversModule = Boolean(
      outlineMod && orderedLessons.every((lesson) => outlineModLessonIds!.has(lesson.id)),
    )

    if (outlineCoversModule && outlineMod) {
      const groups: StudentCurriculumGroup[] = outlineMod.groups.map((group) => {
        const normalizedLabel = group.label
          ? group.label.replace(/ · lessons (\d+–\d+)$/, ' · positions $1 in this course')
          : null
        const rows = group.lessons.map((outlineLesson) => {
          coursePosition += 1
          seenLessonIds.add(outlineLesson.id)
          return buildRow({
            id: outlineLesson.id,
            title: outlineLesson.title,
            moduleId: progressMod.id,
            moduleName: progressMod.name,
            groupKey: group.key,
            groupLabel: normalizedLabel,
            week: group.week,
            outlineLesson,
            progressLesson: progressLessonById.get(outlineLesson.id)?.lesson,
          })
        })
        return {
          key: group.key,
          label: normalizedLabel,
          week: group.week,
          opensOn: isProgramMode ? group.opens_on : null,
          thisWeek: isProgramMode ? group.this_week : false,
          isCurrentGroup: group.current,
          lessons: rows,
        }
      })

      modules.push({
        id: progressMod.id,
        name: progressMod.name,
        number: modIndex + 1,
        groups,
      })
      continue
    }

    // Fallback when outline is unavailable or partial (without include_unassigned=true):
    // infer the module's week offset from any assigned outline lesson and keep every lesson
    // in its true course position and week/part group.
    let inferredDayOffset = 0
    for (const lesson of orderedLessons) {
      const outlineEntry = outlineLessonById.get(lesson.id)
      if (outlineEntry?.week) {
        inferredDayOffset = (outlineEntry.week - 1) * 7 - Math.floor(lesson.release_day / 7) * 7
        break
      }
    }

    const positioned = orderedLessons.map((lesson) => {
      coursePosition += 1
      const outlineEntry = outlineLessonById.get(lesson.id)
      const curriculumWeek =
        outlineEntry?.week ?? Math.floor((inferredDayOffset + lesson.release_day) / 7) + 1
      return { lesson, outlineEntry, curriculumWeek, coursePosition }
    })

    const weekBuckets = new Map<number, typeof positioned>()
    for (const item of positioned) {
      const bucket = weekBuckets.get(item.curriculumWeek) ?? []
      bucket.push(item)
      weekBuckets.set(item.curriculumWeek, bucket)
    }

    const sortedWeeks = Array.from(weekBuckets.keys()).sort((a, b) => a - b)
    const collapseToSingleGroup = !isProgramMode && sortedWeeks.length < 2
    const rawGroups: Array<{ week: number | null; items: typeof positioned }> = collapseToSingleGroup
      ? [{ week: null, items: positioned }]
      : sortedWeeks.map((week) => ({ week, items: weekBuckets.get(week)! }))

    const groups: StudentCurriculumGroup[] = rawGroups.map((bucket, groupIndex) => {
      const outlineGroupMeta =
        bucket.week !== null ? outlineGroupByModWeek.get(`${progressMod.id}:${bucket.week}`) : undefined
      const firstPos = bucket.items[0].coursePosition
      const lastPos = bucket.items[bucket.items.length - 1].coursePosition
      const groupLabel = isProgramMode
        ? `Week ${bucket.week}`
        : collapseToSingleGroup
          ? null
          : `Part ${groupIndex + 1} · positions ${firstPos}–${lastPos} in this course`
      const groupKey = outlineGroupMeta?.key ?? `p${progressMod.id}-${groupIndex + 1}`
      const groupWeek = isProgramMode ? bucket.week : null

      const rows = bucket.items.map(({ lesson, outlineEntry }) => {
        seenLessonIds.add(lesson.id)
        return buildRow({
          id: lesson.id,
          title: lesson.title,
          moduleId: progressMod.id,
          moduleName: progressMod.name,
          groupKey,
          groupLabel,
          week: groupWeek,
          outlineLesson: outlineEntry?.lesson,
          progressLesson: lesson,
        })
      })

      return {
        key: groupKey,
        label: groupLabel,
        week: groupWeek,
        opensOn: isProgramMode ? (outlineGroupMeta?.opensOn ?? null) : null,
        thisWeek: isProgramMode ? Boolean(outlineGroupMeta?.thisWeek) : false,
        isCurrentGroup: outlineGroupMeta?.current ?? rows.some((row) => row.isCurrent),
        lessons: rows,
      }
    })

    modules.push({
      id: progressMod.id,
      name: progressMod.name,
      number: modIndex + 1,
      groups,
    })
  }

  // Fallback if outline contains any module/lessons not present in progress.modules.
  if (outline) {
    for (const outlineMod of outline.modules) {
      const groups: StudentCurriculumGroup[] = []
      for (const group of outlineMod.groups) {
        const missing = group.lessons.filter((lesson) => !seenLessonIds.has(lesson.id))
        if (!missing.length) continue
        groups.push({
          key: group.key,
          label: group.label,
          week: group.week,
          opensOn: group.opens_on,
          thisWeek: group.this_week,
          isCurrentGroup: group.current,
          lessons: missing.map((outlineLesson) => {
            seenLessonIds.add(outlineLesson.id)
            return buildRow({
              id: outlineLesson.id,
              title: outlineLesson.title,
              moduleId: outlineMod.id,
              moduleName: outlineMod.name,
              groupKey: group.key,
              groupLabel: group.label,
              week: group.week,
              outlineLesson,
              progressLesson: progressLessonById.get(outlineLesson.id)?.lesson,
            })
          }),
        })
      }
      if (!groups.length) continue
      modules.push({
        id: outlineMod.id,
        name: outlineMod.name,
        number: modules.length + 1,
        groups,
      })
    }
  }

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
    mode,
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
