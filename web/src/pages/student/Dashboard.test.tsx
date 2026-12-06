// @vitest-environment jsdom

import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { renderToStaticMarkup } from 'react-dom/server'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import type { DashboardData, WeeklyPlan } from '../../types/api'
vi.mock('../../lib/brand', async (importOriginal) => {
  const original = await importOriginal<typeof import('../../lib/brand')>()
  return { ...original, brand: { ...original.brand, supportEmail: 'configured-support@example.com' } }
})

import { api } from '../../lib/api'
import { Dashboard } from './Dashboard'
import { PreviewNavigationContext } from '../../contexts/PreviewNavigationContext'
import { StudentExperienceProvider } from '../../lib/studentExperience'

const previewData: DashboardData = {
  enrolled: true,
  user: { id: 0, full_name: 'Student Preview', role: 'student' },
  cohort: { id: 4, name: 'CSG Alumni', cohort_type: 'alumni', start_date: '2026-09-13', status: 'active' },
  overall_progress: { completed: 0, total: 1, percentage: 0 },
  modules: [{
    id: 1,
    name: 'Rails APIs and Databases',
    module_type: 'recording',
    progress_percentage: 0,
    completed_blocks: 0,
    total_blocks: 1,
    assigned: true,
    unlocked: true,
    available: true,
    unlock_date: '2026-09-13',
    lessons: [{
      id: 239,
      title: 'Model One-to-Many Relationships in Rails',
      lesson_type: 'exercise',
      required: false,
      available: true,
      unlock_date: '2026-09-13',
      completed: false,
      total_blocks: 1,
      completed_blocks: 0,
    }],
  }],
  continue_lesson: { id: 239, title: 'Model One-to-Many Relationships in Rails' },
  action_items: [],
  resources: [],
  office_hours: [],
}

const previewWeeklyPlan: WeeklyPlan = {
  enrolled: true,
  mode: 'library',
  cohort: { id: 4, name: 'CSG Alumni' },
  timezone: 'Pacific/Guam',
  library_summary: { module_count: 10, lesson_count: 5, recording_count: 0 },
  events: [],
  recording_catch_up: [],
}

describe('Dashboard alumni preview', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(() => {
    act(() => root.unmount())
    container.remove()
  })

  it('renders the alumni library card and an available lesson', () => {
    const html = renderToStaticMarkup(
      <MemoryRouter>
        <Dashboard previewData={previewData} previewWeeklyPlan={previewWeeklyPlan} disableStaffRedirect />
      </MemoryRouter>,
    )

    expect(html).toContain('CSG Alumni library')
    expect(html).toContain('Model One-to-Many Relationships in Rails')
    expect(html).not.toContain('fully caught up')
  })

  it('replaces the alumni library summary when preview props change', async () => {
    await act(async () => {
      root.render(
        <MemoryRouter>
          <Dashboard previewData={previewData} previewWeeklyPlan={previewWeeklyPlan} disableStaffRedirect />
        </MemoryRouter>,
      )
    })

    expect(container.textContent).toContain('5available lessons')

    const updatedPlan: WeeklyPlan = {
      ...previewWeeklyPlan,
      library_summary: { module_count: 10, lesson_count: 9, recording_count: 0 },
    }
    const updatedData: DashboardData = {
      ...previewData,
      user: { ...previewData.user, full_name: 'Another Alumni' },
    }

    await act(async () => {
      root.render(
        <MemoryRouter>
          <Dashboard previewData={updatedData} previewWeeklyPlan={updatedPlan} disableStaffRedirect />
        </MemoryRouter>,
      )
    })

    expect(container.textContent).toContain('9available lessons')
    expect(container.textContent).not.toContain('5available lessons')
  })

  it('refreshes a pending enrollment when Today becomes visible again', async () => {
    const unenrolled: DashboardData = { enrolled: false, user: previewData.user, catalog_enabled: true }
    const getDashboard = vi.spyOn(api, 'getDashboard')
      .mockResolvedValueOnce({
        data: { dashboard: { ...unenrolled, pending_purchases: [{ id: 20, cohort_id: 13, course_name: 'Python' }] } },
        error: null,
      })
      .mockResolvedValueOnce({ data: { dashboard: unenrolled }, error: null })
    const visibility = vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('hidden')
    try {
      await act(async () => root.render(<MemoryRouter><Dashboard /></MemoryRouter>))
      expect(container.textContent).toContain('Confirming your enrollment in Python')

      await act(async () => { document.dispatchEvent(new Event('visibilitychange')) })
      expect(getDashboard).toHaveBeenCalledTimes(1)
      visibility.mockReturnValue('visible')
      await act(async () => { document.dispatchEvent(new Event('visibilitychange')) })

      expect(getDashboard).toHaveBeenCalledTimes(2)
      expect(container.textContent).toContain('No course yet')
      const support = container.querySelector('a[aria-label="Email support"]')
      expect(support?.textContent).toBe('Email support')
      expect(support?.getAttribute('href')).toBe('mailto:configured-support@example.com')
      expect(support?.nextElementSibling?.textContent).toBe('configured-support@example.com')
      expect(container.textContent).not.toContain('Confirming your enrollment in Python')
    } finally {
      getDashboard.mockRestore()
      visibility.mockRestore()
    }
  })
})

describe('Dashboard empty and review states', () => {
  it('says the course is not open (never 100% or caught up) when nothing is assigned', () => {
    const html = renderToStaticMarkup(
      <MemoryRouter>
        <Dashboard previewData={{ ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard' }, overall_progress: { completed: 0, total: 0, percentage: 0 }, modules: [], continue_lesson: null }} previewWeeklyPlan={null} disableStaffRedirect />
      </MemoryRouter>,
    )

    expect(html).toContain('Your course isn’t open yet')
    expect(html).toContain('Message your instructor')
    expect(html).not.toContain('caught up')
    expect(html).not.toContain('100%')
    expect(html).not.toContain('0 of 0')
  })

  it.each([[undefined, 'usually within 2 days'], ['usually reviewed within 3 days', 'usually within 3 days']])('shows a natural review expectation without calling the learner caught up (%s)', (phrase, expected) => {
    const module = previewData.modules![0]
    const html = renderToStaticMarkup(
      <MemoryRouter>
        <Dashboard previewData={{ ...previewData, review_response_time: phrase, cohort: { ...previewData.cohort!, cohort_type: 'standard' }, modules: [{ ...module, lessons: [{ ...module.lessons[0], completed: true, review_status: 'awaiting_review' }] }] }} previewWeeklyPlan={null} disableStaffRedirect />
      </MemoryRouter>,
    )

    expect(html).toContain(`Your instructor will review one piece of work — ${expected}. Feedback will show up on the lesson and here.`)
    expect(html).not.toContain('caught up')
  })

  it('trusts the server next step, including none, once lessons carry learner_status (AS-10)', () => {
    const module = previewData.modules![0]
    const closedLesson = { ...module.lessons[0], required: true, learner_status: 'closed' as const, submission_window: { week_number: 1, submissions_close_at: '2026-10-01T00:00:00Z', submissions_closed: true, status: 'closed' as const } }
    const render = (lessons: typeof module.lessons, continueLesson: DashboardData['continue_lesson']) => renderToStaticMarkup(
      <MemoryRouter>
        <Dashboard previewData={{ ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard' }, modules: [{ ...module, lessons }], continue_lesson: continueLesson }} previewWeeklyPlan={null} disableStaffRedirect />
      </MemoryRouter>,
    )

    // The server says nothing is open to act on: no local guess at a closed lesson.
    expect(render([closedLesson], null)).not.toContain('Continue learning')
    // Older payloads without learner_status keep the local pick.
    expect(render([{ ...closedLesson, learner_status: undefined }], null)).toContain('Continue learning')
  })

  it('shows redo feedback as a plain-text excerpt', () => {
    const html = renderToStaticMarkup(
      <MemoryRouter>
        <Dashboard previewData={{ ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard' }, action_items: [{ type: 'redo', submission_id: 1, lesson_id: 239, lesson_title: 'E2', content_block_title: 'E2', feedback: 'Explain *why* with **one** sentence.\n\n```python\nprint(x)\n```' }] }} previewWeeklyPlan={null} disableStaffRedirect />
      </MemoryRouter>,
    )

    expect(html).toContain('Explain why with one sentence. print(x)')
    expect(html).not.toContain('*why*')
    expect(html).not.toContain('```')
  })
})

describe('Dashboard hierarchy', () => {
  const redo = { type: 'redo', submission_id: 1, lesson_id: 239, lesson_title: 'Lesson 2', content_block_title: 'E2 — repair two errors', feedback: 'Define the name first.' }
  const weekly: WeeklyPlan = {
    enrolled: true,
    cohort: { id: 2, name: 'Python Fundamentals Pilot' },
    week_number: 3,
    starts_on: '2026-10-19',
    ends_on: '2026-10-25',
    timezone: 'Pacific/Guam',
    summary: { required_count: 2, required_completed_count: 0, open_redo_count: 1, optional_count: 0 },
    required: [
      { id: 'l1', kind: 'lesson', lesson_id: 239, module_id: 1, title: 'E2 — repair two errors', module_title: 'Python Fundamentals', lesson_type: 'exercise', required: true, scheduled_for: '2026-10-19', carried_forward: true, state: 'open', review_status: 'redo_requested', submission_close_at: null, submissions_closed: false },
      { id: 'l2', kind: 'lesson', lesson_id: 240, module_id: 1, title: 'Lesson 7', module_title: 'Python Fundamentals', lesson_type: 'reading', required: true, scheduled_for: '2026-10-19', carried_forward: false, state: 'open', submission_close_at: null, submissions_closed: false },
    ],
    optional: [],
    redos: [{ id: 'r1', kind: 'redo', submission_id: 1, lesson_id: 239, title: 'E2 — repair two errors', lesson_title: 'Lesson 2', feedback: 'Define the name first.', state: 'open', submission_close_at: null }],
    events: [],
    upcoming_unlocks: [],
    recording_catch_up: [],
  }

  function render(data: DashboardData, plan: WeeklyPlan | null) {
    return renderToStaticMarkup(<MemoryRouter><Dashboard previewData={data} previewWeeklyPlan={plan} disableStaffRedirect /></MemoryRouter>)
  }

  const heroOf = (html: string) => html.slice(html.indexOf('data-region="next-action"'), html.indexOf('data-region="feedback"'))
  const feedbackOf = (html: string) => html.slice(html.indexOf('data-region="feedback"'), html.indexOf('this-week-title'))

  it('keeps the server next step in the hero and lists a redo as feedback to act on', () => {
    const html = render({ ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard', course_delivery: 'guided' } as DashboardData['cohort'], continue_lesson: { id: 239, title: 'Model One-to-Many Relationships in Rails' }, action_items: [redo] }, weekly)
    const hero = heroOf(html)
    expect(hero).toContain('Next up')
    expect(hero).toContain('href="/lessons/239"')
    expect(hero).not.toContain('Redo requested')
    const feedback = feedbackOf(html)
    expect(feedback).toContain('Feedback to act on')
    expect(feedback).toContain('Redo requested')
    expect(feedback).toContain('href="/lessons/239#redo"')
    expect(feedback).toContain('Read feedback and resubmit')
    // The plan does not repeat the redos Today already lists.
    expect(html).not.toContain('Redo first')
  })

  it.each(['manual_complete', 'prework_github_sync'])('does not promise resubmission for %s', (submission_type) => {
    const html = render({ ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard' }, action_items: [{ ...redo, submission_type }] }, weekly)
    const feedback = feedbackOf(html)
    expect(feedback).not.toContain('Read feedback and resubmit')
    expect(feedback).toContain('your instructor will re-check')
  })

  it('has exactly one primary action on the page (the hero) and no progress rings', () => {
    const html = render({ ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard' }, action_items: [redo] }, weekly)
    expect(html.match(/data-variant="primary"/g)?.length).toBe(1)
    expect(html).not.toContain('role="progressbar" aria-label="Overall"')
    expect(html.match(/role="progressbar"/g)?.length).toBe(2) // course + this week
  })

  it('keeps the weekly plan on a light surface with neutral open rows', () => {
    const html = render(previewData, weekly)
    const plan = html.slice(html.indexOf('this-week-title') - 200)
    expect(plan).not.toContain('bg-surface-inverse')
    expect(plan).not.toContain('surface-inverse')
    expect(plan).not.toMatch(/\b(text|bg|border)-(red|primary)-\d/)
    expect(plan).toContain('lucide-circle ')
  })

  it('shows a one-time week-complete moment when all required work is in', () => {
    window.localStorage.clear()
    const done: WeeklyPlan = {
      ...weekly,
      summary: { required_count: 2, required_completed_count: 2, open_redo_count: 0, optional_count: 0 },
      required: weekly.required!.map((item) => ({ ...item, state: 'completed', review_status: 'reviewed' })),
      redos: [],
    }
    const html = render(previewData, done)
    expect(html).toContain('Week 3</span> complete')
    expect(html).toContain('data-week-complete="animate"')
    expect(html).toContain('milestone-ring-animate')
  })
})

describe('Dashboard acquisition recovery', () => {
  it('shows owned pending purchases before the generic unenrolled state', () => {
    const html = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={{ enrolled: false, user: previewData.user, catalog_enabled: true, pending_purchases: [{ id: 20, cohort_id: 13, course_name: 'Python' }] }} disableStaffRedirect /></MemoryRouter>)
    expect(html).toContain('Confirming your enrollment in Python')
    expect(html).toContain('/courses?checkout=return&amp;purchase_id=20&amp;offering_id=13')
    expect(html).not.toContain('Not enrolled yet')
    expect(html).not.toContain('Contact your instructor')
  })
  it('offers the enabled catalog and school contact for a learner with no enrollment', () => {
    const html = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={{ enrolled: false, user: previewData.user, catalog_enabled: true, pending_purchases: [] }} disableStaffRedirect /></MemoryRouter>)
    expect(html).toContain('Browse courses')
    expect(html).toContain('Email support')
  })
})

it('keeps a closed-window redo available to read without offering resubmission', () => {
  const data: DashboardData = { ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard' }, action_items: [{ type: 'redo', submission_id: 1, lesson_id: 239, lesson_title: 'Review ownership', content_block_title: 'Two-user check', feedback: 'Recheck isolation', submissions_closed: true }] }
  const html = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={data} previewWeeklyPlan={previewWeeklyPlan} disableStaffRedirect /></MemoryRouter>)
  expect(html).toContain('Read feedback')
  expect(html).not.toContain('Read feedback and resubmit')
})


it('keeps paused work visible without a progress prompt', () => {
  const html = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={{ ...previewData, enrollment_status: 'paused', paused_since: '2026-11-14' }} disableStaffRedirect /></MemoryRouter>)
  expect(html).toContain('Your enrollment is paused since')
  expect(html).toContain('Your work is saved.')
  expect(html).toContain('Message staff')
  expect(html).not.toContain('Course progress')
})

it('gives a paused learner the server next step to read, without promising they can hand in work', () => {
  const data: DashboardData = { ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard' }, enrollment_status: 'paused', paused_since: '2026-11-14',
    action_items: [{ type: 'redo', submission_id: 1, lesson_id: 239, lesson_title: 'Saved redo', content_block_title: 'Saved redo', feedback: 'Check zero.' }] }
  const html = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={data} disableStaffRedirect /></MemoryRouter>)
  const hero = html.slice(html.indexOf('data-region="next-action"'), html.indexOf('data-region="feedback"'))
  expect(hero).toContain('Paused · read only')
  expect(hero).toContain('hand in work while paused')
  expect(hero).toContain('Next lesson to read: <span class="font-normal tabular-nums text-ink-muted">239<span aria-hidden="true"> ·</span> </span>Model One-to-Many Relationships in Rails')
  expect(hero).toContain('href="/lessons/239"')
  expect(html).toContain('Feedback to review')
  expect(html).not.toContain('Feedback to act on')
  expect(html).not.toMatch(/resubmit/i)
})

it('frames a fresh alumni library without course percentages or empty modules', () => {
  const html = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={previewData} disableStaffRedirect /></MemoryRouter>)
  expect(html).toContain('Start with <span class="font-normal tabular-nums text-ink-muted">239<span aria-hidden="true"> ·</span> </span>Model')
  expect(html).toContain('Recently added')
  expect(html).not.toContain('0%')
  expect(html).not.toContain('caught up')
})

it.each(['paused', 'alumni'])('keeps the first feedback item visible under the %s hero', (mode) => {
  const data: DashboardData = { ...previewData, enrollment_status: mode === 'paused' ? 'paused' : 'active', action_items: [
    { type: 'redo', submission_id: 100, lesson_id: 239, lesson_title: 'First saved feedback', content_block_title: 'First saved feedback', feedback: 'Explain your decision.' },
    { type: 'redo', submission_id: 101, lesson_id: 240, lesson_title: 'Second saved feedback', content_block_title: 'Second saved feedback', feedback: 'Check zero.' },
  ] }
  const html = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={data} previewWeeklyPlan={previewWeeklyPlan} disableStaffRedirect /></MemoryRouter>)
  expect(html).toContain('First saved feedback')
  expect(html).toContain('Second saved feedback')
})

it('uses the brand support address for paused learners without a support instructor', () => {
  const html = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={{ ...previewData, enrollment_status: 'paused', support_instructor_id: null }} disableStaffRedirect /></MemoryRouter>);
  expect(html).toContain('href="mailto:configured-support@example.com"');
  expect(html).not.toContain('mailto:codeschoolofguam@gmail.com');
});

it('keeps hero and additional redo links in preview with their feedback fragments', () => {
  const html = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={{ ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard' }, action_items: [
    { type: 'redo', submission_id: 1, lesson_id: 239, content_block_id: 42, lesson_title: 'First', content_block_title: 'First', feedback: 'Try again' },
    { type: 'redo', submission_id: 2, lesson_id: 240, lesson_title: 'Second', content_block_title: 'Second', feedback: 'Try again' },
  ] }} previewWeeklyPlan={null} disableStaffRedirect previewLessonPath={(id) => `/admin/cohorts/4/student-view/lessons/${id}?student_id=3`} /></MemoryRouter>)
  expect(html).toContain('/admin/cohorts/4/student-view/lessons/239?student_id=3#block-42')
  expect(html).toContain('/admin/cohorts/4/student-view/lessons/240?student_id=3#redo')
  expect(html).not.toContain('href="/lessons/')
})

it('hides disabled Today meeting and update cards even when the payload has data', () => {
  const data: DashboardData = { ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard', announcements: [{ id: 7, title: 'Hidden update', body: 'Synthetic', pinned: false, published_at: '2026-11-15' }] },
    private_meetings_enabled: true, capabilities: { live_support: false, can_submit: true, read_only: false, support_mode: 'none', access_expires_at: null, support_expires_at: null, support_instructor_id: null, features: { announcements: false, private_meetings: false } } };
  const html = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={data} previewWeeklyPlan={previewWeeklyPlan} disableStaffRedirect /></MemoryRouter>);
  expect(html).not.toContain('Hidden update');
  expect(html).not.toContain('Book your weekly');

  const pausedWithMeetings: DashboardData = { ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard' }, enrollment_status: 'paused', private_meetings_enabled: true,
    capabilities: { live_support: false, can_submit: false, read_only: true, support_mode: 'none', access_expires_at: null, support_expires_at: null, support_instructor_id: null, features: { private_meetings: true } } };
  const pausedHtml = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={pausedWithMeetings} previewWeeklyPlan={previewWeeklyPlan} disableStaffRedirect /></MemoryRouter>);
  expect(pausedHtml).not.toContain('Your meetings');

  const disabledWithUpcoming: DashboardData = { ...data, private_meetings_enabled: false, has_upcoming_private_meeting: true };
  const upcomingHtml = renderToStaticMarkup(<MemoryRouter><Dashboard previewData={disabledWithUpcoming} previewWeeklyPlan={previewWeeklyPlan} disableStaffRedirect /></MemoryRouter>);
  expect(upcomingHtml).toContain('Your meetings');
  expect(upcomingHtml).toContain('View, join, or cancel your scheduled one-to-one meeting.');
});

it('links each Today update and its cohort as records that keep the cohort and return to Today (L-1.5, L-1.9, L-2.9)', () => {
  const data: DashboardData = { ...previewData, cohort: { ...previewData.cohort!, cohort_type: 'standard', announcements: [{ id: 7, title: 'Lab moves', body: 'Room 3', pinned: false, published_at: '2026-11-15', cohort_id: 4, cohort_name: 'Cohort 3', author: { id: 2, full_name: 'QA Instructor', email: 'qa-instructor@example.invalid' } }] } }
  // The identity preview context makes links resolve for a learner viewer without a signed-in user.
  const html = renderToStaticMarkup(<MemoryRouter initialEntries={['/dashboard']}><PreviewNavigationContext.Provider value={(path) => path}><Dashboard previewData={data} previewWeeklyPlan={previewWeeklyPlan} disableStaffRedirect /></PreviewNavigationContext.Provider></MemoryRouter>)
  expect(html).toContain('href="/announcements/7?cohort_id=4&amp;return_to=%2Fdashboard"')
  expect(html).toContain('href="/announcements?cohort_id=4"')
  expect(html).toMatch(/<a[^>]*href="\/cohorts\/4"[^>]*>Cohort 3<\/a>/)
})

describe('Today and Learn share one course outline (C-2, S-9)', () => {
  const program: DashboardData = {
    ...previewData,
    cohort: { id: 3, name: 'Cohort 3', cohort_type: 'bootcamp', start_date: '2026-09-13', status: 'active' },
    overall_progress: { completed: 1, total: 4, percentage: 25, completed_lessons: 1, total_lessons: 3 },
    modules: [{ ...previewData.modules![0], name: 'JavaScript Foundations', lessons: [{ ...previewData.modules![0].lessons[0], required: true }] }],
  }
  const render = (v2: boolean) => renderToStaticMarkup(
    <MemoryRouter><StudentExperienceProvider v2={v2}><Dashboard previewData={program} disableStaffRedirect /></StudentExperienceProvider></MemoryRouter>,
  )

  it('links to Learn with the server lesson counts instead of repeating the course structure', () => {
    const html = render(true)
    expect(html).toContain('data-testid="today-course-link"')
    expect(html).toContain('href="/materials?cohort_id=3"')
    expect(html).toContain('1 of 3</span> lessons done')
    expect(html).not.toContain('href="/modules/')
  })

  it('keeps today’s module list when the new student experience is off', () => {
    const html = render(false)
    expect(html).not.toContain('today-course-link')
    expect(html).toContain('JavaScript Foundations')
    expect(html).toContain('href="/modules/1"')
  })
})
