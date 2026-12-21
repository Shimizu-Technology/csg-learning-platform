import type { components } from '../types/api.generated'

export type CourseReviewContext = {
  review_offer?: components['schemas']['ReviewOffer']
  instructor_response_target?: string | null
}

/**
 * How a lesson work block describes instructor review:
 * - `'legacy'`: cohort has no `review_offer` set (existing classes — keep every word as before).
 * - `'included'`: cohort has `project` or `check_card` AND this block is the marked work.
 * - `'unreviewed'`: cohort has `none`, OR `project` / `check_card` and this block is not marked.
 */
export type BlockReviewMode = 'legacy' | 'included' | 'unreviewed'

/** The school stores a phrase, e.g. "usually reviewed within 2 days". */
export function reviewTiming(phrase?: string | null): string {
  return (phrase?.trim() || 'usually reviewed within 2 days').replace(/\breviewed\s+/i, '')
}

export function courseReviewLine(course: CourseReviewContext): string {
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

export function blockReviewMode(
  course: CourseReviewContext | null | undefined,
  courseReviewIncluded?: boolean,
): BlockReviewMode {
  const offer = course?.review_offer
  if (!offer) return 'legacy'
  if (offer === 'none') return 'unreviewed'
  return courseReviewIncluded === true ? 'included' : 'unreviewed'
}

/**
 * Whether work submitted in this lesson is waiting for a review the course
 * includes. Courses without an explicit offer always wait for one, as before.
 */
export function lessonAwaitsReview(
  course: CourseReviewContext,
  blocks: Array<{ course_review_included?: boolean; learner_state?: string; submissions?: Array<{ grade?: string | null }> }>,
): boolean {
  if (!course.review_offer) return true
  if (course.review_offer === 'none') return false
  return blocks.some((block) => block.course_review_included === true && (block.learner_state === 'submitted' || Boolean(block.submissions?.[0] && !block.submissions[0].grade)))
}

/**
 * Sentence shown on the marked piece of work in a `project` or `check_card`
 * course. Reuses `courseReviewLine` verbatim (never falling back to the school
 * default) and keeps the instructor's name wherever the page already names them.
 */
export function lessonReviewPromise(
  course: CourseReviewContext,
  options?: { reviewerName?: string },
): string {
  const base = courseReviewLine(course)
  const sentence = base.endsWith('.') ? base : `${base}.`
  const name = options?.reviewerName?.trim()
  if (course.review_offer === 'check_card') {
    return `${sentence} ${name || 'Your instructor'} will reply here.`
  }
  if (course.review_offer === 'project' && name) {
    return sentence.replace(/^Your instructor\b/, name)
  }
  return sentence
}

export function lessonWaitingReviewText(options: {
  course?: CourseReviewContext | null
  courseReviewIncluded?: boolean
  v2: boolean
  reviewerName?: string
  legacyResponseTime?: string | null
  canUpdate: boolean
}): { heading: string; body: string; waitingForReview: boolean } {
  const { course, courseReviewIncluded, v2, reviewerName, legacyResponseTime, canUpdate } = options
  const mode = blockReviewMode(course, courseReviewIncluded)
  if (mode === 'unreviewed') {
    return {
      heading: 'Submitted.',
      body: canUpdate ? 'You can still update this submission.' : '',
      waitingForReview: false,
    }
  }
  const heading = v2 ? 'Waiting for review.' : 'Submitted · waiting for review.'
  const updateNote = canUpdate ? ' You can still update this submission before they review it.' : ''
  if (mode === 'included' && course) {
    const promise = lessonReviewPromise(course, { reviewerName: v2 ? reviewerName : undefined })
    const feedbackNote = course.review_offer === 'project' ? ' Feedback will appear here.' : ''
    return {
      heading,
      body: `${promise}${feedbackNote}${updateNote}`,
      waitingForReview: true,
    }
  }
  const reviewer = v2 && reviewerName ? reviewerName : 'Your instructor'
  return {
    heading,
    body: `${reviewer} will review it — ${reviewTiming(legacyResponseTime)}. Feedback will appear here.${updateNote}`,
    waitingForReview: true,
  }
}

export function lessonSubmittedConfirmation(options: {
  action: 'submitted' | 'updated' | 'resubmitted'
  course?: CourseReviewContext | null
  courseReviewIncluded?: boolean
  legacyResponseTime?: string | null
}): string {
  const { action, course, courseReviewIncluded, legacyResponseTime } = options
  const prefix = action === 'updated' ? 'Updated.' : action === 'resubmitted' ? 'Resubmitted.' : 'Submitted.'
  const mode = blockReviewMode(course, courseReviewIncluded)
  if (mode === 'unreviewed') return prefix
  if (mode === 'included' && course) {
    const promise = lessonReviewPromise(course)
    return course.review_offer === 'project' ? `${prefix} ${promise} Feedback will appear here.` : `${prefix} ${promise}`
  }
  return `${prefix} Your instructor will review it — ${reviewTiming(legacyResponseTime)}. Feedback will appear here.`
}

/** The course-card promise away from the lesson where feedback is posted. */
export function homeReviewPromise(course: CourseReviewContext, reviewer?: string | null): string {
  if (!course.review_offer || course.review_offer === 'none') return ''
  const name = reviewer?.trim()
  const line = courseReviewLine(course).replace(/\.$/, '')
  if (course.review_offer === 'check_card') {
    return `${name || 'Your instructor'} will send ${line.replace(/^One /, 'one ')}.`
  }
  return `${line.replace(/^Your instructor/, () => name || 'Your instructor')}.`
}

export function waitingReviewLine(course: CourseReviewContext & {
  reviewer?: { full_name: string } | null
  review_response_time?: string | null
}): string {
  const name = course.reviewer?.full_name.split(' ')[0]
  if (course.review_offer) return homeReviewPromise(course, name)
  const timing = reviewTiming(course.review_response_time)
  return name ? `${name} ${timing.replace(/^usually\s+/i, 'usually reviews ')}` : `Your instructor will review it, ${timing}`
}
