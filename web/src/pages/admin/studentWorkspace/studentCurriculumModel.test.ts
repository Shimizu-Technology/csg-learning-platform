import { describe, expect, it } from 'vitest'
import { formatShortDate } from '../../../lib/format'
import { configureSchoolTime } from '../../../lib/schoolTime'
import type {
  CourseOutline,
  StudentLessonVideoProgress,
  StudentProgressResponse,
  Submission,
} from '../../../types/api'
import {
  buildStudentCurriculumModel,
  filterStudentCurriculumModules,
} from './studentCurriculumModel'

const baseSubmission = (overrides: Partial<Submission>): Submission => ({
  id: 1,
  latest_submission_id: 1,
  cohort_id: 1,
  enrollment_id: 11,
  content_block_id: 100,
  user_id: 6,
  user_name: 'Kelvan Student',
  submission_type: 'text_submission',
  text: null,
  grade: null,
  grading_scale: 'letter_abc_redo',
  feedback: null,
  graded_by: null,
  graded_at: null,
  github_issue_url: null,
  github_code_url: null,
  repo_url: null,
  pr_url: null,
  live_url: null,
  branch: null,
  commit_sha: null,
  notes: null,
  num_submissions: 1,
  created_at: '2026-12-01T10:00:00Z',
  updated_at: '2026-12-01T10:00:00Z',
  content_block_title: 'Exercise',
  content_block_type: 'exercise',
  lesson_id: 218,
  lesson_title: 'Create the Organizer React Client',
  module_id: 2,
  module_name: 'React Client',
  module_position: 1,
  filename: null,
  submission_config: {},
  language_hint: null,
  rubric: null,
  cohort_name: 'Fall Cohort',
  course_delivery: 'program',
  week_number: 2,
  ...overrides,
})

const progress: StudentProgressResponse = {
  enrollment: { id: 11, status: 'active', module_assignments: [] },
  user: {
    id: 6,
    full_name: 'Kelvan Student',
    email: 'kelvan@example.com',
    github_username: 'kelvan-dev',
    avatar_url: null,
    last_sign_in_at: null,
    last_seen_at: null,
  },
  cohort: {
    id: 1,
    name: 'Fall Cohort',
    start_date: '2026-11-01',
    status: 'active',
    course_delivery: 'program',
  },
  continue_lesson: { id: 218, title: 'Create the Organizer React Client' },
  personal_plan: {
    title: 'Kelvan Plan',
    description: null,
    target_date: '2026-12-30',
    next_check_in_on: null,
    updated_at: '2026-12-01T00:00:00Z',
    required_count: 3,
    completed_count: 1,
    awaiting_review_count: 1,
    submission_deadlines: [],
    next_lesson: null,
    milestones: [
      {
        title: 'React Client Milestone',
        due_on: '2026-12-12',
        completed_count: 0,
        required_count: 1,
        lessons: [
          {
            lesson_id: 218,
            module_id: 2,
            title: 'Create the Organizer React Client',
            required: true,
            available: true,
            completed: false,
            learner_status: 'redo',
            review_status: 'redo_requested',
          },
        ],
      },
    ],
    requirement_changes: [
      {
        lesson_id: 105,
        title: 'HTTP 218 Reference Notes',
        required: false,
        reason: 'Already demonstrated in prior work',
      },
    ],
  },
  overall_progress: { completed: 2, total: 5, percentage: 40 },
  recent_activity: [],
  modules: [
    {
      id: 1,
      name: 'Foundations',
      module_type: 'prework',
      position: 0,
      total_blocks: 2,
      completed_blocks: 1,
      progress_percentage: 50,
      lessons: [
        {
          id: 101,
          title: 'Course Welcome',
          lesson_type: 'reading',
          position: 0,
          release_day: 0,
          required: true,
          assigned: true,
          available: true,
          unlock_date: '2026-11-01',
          total_blocks: 1,
          completed_blocks: 1,
          completed: true,
          learner_status: 'done',
          lesson_assignment: null,
          blocks: [
            {
              id: 1001,
              title: 'Welcome reading',
              block_type: 'text',
              position: 0,
              status: 'completed',
              completed_at: '2026-11-02T04:00:00Z',
              submission: null,
            },
          ],
        },
        {
          id: 105,
          title: 'HTTP 218 Reference Notes',
          lesson_type: 'exercise',
          position: 1,
          release_day: 2,
          required: false,
          assigned: true,
          available: true,
          unlock_date: '2026-11-03',
          total_blocks: 1,
          completed_blocks: 1,
          completed: true,
          learner_status: 'done',
          review_status: 'reviewed',
          lesson_assignment: null,
          blocks: [
            {
              id: 1005,
              title: 'HTTP Notes',
              block_type: 'exercise',
              position: 0,
              status: 'completed',
              completed_at: '2026-11-04T06:00:00Z',
              submission: {
                id: 50,
                grade: 'A',
                feedback: 'Great summary!',
                submitted_at: '2026-11-04T05:00:00Z',
                graded_at: '2026-11-04T06:00:00Z',
              },
            },
          ],
        },
      ],
    },
    {
      id: 2,
      name: 'React Client',
      module_type: 'live_class',
      position: 1,
      total_blocks: 3,
      completed_blocks: 1,
      progress_percentage: 33,
      lessons: [
        {
          id: 218,
          title: 'Create the Organizer React Client',
          lesson_type: 'exercise',
          position: 0,
          release_day: 7,
          required: true,
          assigned: true,
          available: true,
          unlock_date: '2026-11-08',
          total_blocks: 1,
          completed_blocks: 0,
          completed: false,
          learner_status: 'redo',
          review_status: 'redo_requested',
          lesson_assignment: null,
          blocks: [
            {
              id: 2018,
              title: 'Organizer App',
              block_type: 'exercise',
              position: 0,
              status: 'in_progress',
              completed_at: null,
              submission: {
                id: 62,
                grade: 'R',
                feedback: 'Please fix the form state.',
                submitted_at: '2026-12-03T12:00:00Z',
                graded_at: '2026-12-03T14:00:00Z',
              },
            },
          ],
        },
        {
          id: 219,
          title: 'State & Effects',
          lesson_type: 'exercise',
          position: 1,
          release_day: 8,
          required: true,
          assigned: true,
          available: true,
          unlock_date: '2026-11-09',
          total_blocks: 1,
          completed_blocks: 1,
          completed: true,
          learner_status: 'awaiting_review',
          review_status: 'awaiting_review',
          lesson_assignment: null,
          blocks: [
            {
              id: 2019,
              title: 'State Lab',
              block_type: 'exercise',
              position: 0,
              status: 'completed',
              completed_at: '2026-12-04T08:00:00Z',
              submission: {
                id: 63,
                grade: null,
                feedback: null,
                submitted_at: '2026-12-04T08:00:00Z',
                graded_at: null,
              },
            },
          ],
        },
        {
          id: 220,
          title: 'Deployment Walkthrough',
          lesson_type: 'video',
          position: 2,
          release_day: 9,
          required: true,
          assigned: true,
          available: true,
          unlock_date: '2026-11-10',
          total_blocks: 1,
          completed_blocks: 0,
          completed: false,
          learner_status: 'open',
          lesson_assignment: null,
          blocks: [
            {
              id: 2020,
              title: 'Deploy Video',
              block_type: 'video',
              position: 0,
              status: 'not_started',
              completed_at: null,
              submission: null,
            },
          ],
        },
        {
          id: 225,
          title: 'Bonus Capstone Prep',
          lesson_type: 'reading',
          position: 3,
          release_day: 14,
          required: false,
          assigned: false,
          available: false,
          unlock_date: null,
          total_blocks: 1,
          completed_blocks: 0,
          completed: false,
          lesson_assignment: null,
          blocks: [],
        },
      ],
    },
  ],
}

const outline: CourseOutline = {
  mode: 'program',
  cohort: { id: 1, name: 'Fall Cohort', cohort_type: 'standard', course_delivery: 'program' },
  course_title: 'Web Dev',
  enrollment_status: 'active',
  paused_since: null,
  read_only: false,
  counts: { completed_lessons: 2, total_lessons: 5 },
  course_week: { current: 2, total: 8 },
  lesson_count: 5,
  next_lesson: {
    id: 218,
    title: 'Create the Organizer React Client',
    kind: 'exercise',
    number: 3,
    status: 'redo',
    required: true,
    available: true,
    opens_on: null,
    todo: true,
    redo_block_id: 2018,
    module_id: 2,
    group_key: 'm2-1',
  },
  current_group_key: 'm2-1',
  filters: { todo: 2, redo: 1 },
  modules: [
    {
      id: 1,
      name: 'Foundations',
      number: 1,
      available: true,
      counts: { completed_lessons: 1, total_lessons: 1 },
      groups: [
        {
          key: 'm1-1',
          label: 'Week 1',
          week: 1,
          opens_on: '2026-11-01',
          available: true,
          current: false,
          this_week: false,
          counts: { completed_lessons: 1, total_lessons: 1 },
          lessons: [
            { id: 101, title: 'Course Welcome', kind: 'reading', number: 1, status: 'done', required: true, available: true, opens_on: null, todo: false, redo_block_id: null },
            { id: 105, title: 'HTTP 218 Reference Notes', kind: 'exercise', number: 2, status: 'done', required: false, available: true, opens_on: null, todo: false, redo_block_id: null },
          ],
        },
      ],
    },
    {
      id: 2,
      name: 'React Client',
      number: 2,
      available: true,
      counts: { completed_lessons: 1, total_lessons: 3 },
      groups: [
        {
          key: 'm2-1',
          label: 'Week 2',
          week: 2,
          opens_on: '2026-11-08',
          available: true,
          current: true,
          this_week: true,
          counts: { completed_lessons: 1, total_lessons: 3 },
          lessons: [
            { id: 218, title: 'Create the Organizer React Client', kind: 'exercise', number: 3, status: 'redo', required: true, available: true, opens_on: null, todo: true, redo_block_id: 2018 },
            { id: 219, title: 'State & Effects', kind: 'exercise', number: 4, status: 'awaiting_review', required: true, available: true, opens_on: null, todo: false, redo_block_id: null },
            { id: 220, title: 'Deployment Walkthrough', kind: 'video', number: 5, status: 'open', required: true, available: true, opens_on: null, todo: true, redo_block_id: null },
          ],
        },
      ],
    },
  ],
}

const submissions: Submission[] = [
  baseSubmission({
    id: 50,
    latest_submission_id: 50,
    lesson_id: 105,
    content_block_id: 1005,
    grade: 'A',
    feedback: 'Great summary!',
    text: 'HTTP status codes explained clearly.',
    created_at: '2026-11-04T05:00:00Z',
    graded_at: '2026-11-04T06:00:00Z',
  }),
  baseSubmission({
    id: 61,
    latest_submission_id: 62,
    lesson_id: 218,
    content_block_id: 2018,
    num_submissions: 1,
    grade: 'R',
    feedback: 'Missing form validation.',
    repo_url: 'https://github.com/kelvan-dev/organizer-v1',
    created_at: '2026-12-01T12:00:00Z',
    graded_at: '2026-12-01T14:00:00Z',
  }),
  baseSubmission({
    id: 62,
    latest_submission_id: 62,
    lesson_id: 218,
    content_block_id: 2018,
    num_submissions: 2,
    grade: 'R',
    feedback: 'Please fix the form state.',
    repo_url: 'https://github.com/kelvan-dev/organizer',
    live_url: 'https://organizer-kelvan.netlify.app',
    created_at: '2026-12-03T12:00:00Z',
    graded_at: '2026-12-03T14:00:00Z',
  }),
  baseSubmission({
    id: 63,
    latest_submission_id: 63,
    lesson_id: 219,
    content_block_id: 2019,
    num_submissions: 1,
    grade: null,
    feedback: '   ',
    text: 'Implemented useEffect cleanup\nand custom hook for state.',
    created_at: '2026-12-04T08:00:00Z',
  }),
]

const lessonVideos: StudentLessonVideoProgress[] = [
  {
    content_block_id: 2020,
    title: 'Deploy Video',
    lesson_title: 'Deployment Walkthrough',
    module_title: 'React Client',
    cohort_id: 1,
    cohort_name: 'Fall Cohort',
    duration_seconds: 600,
    last_position_seconds: 180,
    total_watched_seconds: 180,
    progress_percentage: 30,
    completed: false,
    completed_at: null,
    last_watched_at: '2026-12-05T02:00:00Z',
  },
]

describe('buildStudentCurriculumModel', () => {
  it('groups lessons in course order with plan overrides, milestones, statuses, attempts, and activity dates', () => {
    const model = buildStudentCurriculumModel({ progress, outline, submissions, lessonVideos })

    expect(model.currentLessonId).toBe(218)
    expect(model.counts).toEqual({
      all: 6,
      needs_review: 1,
      redo: 1,
      in_progress: 1,
      not_started: 1,
      done: 2,
    })

    const l101 = model.lessonsById.get(101)!
    expect(l101.status).toBe('done')
    expect(l101.lastActivityAt).toBe('2026-11-02T04:00:00Z')

    const l105 = model.lessonsById.get(105)!
    expect(l105.status).toBe('graded')
    expect(l105.required).toBe(false)
    expect(l105.planOverride).toEqual({ required: false, reason: 'Already demonstrated in prior work' })
    expect(l105.grade).toBe('A')
    expect(l105.hasFeedback).toBe(true)

    const l218 = model.lessonsById.get(218)!
    expect(l218.isCurrent).toBe(true)
    expect(l218.status).toBe('redo')
    expect(l218.milestones).toEqual([{ title: 'React Client Milestone', dueOn: '2026-12-12' }])
    expect(l218.dueOn).toBe('2026-12-12')
    expect(l218.attempts.map((a) => a.submission.id)).toEqual([62, 61])
    expect(l218.submissionPreview?.repoUrl).toBe('https://github.com/kelvan-dev/organizer')
    expect(l218.submissionPreview?.liveUrl).toBe('https://organizer-kelvan.netlify.app')
    expect(l218.lastActivityAt).toBe('2026-12-03T14:00:00Z')

    const l219 = model.lessonsById.get(219)!
    expect(l219.status).toBe('awaiting_review')
    expect(l219.hasFeedback).toBe(false)
    expect(l219.submissionPreview?.textPreview).toBe('Implemented useEffect cleanup and custom hook for state.')

    const l220 = model.lessonsById.get(220)!
    expect(l220.status).toBe('in_progress')
    expect(l220.lastActivityAt).toBe('2026-12-05T02:00:00Z')

    // Unassigned lesson stays in its true curriculum week group (Week 3) rather than a trailing bucket.
    const l225 = model.lessonsById.get(225)!
    expect(l225.assigned).toBe(false)
    expect(l225.status).toBe('not_started')
    expect(l225.groupLabel).toBe('Week 3')
    expect(l225.week).toBe(3)
  })

  it('preserves true course order and week/part grouping when assignments are partial', () => {
    const partialProgress: StudentProgressResponse = {
      ...progress,
      modules: [
        {
          id: 1,
          name: 'Foundations',
          module_type: 'prework',
          position: 0,
          total_blocks: 2,
          completed_blocks: 1,
          progress_percentage: 50,
          lessons: [
            {
              id: 101,
              title: 'Day 1 Assigned',
              lesson_type: 'reading',
              position: 0,
              release_day: 0,
              required: true,
              assigned: true,
              available: true,
              unlock_date: '2026-11-01',
              total_blocks: 1,
              completed_blocks: 1,
              completed: true,
              learner_status: 'done',
              lesson_assignment: null,
              blocks: [],
            },
            {
              id: 102,
              title: 'Day 2 Unassigned Middle',
              lesson_type: 'exercise',
              position: 1,
              release_day: 1,
              required: true,
              assigned: false,
              available: false,
              unlock_date: null,
              total_blocks: 1,
              completed_blocks: 0,
              completed: false,
              lesson_assignment: null,
              blocks: [],
            },
            {
              id: 103,
              title: 'Day 3 Assigned',
              lesson_type: 'exercise',
              position: 2,
              release_day: 2,
              required: true,
              assigned: true,
              available: true,
              unlock_date: '2026-11-03',
              total_blocks: 1,
              completed_blocks: 0,
              completed: false,
              learner_status: 'open',
              lesson_assignment: null,
              blocks: [],
            },
            {
              id: 104,
              title: 'Week 2 Unassigned Only',
              lesson_type: 'exercise',
              position: 0,
              release_day: 7,
              required: true,
              assigned: false,
              available: false,
              unlock_date: null,
              total_blocks: 1,
              completed_blocks: 0,
              completed: false,
              lesson_assignment: null,
              blocks: [],
            },
            {
              id: 106,
              title: 'Week 3 Assigned',
              lesson_type: 'exercise',
              position: 0,
              release_day: 14,
              required: true,
              assigned: true,
              available: true,
              unlock_date: '2026-11-15',
              total_blocks: 1,
              completed_blocks: 0,
              completed: false,
              learner_status: 'open',
              lesson_assignment: null,
              blocks: [],
            },
          ],
        },
      ],
    }

    const partialOutline: CourseOutline = {
      ...outline,
      mode: 'program',
      modules: [
        {
          id: 1,
          name: 'Foundations',
          number: 1,
          available: true,
          counts: { completed_lessons: 1, total_lessons: 3 },
          groups: [
            {
              key: 'm1-1',
              label: 'Week 1',
              week: 1,
              opens_on: '2026-11-01',
              available: true,
              current: true,
              this_week: true,
              counts: { completed_lessons: 1, total_lessons: 2 },
              lessons: [
                { id: 101, title: 'Day 1 Assigned', kind: 'reading', number: 1, status: 'done', required: true, available: true, opens_on: null, todo: false, redo_block_id: null },
                { id: 103, title: 'Day 3 Assigned', kind: 'exercise', number: 2, status: 'open', required: true, available: true, opens_on: null, todo: true, redo_block_id: null },
              ],
            },
            {
              key: 'm1-2',
              label: 'Week 3',
              week: 3,
              opens_on: '2026-11-15',
              available: true,
              current: false,
              this_week: false,
              counts: { completed_lessons: 0, total_lessons: 1 },
              lessons: [
                { id: 106, title: 'Week 3 Assigned', kind: 'exercise', number: 3, status: 'open', required: true, available: true, opens_on: null, todo: true, redo_block_id: null },
              ],
            },
          ],
        },
      ],
    }

    const programModel = buildStudentCurriculumModel({
      progress: partialProgress,
      outline: partialOutline,
      submissions: [],
      lessonVideos: [],
    })
    const programGroups = programModel.modules[0].groups
    expect(programGroups.map((g) => g.label)).toEqual(['Week 1', 'Week 2', 'Week 3'])
    expect(programGroups[0].lessons.map((l) => [l.id, l.assigned])).toEqual([
      [101, true],
      [102, false],
      [103, true],
    ])
    expect(programGroups[1].lessons.map((l) => [l.id, l.assigned])).toEqual([[104, false]])
    expect(programGroups[2].lessons.map((l) => [l.id, l.assigned])).toEqual([[106, true]])
    // Synthesized group keys (Week 2 missing from outline) must not collide with outline group keys.
    expect(new Set(programGroups.map((g) => g.key)).size).toBe(programGroups.length)
    expect(programGroups.map((g) => g.key)).toEqual(['m1-1', 'p1-2', 'm1-2'])

    // Self-paced mode preserves course order across multi-week parts with unassigned lessons in place.
    const selfPacedModel = buildStudentCurriculumModel({
      progress: {
        ...partialProgress,
        cohort: { ...partialProgress.cohort, course_delivery: 'self_paced' },
      },
      outline: { ...partialOutline, mode: 'self_paced' },
      submissions: [],
      lessonVideos: [],
    })
    const selfPacedGroups = selfPacedModel.modules[0].groups
    expect(selfPacedGroups.map((g) => g.label)).toEqual([
      'Part 1 · positions 1–3 in this course',
      'Part 2 · positions 4–4 in this course',
      'Part 3 · positions 5–5 in this course',
    ])
    expect(selfPacedGroups[0].lessons.map((l) => l.id)).toEqual([101, 102, 103])
  })

  it('shows the newest attempt while keeping the review shortcut on the block that needs a redo', () => {
    const newest = baseSubmission({
      id: 100,
      latest_submission_id: 100,
      lesson_id: 218,
      content_block_id: 2020,
      grade: 'A',
      text: 'New attempt on another exercise.',
      created_at: '2026-12-05T04:00:00Z',
    })
    const model = buildStudentCurriculumModel({ progress, outline, submissions: [...submissions, newest], lessonVideos })
    const row = model.lessonsById.get(218)!
    expect(row.submissionPreview?.textPreview).toBe(newest.text)
    expect(row.grade).toBe('A')
    expect(row.hasFeedback).toBe(false)
    expect(row.status).toBe('redo')
    expect(row.reviewSubmission?.id).toBe(62)
  })

  it('filters by lesson number (ranking exact id first), title, and status', () => {
    const model = buildStudentCurriculumModel({ progress, outline, submissions, lessonVideos })

    const byBareNumber = filterStudentCurriculumModules(model.modules, { query: '218', statusFilter: 'all' })
    const bareMatchedIds = byBareNumber.flatMap((mod) => mod.groups.flatMap((group) => group.lessons.map((l) => l.id)))
    expect(bareMatchedIds).toEqual([218, 105])

    const byHashNumber = filterStudentCurriculumModules(model.modules, { query: '#218', statusFilter: 'all' })
    expect(byHashNumber.flatMap((mod) => mod.groups.flatMap((group) => group.lessons.map((l) => l.id)))).toEqual([218])

    const byLessonPrefix = filterStudentCurriculumModules(model.modules, { query: 'lesson 218', statusFilter: 'all' })
    expect(byLessonPrefix.flatMap((mod) => mod.groups.flatMap((g) => g.lessons.map((l) => l.id)))).toEqual([218])

    const needsReview = filterStudentCurriculumModules(model.modules, { query: '', statusFilter: 'needs_review' })
    expect(needsReview.flatMap((mod) => mod.groups.flatMap((g) => g.lessons.map((l) => l.id)))).toEqual([219])

    const done = filterStudentCurriculumModules(model.modules, { query: '', statusFilter: 'done' })
    expect(done.flatMap((mod) => mod.groups.flatMap((g) => g.lessons.map((l) => l.id)))).toEqual([101, 105])

    const notStarted = filterStudentCurriculumModules(model.modules, { query: '', statusFilter: 'not_started' })
    expect(notStarted.flatMap((mod) => mod.groups.flatMap((g) => g.lessons.map((l) => l.id)))).toEqual([225])
  })

  it('preserves full submission-window close timestamps so fallback due dates cross into the school calendar day', () => {
    configureSchoolTime({ time_zone: 'Asia/Tokyo', time_zone_label: 'JST' })
    try {
      const lateUtcClose = '2026-12-10T15:30:00Z' // 2026-12-11 00:30 in UTC+9 school time
      const fallbackProgress: StudentProgressResponse = {
        ...progress,
        personal_plan: null,
        modules: [
          {
            ...progress.modules[0],
            lessons: [
              {
                ...progress.modules[0].lessons[0],
                id: 301,
                title: 'Timezone Window Check',
                submission_window: {
                  submissions_closed: false,
                  submissions_close_at: lateUtcClose,
                  extended: false,
                  week_number: 1,
                  status: 'open',
                },
              },
            ],
          },
        ],
      }

      const model = buildStudentCurriculumModel({
        progress: fallbackProgress,
        outline: null,
        submissions: [],
        lessonVideos: [],
      })

      const row = model.lessonsById.get(301)!
      expect(row.dueOn).toBe(lateUtcClose)
      expect(formatShortDate(row.dueOn, '', { withYear: false })).toBe('Dec 11')
    } finally {
      configureSchoolTime()
    }
  })
})
