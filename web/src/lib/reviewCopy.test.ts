import { describe, expect, it } from 'vitest'
import {
  blockReviewMode,
  homeReviewPromise,
  courseReviewLine,
  lessonReviewPromise,
  lessonSubmittedConfirmation,
  lessonWaitingReviewText,
  reviewTiming,
} from './reviewCopy'

it.each([
  [undefined, 'usually within 2 days'],
  ['usually reviewed within 3 days', 'usually within 3 days'],
  ['reviewed on Fridays', 'on Fridays'],
  ['within one school day', 'within one school day'],
])('turns %s into a natural review clause', (input, expected) => expect(reviewTiming(input)).toBe(expected))

it.each([
  [null, 'usually reviewed within 2 days.', 'Your instructor will review your work — usually within 2 days.'],
  ['project', '5 Guam business days..', 'Your instructor will review your project within 5 Guam business days.'],
  ['check_card', 'within 3 Guam business days. ', 'One written reply to your check card within 3 Guam business days.'],
  ['project', ' . ', 'Your instructor will review your project'],
  ['check_card', null, 'One written reply to your check card'],
  ['none', 'within 3 Guam business days', 'No project review'],
] as const)('describes a %s review with the time "%s"', (review_offer, instructor_response_target, line) =>
  expect(courseReviewLine({ review_offer, instructor_response_target })).toBe(line),
)

describe('lesson review helpers', () => {
  it('resolves review mode from both the cohort offer and the block inclusion flag', () => {
    expect(blockReviewMode(undefined, false)).toBe('legacy')
    expect(blockReviewMode({ review_offer: null }, true)).toBe('legacy')
    expect(blockReviewMode({ review_offer: 'project' }, true)).toBe('included')
    expect(blockReviewMode({ review_offer: 'project' }, false)).toBe('unreviewed')
    expect(blockReviewMode({ review_offer: 'check_card' }, true)).toBe('included')
    expect(blockReviewMode({ review_offer: 'check_card' }, false)).toBe('unreviewed')
    expect(blockReviewMode({ review_offer: 'none' }, true)).toBe('unreviewed')
    expect(blockReviewMode({ review_offer: 'none' }, false)).toBe('unreviewed')
  })

  it('uses the course card sentences and keeps instructor names where already shown', () => {
    expect(lessonReviewPromise({ review_offer: 'project', instructor_response_target: 'within 5 Guam business days' }))
      .toBe('Your instructor will review your project within 5 Guam business days.')
    expect(lessonReviewPromise({ review_offer: 'project', instructor_response_target: 'within 5 Guam business days' }, { reviewerName: 'Jordan Example' }))
      .toBe('Jordan Example will review your project within 5 Guam business days.')
    expect(lessonReviewPromise({ review_offer: 'project', instructor_response_target: null }))
      .toBe('Your instructor will review your project.')
    expect(lessonReviewPromise({ review_offer: 'check_card', instructor_response_target: 'within 3 Guam business days' }))
      .toBe('One written reply to your check card within 3 Guam business days. Your instructor will reply here.')
    expect(lessonReviewPromise({ review_offer: 'check_card', instructor_response_target: 'within 3 Guam business days' }, { reviewerName: 'Jordan Example' }))
      .toBe('One written reply to your check card within 3 Guam business days. Jordan Example will reply here.')
    expect(lessonReviewPromise({ review_offer: 'check_card', instructor_response_target: null }))
      .toBe('One written reply to your check card. Your instructor will reply here.')
  })

  it('never falls back to the school default for project, check_card, or none', () => {
    const projectWaiting = lessonWaitingReviewText({
      course: { review_offer: 'project', instructor_response_target: null },
      courseReviewIncluded: true,
      v2: true,
      reviewerName: 'Jordan Example',
      legacyResponseTime: 'usually reviewed within 2 days',
      canUpdate: true,
    })
    expect(projectWaiting).toEqual({
      heading: 'Waiting for review.',
      body: 'Jordan Example will review your project. Feedback will appear here. You can still update this submission before they review it.',
      waitingForReview: true,
    })
    expect(projectWaiting.body).not.toContain('2 days')

    const unmarked = lessonWaitingReviewText({
      course: { review_offer: 'project', instructor_response_target: 'within 5 Guam business days' },
      courseReviewIncluded: false,
      v2: true,
      reviewerName: 'Jordan Example',
      canUpdate: true,
    })
    expect(unmarked).toEqual({
      heading: 'Submitted.',
      body: 'You can still update this submission.',
      waitingForReview: false,
    })

    const noneSubmitted = lessonSubmittedConfirmation({
      action: 'submitted',
      course: { review_offer: 'none', instructor_response_target: null },
      courseReviewIncluded: false,
      legacyResponseTime: 'usually reviewed within 2 days',
    })
    expect(noneSubmitted).toBe('Submitted.')
  })

  it('matches existing unset cohorts word for word', () => {
    expect(lessonWaitingReviewText({
      course: { review_offer: null, instructor_response_target: 'usually reviewed within 2 days' },
      v2: true,
      reviewerName: 'Jordan Example',
      legacyResponseTime: 'usually reviewed within 2 days',
      canUpdate: true,
    })).toEqual({
      heading: 'Waiting for review.',
      body: 'Jordan Example will review it — usually within 2 days. Feedback will appear here. You can still update this submission before they review it.',
      waitingForReview: true,
    })
    expect(lessonWaitingReviewText({
      course: { review_offer: null, instructor_response_target: 'usually reviewed within 2 days' },
      v2: false,
      legacyResponseTime: 'usually reviewed within 2 days',
      canUpdate: true,
    })).toEqual({
      heading: 'Submitted · waiting for review.',
      body: 'Your instructor will review it — usually within 2 days. Feedback will appear here. You can still update this submission before they review it.',
      waitingForReview: true,
    })
    expect(lessonSubmittedConfirmation({
      action: 'submitted',
      course: { review_offer: null, instructor_response_target: 'usually reviewed within 2 days' },
      legacyResponseTime: 'usually reviewed within 2 days',
    })).toBe('Submitted. Your instructor will review it — usually within 2 days. Feedback will appear here.')
  })
})

it.each([
  ['within 5 Guam business days', ' within 5 Guam business days.'],
  ['usually reviewed within 2 days', ' usually within 2 days.'],
  ['2 days.', ' within 2 days.'],
  [null, '.'],
])('reads the course time as a sentence (%s)', (instructor_response_target, ending) => {
  for (const name of ['Taylor', undefined]) {
    const who = name || 'Your instructor'
    expect(homeReviewPromise({ review_offer: 'project', instructor_response_target }, name)).toBe(`${who} will review your project${ending}`)
    expect(homeReviewPromise({ review_offer: 'check_card', instructor_response_target }, name)).toBe(`${who} will send one written reply to your check card${ending}`)
    expect(homeReviewPromise({ review_offer: 'none', instructor_response_target }, name)).toBe('')
  }
})
