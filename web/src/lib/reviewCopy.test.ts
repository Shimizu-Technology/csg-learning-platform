import { expect, it } from 'vitest'
import { courseReviewLine, reviewTiming } from './reviewCopy'
it.each([[undefined, 'usually within 2 days'], ['usually reviewed within 3 days', 'usually within 3 days'], ['reviewed on Fridays', 'on Fridays'], ['within one school day', 'within one school day']])('turns %s into a natural review clause', (input, expected) => expect(reviewTiming(input)).toBe(expected))
it.each([
  [null, 'usually reviewed within 2 days.', 'Your instructor will review your work — usually within 2 days.'],
  ['project', '5 Guam business days..', 'Your instructor will review your project within 5 Guam business days.'],
  ['check_card', 'within 3 Guam business days. ', 'One written reply to your check card within 3 Guam business days.'],
  ['project', ' . ', 'Your instructor will review your project'],
  ['check_card', null, 'One written reply to your check card'],
  ['none', 'within 3 Guam business days', 'No project review'],
] as const)('describes a %s review with the time "%s"', (review_offer, instructor_response_target, line) => expect(courseReviewLine({ review_offer, instructor_response_target })).toBe(line))
