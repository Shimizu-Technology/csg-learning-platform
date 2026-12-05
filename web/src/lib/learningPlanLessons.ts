import type { LearningPlanEditorLesson } from '../types/api'
import { parseLessonNumberQuery } from './lessonTitle'

/** Lessons of one week (or, for self-paced courses, the whole module) in course order. */
export interface PlanLessonWeek {
  week: number | null
  lessons: LearningPlanEditorLesson[]
}

export interface PlanLessonModule {
  id: number
  name: string
  weeks: PlanLessonWeek[]
  /** Not finished and not yet placed anywhere in the plan: what "Add all remaining" adds. */
  remaining: LearningPlanEditorLesson[]
}

/** Every step handed in: done, or waiting for review. Finished lessons don't need a place in a catch-up plan. */
export const isFinished = (lesson: LearningPlanEditorLesson) => lesson.completed

const normalize = (value: string) => value.toLocaleLowerCase().normalize('NFKD').replace(/\p{M}/gu, '').trim()

/**
 * Matches every word of the query against the lesson number, title, and module.
 * Supports "218", "#218", "lesson 218", and "week 3" (or "wk 3").
 */
export function matchesQuery(lesson: LearningPlanEditorLesson, query: string) {
  const numberId = parseLessonNumberQuery(query)
  if (numberId !== null && lesson.id === numberId) return true
  let text = normalize(query)
  const week = text.match(/\b(?:week|wk)\s*(\d+)\b/)
  if (week) {
    if (lesson.week !== Number(week[1])) return false
    text = text.replace(week[0], ' ')
  }
  const words = text.split(/\s+/).filter(Boolean).map((word) => word.replace(/^#(?=\d+$)/, ''))
  const haystack = normalize(`${lesson.id} ${lesson.title} ${lesson.module_name}`)
  return words.every((word) => haystack.includes(word))
}

/**
 * Groups the assigned lessons (already in course order) by module, then week.
 * `placed` holds lessons the plan already uses, so they never count as remaining.
 * Lessons hidden by the search or the finished filter drop out of the groups,
 * but a module's remaining count covers the whole module.
 * When the query is a lesson number, an exact-id match is ranked first.
 */
export function groupPlanLessons(
  lessons: LearningPlanEditorLesson[],
  { query = '', showFinished = false, placed = new Set<number>() }: { query?: string; showFinished?: boolean; placed?: ReadonlySet<number> } = {},
): PlanLessonModule[] {
  const modules: PlanLessonModule[] = []
  const byId = new Map<number, PlanLessonModule>()
  for (const lesson of lessons) {
    let mod = byId.get(lesson.module_id)
    if (!mod) {
      mod = { id: lesson.module_id, name: lesson.module_name, weeks: [], remaining: [] }
      byId.set(lesson.module_id, mod)
      modules.push(mod)
    }
    if (!isFinished(lesson) && !placed.has(lesson.id)) mod.remaining.push(lesson)
    if ((!showFinished && isFinished(lesson)) || !matchesQuery(lesson, query)) continue
    const last = mod.weeks.at(-1)
    if (last && last.week === lesson.week) last.lessons.push(lesson)
    else mod.weeks.push({ week: lesson.week, lessons: [lesson] })
  }
  const exactId = parseLessonNumberQuery(query)
  if (exactId !== null) {
    const modIndex = modules.findIndex((mod) => mod.weeks.some((week) => week.lessons.some((lesson) => lesson.id === exactId)))
    if (modIndex >= 0) {
      const [exactMod] = modules.splice(modIndex, 1)
      const weekIndex = exactMod.weeks.findIndex((week) => week.lessons.some((lesson) => lesson.id === exactId))
      if (weekIndex >= 0) {
        const [exactWeek] = exactMod.weeks.splice(weekIndex, 1)
        const lessonIndex = exactWeek.lessons.findIndex((lesson) => lesson.id === exactId)
        if (lessonIndex > 0) {
          const [exactLesson] = exactWeek.lessons.splice(lessonIndex, 1)
          exactWeek.lessons.unshift(exactLesson)
        }
        exactMod.weeks.unshift(exactWeek)
      }
      modules.unshift(exactMod)
    }
  }
  return modules
}

export const visibleLessonCount = (modules: PlanLessonModule[]) => modules.reduce((total, mod) => total + mod.weeks.reduce((sum, week) => sum + week.lessons.length, 0), 0)

export const lessonCountLabel = (count: number) => `${count.toLocaleString()} ${count === 1 ? 'lesson' : 'lessons'}`
