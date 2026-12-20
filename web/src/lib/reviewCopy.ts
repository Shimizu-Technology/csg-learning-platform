import type { components } from '../types/api.generated'

/** The school stores a phrase, e.g. "usually reviewed within 2 days". */
export function reviewTiming(phrase?: string | null): string {
  return (phrase?.trim() || 'usually reviewed within 2 days').replace(/\breviewed\s+/i, '')
}

export function courseReviewLine(course: {
  review_offer?: components['schemas']['ReviewOffer']
  instructor_response_target?: string | null
}): string {
  const { review_offer: offer, instructor_response_target: target } = course
  if (offer === 'none') return 'No project review'
  // Staff may type a final period; the sentence adds its own.
  const phrase = target?.trim().replace(/[\s.]+$/, '')
  if (!offer) return `Your instructor will review your work — ${reviewTiming(phrase)}.`

  const promise = offer === 'project'
    ? 'Your instructor will review your project'
    : 'One written reply to your check card'
  if (!phrase) return promise
  const time = reviewTiming(phrase)
  return `${promise} ${/^\d/.test(time) ? 'within ' : ''}${time}.`
}
