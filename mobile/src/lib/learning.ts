import { withoutHelperParams } from './hafa-starter-links';
import { effectiveSubmissionType } from './submission-type';
import { resolveSchoolScope, type SchoolScope } from './school-context';
import type { HelpRequest, Intervention, LessonContentBlock, StaffDashboard, StudentDashboard, StudentProgressDetail, Submission, SubmissionBrief, SubmissionInput, SupportQueue } from './types';

export const learningKeys = {
  dashboards: (userId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'dashboard'] as const,
  dashboard: (userId: number, cohortId?: number | null, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'dashboard', cohortId || 'all'] as const,
  courseOutline: (userId: number, cohortId?: number | null, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'course-outline', cohortId || 'all'] as const,
  weeklyPlan: (userId: number, cohortId?: number | null, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'weekly-plan', cohortId || 'all'] as const,
  privateMeetings: (userId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'private-meetings'] as const,
  lesson: (userId: number, lessonId: number, cohortId?: number | null, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'lesson', lessonId, cohortId ?? 'all'] as const,
  movedModule: (userId: number, moduleId: number, cohortId?: number | null, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'moved-module', moduleId, cohortId ?? 'all'] as const,
  curricula: (userId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'staff-curricula'] as const,
  curriculum: (userId: number, curriculumId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'staff-curriculum', curriculumId] as const,
  learningObjectives: (userId: number, curriculumId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'learning-objectives', curriculumId] as const,
  rubrics: (userId: number, curriculumId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'rubrics', curriculumId] as const,
  resources: (userId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'resources'] as const,
  cohortFiles: (userId: number, cohortId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'cohort-files', cohortId] as const,
  recordings: (userId: number, cohortId?: number | null, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'recordings', ...(cohortId ? [cohortId] : [])] as const,
  profile: (userId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'profile'] as const,
  studentDetail: (userId: number, studentId: number, cohortId?: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'staff-student', cohortId || 'active', studentId] as const,
  submission: (userId: number, submissionId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'staff-submission', submissionId] as const,
  submissionContext: (userId: number, submissionId: number, cohortId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'validated-submission-context', submissionId, cohortId] as const,
  submissions: (userId: number, studentId?: number, cohortId?: number | null, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'staff-submissions', studentId || 'all', cohortId || 'all'] as const,
  feedbackSnippets: (userId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'feedback-snippets'] as const,
  helpRequests: (userId: number, cohortId?: number, contextType?: string, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'help-requests', cohortId || 'all', contextType || 'all'] as const,
  helpRequest: (userId: number, requestId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'help-request', requestId] as const,
  supportQueue: (userId: number, cohortId?: number | null, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'support-queue', cohortId || 'all'] as const,
  intervention: (userId: number, interventionId: number, school?: SchoolScope | null) => ['learning', resolveSchoolScope(school), userId, 'intervention', interventionId] as const,
};

/** Learner writes affect every selected/all-cohort overview, including persisted inactive queries. */
export function isLearnerOverviewQuery(key: readonly unknown[], userId: number, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  return (key[0] === 'cohort-home' && key[1] === scope && key[2] === userId)
    || (key[0] === 'learning' && key[1] === scope && key[2] === userId && (key[3] === 'dashboard' || key[3] === 'weekly-plan' || key[3] === 'course-outline'));
}

/** Current work only; explicit API metadata also handles partial histories. */
export function currentSubmissions<T extends Pick<Submission, 'id' | 'user_id' | 'content_block_id' | 'created_at' | 'enrollment_id' | 'cohort_id' | 'latest_submission_id'>>(submissions: T[]): T[] {
  const latest = new Map<string, T>();
  for (const submission of submissions) {
    const key = `${submission.enrollment_id ? `enrollment:${submission.enrollment_id}` : `legacy:${submission.cohort_id || 'unknown'}:${submission.user_id}`}:${submission.content_block_id}`;
    const previous = latest.get(key);
    const current = submission.latest_submission_id === submission.id;
    const previousCurrent = previous?.latest_submission_id != null && previous.latest_submission_id === previous.id;
    if (!previous || (current && !previousCurrent) || (current === previousCurrent && (Date.parse(submission.created_at) > Date.parse(previous.created_at) || (submission.created_at === previous.created_at && submission.id > previous.id)))) latest.set(key, submission);
  }
  return [...latest.values()].filter(item => !item.latest_submission_id || item.latest_submission_id === item.id);
}

/** Invalidate all cohort variants of the shared projection without replacing a just-saved detail. */
export function isStaffAttentionQuery(key: readonly unknown[], userId: number, school?: SchoolScope | null) {
  const scope = resolveSchoolScope(school);
  return (key[0] === 'cohort-home' && key[1] === scope && key[2] === userId)
    || (key[0] === 'learning' && key[1] === scope && key[2] === userId && (key[3] === 'dashboard' || key[3] === 'support-queue'));
}

export function appendCatalogItem<T extends { id: number }>(items: T[] | undefined, item: T) {
  const current = items || [];
  return current.some((candidate) => candidate.id === item.id)
    ? current.map((candidate) => candidate.id === item.id ? item : candidate)
    : [...current, item];
}

const activeHelpStatuses: HelpRequest['status'][] = ['open', 'acknowledged'];
const activeInterventionStatuses: Intervention['status'][] = ['open', 'contacted', 'waiting_on_student', 'monitoring'];

export function updateSupportQueueHelpRequest(queue: SupportQueue, request: HelpRequest): SupportQueue {
  const helpRequests = [request, ...queue.help_requests.filter((item) => item.id !== request.id)]
    .filter((item) => activeHelpStatuses.includes(item.status));
  const recentlyResolved = request.status === 'resolved'
    ? [request, ...queue.recently_resolved.filter((item) => item.id !== request.id)]
    : queue.recently_resolved.filter((item) => item.id !== request.id);
  const students = queue.students.map((student) => {
    if (!request.student || student.user_id !== request.student.id || student.cohort_id !== request.cohort.id) return student;
    const studentRequests = helpRequests.filter((item) => item.student?.id === student.user_id && item.cohort.id === student.cohort_id);
    return {
      ...student,
      help_request_count: studentRequests.length,
      urgent_help_count: studentRequests.filter((item) => item.urgency === 'urgent').length,
    };
  });

  return {
    ...queue,
    help_requests: helpRequests,
    recently_resolved: recentlyResolved,
    students,
    summary: {
      ...queue.summary,
      open_help_count: helpRequests.filter((item) => item.status === 'open').length,
      acknowledged_help_count: helpRequests.filter((item) => item.status === 'acknowledged').length,
      urgent_help_count: helpRequests.filter((item) => item.urgency === 'urgent').length,
    },
  };
}

export function updateSupportQueueIntervention(queue: SupportQueue, intervention: Intervention): SupportQueue {
  const interventions = [intervention, ...queue.interventions.filter((item) => item.id !== intervention.id)]
    .filter((item) => activeInterventionStatuses.includes(item.status));
  const active = interventions.find((item) => item.enrollment.id === intervention.enrollment.id);
  const students = queue.students.map((student) => student.enrollment_id === intervention.enrollment.id
    ? {
        ...student,
        active_intervention_id: active?.id ?? null,
        intervention_status: active?.status ?? null,
        follow_up_due: active?.follow_up_due ?? false,
      }
    : student);

  return {
    ...queue,
    interventions,
    students,
    summary: {
      ...queue.summary,
      active_intervention_count: interventions.length,
      due_follow_up_count: interventions.filter((item) => item.follow_up_due).length,
    },
  };
}

export function submissionBelongsToStudentProgress(
  submission: Pick<Submission, 'user_id' | 'content_block_id'>,
  progress: StudentProgressDetail,
) {
  return submission.user_id === progress.user.id
    && progress.modules.some((mod) => mod.lessons.some((lesson) => lesson.blocks.some((block) => block.id === submission.content_block_id)));
}

export function isStudentDashboard(value: StudentDashboard | object): value is StudentDashboard {
  return 'enrolled' in value;
}

export function isStaffDashboard(value: StudentDashboard | StaffDashboard | object): value is StaffDashboard {
  return 'cohorts' in value && !('enrolled' in value);
}

export function lessonCompletion(blocks: LessonContentBlock[]) {
  const explicitlyRequired = blocks.filter((block) => block.completion_required);
  const completable = explicitlyRequired.length ? explicitlyRequired : blocks.filter((block) => block.block_type !== 'text' || block.progress);
  const completed = completable.filter((block) => block.progress?.status === 'completed').length;
  return { completed, total: completable.length, percentage: completable.length ? Math.round((completed / completable.length) * 100) : 0 };
}

export function submissionTypeFor(block: LessonContentBlock, requiresGithub = false) {
  return effectiveSubmissionType(block, requiresGithub);
}

export function latestSubmission(submissions: SubmissionBrief[]) {
  return submissions.reduce<SubmissionBrief | null>((latest, submission) => {
    if (!latest) return submission;
    const latestTime = Date.parse(latest.created_at);
    const submissionTime = Date.parse(submission.created_at);
    if (Number.isFinite(latestTime) && Number.isFinite(submissionTime) && submissionTime !== latestTime) {
      return submissionTime > latestTime ? submission : latest;
    }
    return submission.id > latest.id ? submission : latest;
  }, null);
}

export function submissionState(submissions: SubmissionBrief[]) {
  const latest = latestSubmission(submissions);
  return {
    latest,
    passed: Boolean(latest?.grade && latest.grade !== 'R'),
    redo: latest?.grade === 'R',
    editable: Boolean(latest && latest.grade === null),
  };
}

export function isNewSubmissionAttempt(editable: boolean) {
  return !editable;
}

export function canSubmitWork(type: string, values: { text: string; repoUrl: string; liveUrl: string }) {
  if (type === 'text_submission') return Boolean(values.text.trim());
  if (type === 'repo_url_submission') return Boolean(values.repoUrl.trim());
  if (type === 'repo_and_live_url_submission') return Boolean(values.repoUrl.trim() && values.liveUrl.trim());
  return false;
}

export function buildSubmissionInput(contentBlockId: number, type: string, values: { text: string; repoUrl: string; liveUrl: string; prUrl: string; branch: string; commitSha: string; notes: string }): SubmissionInput {
  if (type === 'text_submission') return { content_block_id: contentBlockId, text: values.text.trim() };
  return {
    content_block_id: contentBlockId,
    repo_url: values.repoUrl.trim(),
    live_url: values.liveUrl.trim(),
    pr_url: values.prUrl.trim(),
    branch: values.branch.trim(),
    commit_sha: values.commitSha.trim(),
    notes: values.notes.trim(),
  };
}

/**
 * An http(s) link the app may open outside itself, without any `helper` parameter
 * unless it is a starter link Learn flagged (`keepHelper`, see starterTarget).
 */
export function safeExternalUrl(value: string | null | undefined, { keepHelper = false }: { keepHelper?: boolean } = {}) {
  if (!value) return null;
  const strip = (link: string) => (keepHelper ? link : withoutHelperParams(link));
  try {
    const url = new URL(strip(value));
    return url.protocol === 'https:' || url.protocol === 'http:' ? strip(url.toString()) : null;
  } catch {
    return null;
  }
}

/** Only pass cohort context after checking the submission against student progress. */
export function staffSubmissionPath(submissionId: number, context?: { cohortId: number; studentId: number }) {
  const base = `/staff/submission/${submissionId}` as const;
  return context ? `${base}?cohort_id=${context.cohortId}&student_id=${context.studentId}` as const : base;
}
