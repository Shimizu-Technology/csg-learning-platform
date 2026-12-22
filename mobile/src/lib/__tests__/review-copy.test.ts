import { blockReviewMode, homeReviewPromise, lessonReviewPromise, type CourseReview } from '../review-copy';

it('keeps unset classes unchanged and never invents a promise for missing marks or unknown offers', () => {
  expect(blockReviewMode(undefined, false)).toBe('legacy');
  expect(blockReviewMode({ review_offer: null }, true)).toBe('legacy');
  expect(lessonReviewPromise({ review_offer: 'project' })).toBe('');
  const unknown = { review_offer: 'future' } as unknown as CourseReview;
  expect(blockReviewMode(unknown, true)).toBe('unreviewed');
  expect(homeReviewPromise(unknown)).toBe('');
  expect(lessonReviewPromise(unknown, true)).toBe('');
});

it('uses only the course timing and the website wording for each kind of reply', () => {
  const card = { review_offer: 'check_card', instructor_response_target: '3 days.. ' } as const;
  expect(homeReviewPromise(card, 'River')).toBe('River will send one written reply to your check card within 3 days.');
  expect(lessonReviewPromise(card, true)).toBe('One written reply to your check card within 3 days. Your instructor will reply here.');
  expect(lessonReviewPromise({ review_offer: 'project' }, true, true)).toBe('Your instructor will review your project. Feedback will appear here.');
  expect(homeReviewPromise({ review_offer: 'project', instructor_response_target: 'usually reviewed within 4 days' })).toBe('Your instructor will review your project usually within 4 days.');
});
