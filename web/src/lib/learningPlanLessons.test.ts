import { describe, expect, it } from 'vitest'
import { groupPlanLessons, matchesQuery } from './learningPlanLessons'
import type { LearningPlanEditorLesson } from '../types/api'

const lesson = (id: number, title: string, week: number | null, extra: Partial<LearningPlanEditorLesson> = {}): LearningPlanEditorLesson => ({ id, title, module_id: 1, module_name: 'React', standard_required: true, week, status: 'open', completed: false, ...extra })

describe('matchesQuery', () => {
  it('treats "week N" as exactly that week', () => {
    expect(matchesQuery(lesson(1, 'React lesson 13', 3), 'react week 1')).toBe(false)
    expect(matchesQuery(lesson(2, 'React lesson 2', 1), 'react week 1')).toBe(true)
    expect(matchesQuery(lesson(3, 'Hooks', 2), 'wk 2 hooks')).toBe(true)
    expect(matchesQuery(lesson(4, 'Hooks', null), 'week 2')).toBe(false)
  })
  it('ignores case and accents', () => {
    expect(matchesQuery(lesson(5, 'Café menus', 1), 'cafe MENU')).toBe(true)
  })
  it('matches lesson numbers in 218, #218, and lesson 218 formats', () => {
    const target = lesson(218, 'Create the Organizer React Client', 4)
    expect(matchesQuery(target, '218')).toBe(true)
    expect(matchesQuery(target, '#218')).toBe(true)
    expect(matchesQuery(target, 'lesson 218')).toBe(true)
    expect(matchesQuery(target, 'Lesson #218')).toBe(true)
    expect(matchesQuery(target, '219')).toBe(false)
  })
})

describe('groupPlanLessons', () => {
  it('counts remaining work across the whole module, whatever the search shows', () => {
    const lessons = [lesson(1, 'Done', 1, { completed: true, status: 'done' }), lesson(2, 'Placed', 1), lesson(3, 'Open', 2), lesson(4, 'Other', 2, { module_id: 2, module_name: 'Node' })]
    const [react, node] = groupPlanLessons(lessons, { query: 'open', placed: new Set([2]) })
    expect(react.remaining.map((item) => item.id)).toEqual([3])
    expect(react.weeks).toEqual([{ week: 2, lessons: [lessons[2]] }])
    expect(node.weeks).toEqual([])
  })
  it('ranks an exact lesson-id match first across modules and weeks', () => {
    const lessons = [
      lesson(10, 'Notes for 218', 1, { module_id: 1, module_name: 'Intro' }),
      lesson(11, 'Review 218', 1, { module_id: 2, module_name: 'React' }),
      lesson(218, 'Create the Organizer React Client', 2, { module_id: 2, module_name: 'React' }),
    ]
    for (const q of ['218', '#218', 'lesson 218']) {
      const grouped = groupPlanLessons(lessons, { query: q })
      expect(grouped[0].id).toBe(2)
      expect(grouped[0].weeks[0].week).toBe(2)
      expect(grouped[0].weeks[0].lessons[0].id).toBe(218)
    }
  })
})
