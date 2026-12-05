export const LESSON_TITLE_SEPARATOR = ' · '

/**
 * Plain-text "218 · Create the Organizer React Client".
 * Falls back gracefully when either id or title is missing.
 */
export function formatLessonTitle(
  id: number | string | null | undefined,
  title: string | null | undefined,
): string {
  const cleanTitle = (title ?? '').trim()
  const cleanId = id == null ? '' : String(id).trim()
  if (!cleanId) return cleanTitle
  if (!cleanTitle) return cleanId
  const prefix = `${cleanId}${LESSON_TITLE_SEPARATOR}`
  if (cleanTitle.startsWith(prefix)) return cleanTitle
  return `${prefix}${cleanTitle}`
}

/**
 * Parse a lesson number query such as "218", "#218", "lesson 218", or "lesson #218".
 * Returns the positive integer id, or null when the query is not a lesson-number lookup.
 */
export function parseLessonNumberQuery(query: string): number | null {
  const match = query.trim().match(/^(?:lesson\s+#?|lesson\s+|#)?(\d+)$/i)
  if (!match) return null
  const parsed = Number(match[1])
  if (!Number.isSafeInteger(parsed) || parsed <= 0) return null
  return parsed
}

/**
 * Match a lesson against a client-side search query:
 * supports exact lesson number ("218", "#218", "lesson 218") as well as title/context substring matching.
 */
export function lessonMatchesSearchQuery(
  lesson: { id: number | string; title: string },
  query: string,
  extraText = '',
): boolean {
  const trimmed = query.trim()
  if (!trimmed) return true
  const numberId = parseLessonNumberQuery(trimmed)
  const lessonId = Number(lesson.id)
  if (numberId !== null && lessonId === numberId) return true
  const needle = trimmed.toLowerCase()
  const haystack = `${lesson.id} ${lesson.title} ${extraText}`.toLowerCase()
  return haystack.includes(needle)
}
