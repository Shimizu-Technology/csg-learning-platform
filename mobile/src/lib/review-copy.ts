import type { components } from './api.generated';

export type CourseReview = {
  review_offer?: components['schemas']['ReviewOffer'];
  instructor_response_target?: string | null;
};

// Mirrors web/src/lib/reviewCopy.ts. Only an unset offer uses the old class wording.
export function courseReviewMode(course?: CourseReview) {
  const offer = course?.review_offer;
  if (offer == null) return 'legacy';
  return offer === 'project' || offer === 'check_card' ? 'included' : 'unreviewed';
}

export function blockReviewMode(course?: CourseReview, included?: boolean) {
  const mode = courseReviewMode(course);
  return mode === 'included' && included !== true ? 'unreviewed' : mode;
}

export function waitsForReview(course: CourseReview, item: components['schemas']['MyWorkItem']) {
  return item.status !== 'submitted' && blockReviewMode(course, item.course_review_included) !== 'unreviewed';
}

export function homeReviewPromise(course: CourseReview, reviewer?: string | null) {
  if (courseReviewMode(course) !== 'included') return '';
  const who = reviewer?.trim() || 'Your instructor';
  const promise = course.review_offer === 'project' ? 'review your project' : 'send one written reply to your check card';
  return `${who} will ${promise}${timing(course)}.`;
}

function timing(course: CourseReview) {
  const time = course.instructor_response_target?.trim().replace(/[\s.]+$/, '').replace(/\breviewed\s+/i, '');
  return time ? ` ${/^\d/.test(time) ? 'within ' : ''}${time}` : '';
}

export function lessonReviewPromise(course: CourseReview, included?: boolean, submitted = false) {
  if (blockReviewMode(course, included) !== 'included') return '';
  return course.review_offer === 'check_card'
    ? `One written reply to your check card${timing(course)}. Your instructor will reply here.`
    : homeReviewPromise(course) + (submitted ? ' Feedback will appear here.' : '');
}
