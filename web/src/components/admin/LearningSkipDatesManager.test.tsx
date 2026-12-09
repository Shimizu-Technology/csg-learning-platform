// @vitest-environment jsdom
import { act, type ReactElement } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { LearningSkipDatesManager } from './LearningSkipDatesManager'
import type {
  LearningSkipDatesApplyResponse,
  LearningSkipDatesIndexResponse,
  LearningSkipDatesPreviewResponse,
} from '../../types/api'

const apiMock = vi.hoisted(() => ({
  getLearningSkipDates: vi.fn(),
  previewLearningSkipDates: vi.fn(),
  applyLearningSkipDates: vi.fn(),
}))

vi.mock('../../lib/api', () => ({ api: apiMock }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: { role: 'admin', is_admin: true, is_staff: true } }) }))

let root: Root
let container: HTMLDivElement

const baseIndex: LearningSkipDatesIndexResponse = {
  feature_enabled: true,
  school_time_zone: 'America/Chicago',
  today: '2027-03-01',
  evaluated_at: '2027-03-01T12:00:00Z',
  skip_dates: [
    {
      id: 10,
      school_id: 2,
      cohort_id: null,
      scope: 'school',
      skip_on: '2027-03-15',
      label: 'Spring Holiday',
      created_by_id: 1,
      created_at: '2027-03-01T10:00:00Z',
    },
    {
      id: 11,
      school_id: 2,
      cohort_id: 5,
      scope: 'cohort',
      skip_on: '2027-03-18',
      label: 'Workshop Break',
      created_by_id: 1,
      created_at: '2027-03-01T10:00:00Z',
    },
  ],
  cohorts: [
    {
      cohort_id: 5,
      cohort_name: 'Spring 2027',
      course_delivery: 'program',
      cohort_start_date: '2027-03-15',
      cohort_end_date: '2027-04-30',
      eligible: true,
      ineligible_reason: null,
      modules: [
        {
          module_id: 100,
          module_name: 'Foundations',
          schedule_days: 'weekdays',
          nominal_start_date: '2027-03-15',
          effective_first_slot_date: '2027-03-16',
          effective_last_slot_date: '2027-03-17',
          slots: [
            {
              schedule_item_key: 'module:100:slot:0',
              release_day: 0,
              nominal_date: '2027-03-15',
              previous_effective_date: '2027-03-16',
              effective_date: '2027-03-16',
              changed: true,
              frozen: false,
              frozen_at: null,
            },
          ],
          lessons: [
            {
              schedule_item_key: 'lesson:200',
              lesson_id: 200,
              title: 'Intro',
              release_day: 0,
              nominal_date: '2027-03-15',
              previous_effective_date: '2027-03-16',
              effective_date: '2027-03-16',
              changed: true,
              frozen: false,
              frozen_at: null,
            },
          ],
          submission_windows: [
            {
              schedule_item_key: 'module:100:week:1:close',
              week_number: 1,
              nominal_close_at: '2027-03-16T22:00:00Z',
              previous_effective_close_at: '2027-03-17T22:00:00Z',
              effective_close_at: '2027-03-17T22:00:00Z',
              changed: true,
              frozen: false,
              frozen_at: null,
              shortened: false,
            },
          ],
        },
      ],
      conflicts: [],
      shortening_warnings: [],
      changed_items_count: 3,
      frozen_items_count: 0,
    },
    {
      cohort_id: 6,
      cohort_name: 'Self-Paced Track',
      course_delivery: 'self_paced',
      cohort_start_date: '2027-03-15',
      cohort_end_date: null,
      eligible: false,
      ineligible_reason: 'self_paced',
      modules: [],
      conflicts: [],
      shortening_warnings: [],
      changed_items_count: 0,
      frozen_items_count: 0,
    },
  ],
}

const basePreview: LearningSkipDatesPreviewResponse = {
  feature_enabled: true,
  school_time_zone: 'America/Chicago',
  evaluated_at: '2027-03-01T12:05:00Z',
  cutoff_date: '2027-03-01',
  fingerprint: 'fp-1',
  can_apply: true,
  requires_conflict_confirmation: false,
  requires_shortening_confirmation: false,
  requested_changes: {
    add: [{ skip_on: '2027-03-22', label: 'Founder Day', cohort_id: null, scope: 'school' }],
    remove: [],
  },
  resulting_skip_dates: baseIndex.skip_dates,
  summary: {
    affected_cohorts_count: 1,
    evaluated_cohorts_count: 2,
    changed_slots_count: 1,
    changed_lessons_count: 1,
    changed_windows_count: 1,
    frozen_items_count: 0,
    conflicts_count: 0,
    blocking_conflicts_count: 0,
    shortening_warnings_count: 0,
  },
  cohorts: baseIndex.cohorts,
  conflicts: [],
  shortening_warnings: [],
}

const baseApply: LearningSkipDatesApplyResponse = {
  applied_at: '2027-03-01T12:06:00Z',
  applied_adjustments_count: 3,
  feature_enabled: true,
  school_time_zone: 'America/Chicago',
  today: '2027-03-01',
  skip_dates: baseIndex.skip_dates,
  cohorts: baseIndex.cohorts,
  summary: basePreview.summary,
  conflicts: [],
  shortening_warnings: [],
}

beforeEach(() => {
  apiMock.getLearningSkipDates.mockResolvedValue({ data: baseIndex, error: null })
  apiMock.previewLearningSkipDates.mockResolvedValue({ data: basePreview, error: null })
  apiMock.applyLearningSkipDates.mockResolvedValue({ data: baseApply, error: null })
  container = document.createElement('div')
  document.body.append(container)
  root = createRoot(container)
})

afterEach(() => {
  act(() => root.unmount())
  container.remove()
  vi.clearAllMocks()
})

function setInputValue(input: HTMLInputElement, value: string) {
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
  input.dispatchEvent(new Event('input', { bubbles: true }))
  input.dispatchEvent(new Event('change', { bubbles: true }))
}

function renderWithRouter(element: ReactElement) {
  return act(async () => {
    root.render(<MemoryRouter>{element}</MemoryRouter>)
  })
}

it('shows read-only retained schedules when feature is disabled for the school', async () => {
  apiMock.getLearningSkipDates.mockResolvedValue({
    data: { ...baseIndex, feature_enabled: false },
    error: null,
  })
  await renderWithRouter(<LearningSkipDatesManager />)
  expect(container.textContent).toContain('Holidays and skip dates is turned off for this school.')
  expect(container.textContent).toContain('Spring 2027')
  expect(container.textContent).toContain('Self-paced — personal dates preserved')
  expect(container.querySelector('input[type=date]')).toBeNull()
})

it('stages, previews, and applies skip dates with the reviewed fingerprint', async () => {
  await renderWithRouter(<LearningSkipDatesManager />)

  const dateInput = container.querySelector<HTMLInputElement>('input[type=date]')!
  const labelInput = container.querySelector<HTMLInputElement>('input[type=text]')!
  await act(async () => {
    setInputValue(dateInput, '2027-03-22')
    setInputValue(labelInput, 'Founder Day')
  })

  const addButton = [...container.querySelectorAll('button')].find((b) => b.textContent?.includes('Add to batch'))!
  await act(async () => addButton.click())

  const previewButton = [...container.querySelectorAll('button')].find((b) =>
    b.textContent?.includes('Preview schedule impact'),
  )!
  await act(async () => previewButton.click())

  expect(apiMock.previewLearningSkipDates).toHaveBeenCalledWith({
    cohort_id: null,
    add: [{ skip_on: '2027-03-22', label: 'Founder Day', cohort_id: null }],
    remove_ids: [],
  })

  const applyButton = [...container.querySelectorAll('button')].find((b) =>
    b.textContent?.includes('Apply schedule changes'),
  )!
  await act(async () => applyButton.click())

  expect(apiMock.applyLearningSkipDates).toHaveBeenCalledWith({
    cohort_id: null,
    add: [{ skip_on: '2027-03-22', label: 'Founder Day', cohort_id: null }],
    remove_ids: [],
    fingerprint: 'fp-1',
    cutoff_date: '2027-03-01',
    confirm_conflicts: false,
    confirm_shortening: false,
  })
  expect(container.textContent).toContain('Skip dates applied. 1 teaching day and 1 weekly close moved in 1 cohort.')
  expect(container.textContent).not.toContain('schedule update')
})

it.each([undefined, { ...basePreview, fingerprint: 'server-preview' }])('clears a stale preview and confirmations on 409', async (errorPreview) => {
  const reviewedPreview = {
    ...basePreview,
    requires_conflict_confirmation: true,
    conflicts: [{ cohort_id: 5, cohort_name: 'Spring 2027', severity: 'warning', code: 'past_cohort_end', message: 'Review the cohort end.' }],
    summary: { ...basePreview.summary, conflicts_count: 1 },
  }
  apiMock.previewLearningSkipDates.mockResolvedValue({ data: reviewedPreview })
  apiMock.applyLearningSkipDates.mockResolvedValueOnce({
    data: null,
    error: 'Schedule data changed since preview.',
    errorCode: 'stale_preview',
    status: 409,
    errorPreview,
  })
  await renderWithRouter(<LearningSkipDatesManager />)

  const reviewBtn = [...container.querySelectorAll('button')].find((b) =>
    b.textContent?.includes('Review current schedule'),
  )!
  await act(async () => reviewBtn.click())
  await act(async () => container.querySelector<HTMLInputElement>('input[type=checkbox]')!.click())

  const applyBtn = [...container.querySelectorAll('button')].find((b) =>
    b.textContent?.includes('Apply schedule changes'),
  )!
  await act(async () => applyBtn.click())

  expect(container.textContent).toContain('Preview your batch again before applying.')
  expect(container.querySelector('[aria-label="Schedule impact preview"]')).toBeNull()
  await act(async () => reviewBtn.click())
  expect(container.querySelector<HTMLInputElement>('input[type=checkbox]')!.checked).toBe(false)
  expect(apiMock.applyLearningSkipDates).toHaveBeenCalledOnce()
})

function button(text: string) {
  return [...container.querySelectorAll('button')].find((item) => item.textContent?.includes(text))!
}

async function stageDate(date: string) {
  await act(async () => setInputValue(container.querySelector('input[type=date]')!, date))
  await act(async () => button('Add to batch').click())
}

it('ignores an old preview after changing the staged batch and starting another review', async () => {
  let resolveOld!: (result: { data: LearningSkipDatesPreviewResponse }) => void
  apiMock.previewLearningSkipDates.mockReturnValueOnce(new Promise((resolve) => { resolveOld = resolve }))
  await renderWithRouter(<LearningSkipDatesManager />)
  await act(async () => button('Review current schedule').click())
  await stageDate('2027-03-22')
  await act(async () => button('Preview schedule impact').click())
  await act(async () => resolveOld({ data: { ...basePreview, fingerprint: 'outdated' } }))
  await act(async () => button('Apply schedule changes').click())
  expect(apiMock.applyLearningSkipDates).toHaveBeenCalledWith(expect.objectContaining({ fingerprint: basePreview.fingerprint }))
})

it('keeps additions and removals staged during Apply for the next preview', async () => {
  let completeApply!: (result: { data: LearningSkipDatesApplyResponse }) => void
  apiMock.applyLearningSkipDates.mockReturnValueOnce(new Promise((resolve) => { completeApply = resolve }))
  await renderWithRouter(<LearningSkipDatesManager />)
  await stageDate('2027-03-22')
  await act(async () => button('Preview schedule impact').click())
  await act(async () => button('Apply schedule changes').click())
  await stageDate('2027-03-25')
  const removal = [...container.querySelectorAll('li')].find((row) => row.textContent?.includes('Spring Holiday'))!.querySelector('button')!
  await act(async () => removal.click())
  await act(async () => completeApply({ data: baseApply }))

  expect(container.querySelector('button[aria-label="Remove staged 2027-03-22"]')).toBeNull()
  expect(container.querySelector('button[aria-label="Remove staged 2027-03-25"]')).not.toBeNull()
  await act(async () => button('Preview schedule impact').click())
  expect(apiMock.previewLearningSkipDates).toHaveBeenLastCalledWith({
    cohort_id: null, add: [{ skip_on: '2027-03-25', label: null, cohort_id: null }], remove_ids: [10],
  })
})

it('links module and lesson titles to staff records with phone-sized targets', async () => {
  await renderWithRouter(<LearningSkipDatesManager />)
  for (const [type, path] of [['module', '/admin/modules/100'], ['lesson', '/admin/lessons/200']]) {
    const link = container.querySelector<HTMLAnchorElement>(`a[data-record-link="${type}"]`)!
    expect(link.pathname).toBe(path)
    expect(new URL(link.href).searchParams.get('cohort_id')).toBe('5')
    expect(link.classList.contains('min-h-11')).toBe(true)
    expect(link.classList.contains('min-w-11')).toBe(true)
  }
})

it('requires explicit confirmation checkboxes for conflict and shortening warnings', async () => {
  apiMock.previewLearningSkipDates.mockResolvedValueOnce({
    data: {
      ...basePreview,
      requires_conflict_confirmation: true,
      requires_shortening_confirmation: true,
      conflicts: [
        {
          code: 'beyond_cohort_end',
          severity: 'warning',
          cohort_id: 5,
          cohort_name: 'Spring 2027',
          module_id: 100,
          lesson_id: null,
          schedule_item_key: 'module:100:slot:0',
          date: '2027-05-01',
          conflicting_date: '2027-04-30',
          message: 'Moves past cohort end.',
        },
      ],
      shortening_warnings: [
        {
          cohort_id: 5,
          cohort_name: 'Spring 2027',
          module_id: 100,
          module_name: 'Foundations',
          week_number: 1,
          schedule_item_key: 'module:100:week:1:close',
          previous_close_at: '2027-03-17T22:00:00Z',
          proposed_close_at: '2027-03-16T22:00:00Z',
          affected_learners_count: 2,
          message: 'Shortens deadline.',
        },
      ],
    },
    error: null,
  })

  await renderWithRouter(<LearningSkipDatesManager />)
  const reviewBtn = [...container.querySelectorAll('button')].find((b) =>
    b.textContent?.includes('Review current schedule'),
  )!
  await act(async () => reviewBtn.click())

  const applyBtn = [...container.querySelectorAll('button')].find((b) =>
    b.textContent?.includes('Apply schedule changes'),
  ) as HTMLButtonElement
  expect(applyBtn.disabled).toBe(true)

  const checkboxes = [...container.querySelectorAll<HTMLInputElement>('input[type=checkbox]')]
  expect(checkboxes).toHaveLength(2)
  await act(async () => checkboxes[0].click())
  expect(applyBtn.disabled).toBe(true)
  await act(async () => checkboxes[1].click())
  expect(applyBtn.disabled).toBe(false)

  await act(async () => applyBtn.click())
  expect(apiMock.applyLearningSkipDates).toHaveBeenCalledWith(
    expect.objectContaining({ confirm_conflicts: true, confirm_shortening: true }),
  )
})

it('in cohort scope keeps inherited school holidays read-only while allowing cohort skip removal', async () => {
  await renderWithRouter(<LearningSkipDatesManager cohortId={5} />)
  const items = [...container.querySelectorAll('li')]
  expect(items).toHaveLength(2)
  // School holiday row has no Remove button; cohort skip row has a Remove button
  expect(items[0].querySelector('button')).toBeNull()
  expect(items[1].querySelector('button')?.textContent).toContain('Remove')
})

it('shows previous_effective_date as the starting value for slot rows in removal previews', async () => {
  apiMock.previewLearningSkipDates.mockResolvedValueOnce({
    data: {
      ...basePreview,
      requested_changes: {
        add: [],
        remove: [baseIndex.skip_dates[0]],
      },
      cohorts: [
        {
          ...baseIndex.cohorts[0],
          modules: [
            {
              ...baseIndex.cohorts[0].modules[0],
              slots: [
                {
                  schedule_item_key: 'module:100:slot:1',
                  release_day: 1,
                  nominal_date: '2027-03-16',
                  previous_effective_date: '2027-03-17',
                  effective_date: '2027-03-16',
                  changed: true,
                  frozen: false,
                  frozen_at: null,
                },
              ],
            },
          ],
        },
      ],
    },
    error: null,
  })

  await renderWithRouter(<LearningSkipDatesManager />)

  const removeButton = [...container.querySelectorAll('button')].find((b) => b.textContent?.includes('Remove'))!
  await act(async () => removeButton.click())

  const previewButton = [...container.querySelectorAll('button')].find((b) =>
    b.textContent?.includes('Preview schedule impact'),
  )!
  await act(async () => previewButton.click())

  expect(container.textContent).toContain('Wed, Mar 17, 2027→Tue, Mar 16, 2027')
  expect(container.textContent).not.toContain('Tue, Mar 16, 2027→Tue, Mar 16, 2027')
})

it('renders staged-date remove control as a 44px rounded-xl IconButton with a Lucide X icon', async () => {
  await renderWithRouter(<LearningSkipDatesManager />)

  const dateInput = container.querySelector<HTMLInputElement>('input[type=date]')!
  await act(async () => setInputValue(dateInput, '2027-03-22'))

  const addButton = [...container.querySelectorAll('button')].find((b) => b.textContent?.includes('Add to batch'))!
  await act(async () => addButton.click())

  const removeStagedBtn = container.querySelector<HTMLButtonElement>('button[aria-label="Remove staged 2027-03-22"]')
  expect(removeStagedBtn).not.toBeNull()
  expect(removeStagedBtn!.className).toContain('h-11')
  expect(removeStagedBtn!.className).toContain('w-11')
  expect(removeStagedBtn!.className).toContain('rounded-xl')
  expect(removeStagedBtn!.querySelector('svg')).not.toBeNull()
  expect(removeStagedBtn!.textContent?.trim()).toBe('')

  await act(async () => removeStagedBtn!.click())
  expect(container.querySelector('button[aria-label="Remove staged 2027-03-22"]')).toBeNull()
})

it('reports one set of counts in the same terms in the summary, the cohort card and after applying', async () => {
  const twoDays = {
    ...basePreview,
    summary: { ...basePreview.summary, changed_slots_count: 3, changed_lessons_count: 3, changed_windows_count: 0, frozen_items_count: 4 },
    cohorts: [{
      ...baseIndex.cohorts[0],
      changed_items_count: 6,
      frozen_items_count: 4,
      modules: [{
        ...baseIndex.cohorts[0].modules[0],
        slots: [0, 1, 2, 3].map((day) => ({
          ...baseIndex.cohorts[0].modules[0].slots[0], schedule_item_key: `module:100:slot:${day}`, release_day: day,
          changed: day > 0, frozen: day === 0,
        })),
        submission_windows: [],
      }],
    }],
  }
  apiMock.previewLearningSkipDates.mockResolvedValue({ data: twoDays, error: null })
  apiMock.applyLearningSkipDates.mockResolvedValue({ data: { ...baseApply, applied_adjustments_count: 16 }, error: null })
  await renderWithRouter(<LearningSkipDatesManager />)
  await stageDate('2027-03-22')
  await act(async () => button('Preview schedule impact').click())

  const preview = container.querySelector('[aria-label="Schedule impact preview"]')!
  expect(preview.textContent).toContain('1 cohort affected')
  expect(preview.textContent).toContain('3 teaching days move')
  expect(preview.textContent).toContain('0 weekly closes move')
  expect(preview.textContent).toContain('1 teaching day already open')
  expect(preview.textContent).not.toMatch(/projected shift|shifted slot|6 |frozen</)
  await act(async () => button('Apply schedule changes').click())
  expect(container.textContent).toContain('Skip dates applied. 3 teaching days and 0 weekly closes moved in 1 cohort.')
  expect(container.textContent).not.toMatch(/published 16|16 schedule/)
})

it('places Apply with the summary, before the per-cohort detail, and submits once on a double press', async () => {
  let completeApply!: (result: { data: LearningSkipDatesApplyResponse }) => void
  apiMock.applyLearningSkipDates.mockReturnValueOnce(new Promise((resolve) => { completeApply = resolve }))
  await renderWithRouter(<LearningSkipDatesManager />)
  await stageDate('2027-03-22')
  await act(async () => button('Preview schedule impact').click())

  const preview = container.querySelector('[aria-label="Schedule impact preview"]')!
  const apply = [...preview.querySelectorAll('button')].filter((item) => item.textContent?.includes('Apply schedule changes'))
  expect(apply).toHaveLength(1)
  const detail = [...preview.querySelectorAll('h4')].find((heading) => heading.textContent === 'Details by cohort')!
  expect(apply[0].compareDocumentPosition(detail) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()

  await act(async () => {
    apply[0].click()
    apply[0].click()
  })
  expect(apiMock.applyLearningSkipDates).toHaveBeenCalledOnce()
  await act(async () => completeApply({ data: baseApply }))
})

it('labels a published cohort card in teaching days and weekly closes', async () => {
  await renderWithRouter(<LearningSkipDatesManager />)
  expect(container.textContent).toContain('1 teaching day moved')
  expect(container.textContent).toContain('1 weekly close moved')
  expect(container.textContent).not.toContain('shifted item')
})
