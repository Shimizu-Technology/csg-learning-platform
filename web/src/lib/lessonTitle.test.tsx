import { renderToStaticMarkup } from 'react-dom/server'
import { describe, expect, it } from 'vitest'
import { LessonTitle } from '../components/shared/LessonTitle'
import { formatLessonTitle, lessonMatchesSearchQuery, parseLessonNumberQuery } from './lessonTitle'

describe('lessonTitle helpers', () => {
  it('formats number and title with a middle dot and avoids double prefixing', () => {
    expect(formatLessonTitle(218, 'Create the Organizer React Client')).toBe('218 · Create the Organizer React Client')
    expect(formatLessonTitle('218', '218 · Create the Organizer React Client')).toBe('218 · Create the Organizer React Client')
    expect(formatLessonTitle(null, 'Only title')).toBe('Only title')
    expect(formatLessonTitle(218, '')).toBe('218')
  })

  it('parses 218, #218, lesson 218, and Lesson #218 queries', () => {
    expect(parseLessonNumberQuery('218')).toBe(218)
    expect(parseLessonNumberQuery('#218')).toBe(218)
    expect(parseLessonNumberQuery('lesson 218')).toBe(218)
    expect(parseLessonNumberQuery('Lesson #218')).toBe(218)
    expect(parseLessonNumberQuery('  7  ')).toBe(7)
    expect(parseLessonNumberQuery('0')).toBeNull()
    expect(parseLessonNumberQuery('react')).toBeNull()
    expect(parseLessonNumberQuery('lesson react')).toBeNull()
  })

  it('matches lessons by number format or text', () => {
    const lesson = { id: 218, title: 'Create the Organizer React Client' }
    expect(lessonMatchesSearchQuery(lesson, '218')).toBe(true)
    expect(lessonMatchesSearchQuery(lesson, '#218')).toBe(true)
    expect(lessonMatchesSearchQuery(lesson, 'lesson 218')).toBe(true)
    expect(lessonMatchesSearchQuery(lesson, 'organizer')).toBe(true)
    expect(lessonMatchesSearchQuery(lesson, 'React Module', 'React Module')).toBe(true)
    expect(lessonMatchesSearchQuery(lesson, '219')).toBe(false)
  })

  it('preserves an authored lesson number in the title', () => {
    const title = 'Lesson 2: Sort a seedling list'
    expect(formatLessonTitle(218, title)).toBe('218 · Lesson 2: Sort a seedling list')
    expect(renderToStaticMarkup(<LessonTitle id={218}>{title}</LessonTitle>)).toContain(title)
  })

  it('renders muted number, middle dot, and title', () => {
    const html = renderToStaticMarkup(<LessonTitle id={218}>Create the Organizer React Client</LessonTitle>)
    expect(html).toContain('text-ink-muted')
    expect(html).toContain('tabular-nums')
    expect(html).toContain('218')
    expect(html).toContain(' · ')
    expect(html).toContain('Create the Organizer React Client')
  })
})
