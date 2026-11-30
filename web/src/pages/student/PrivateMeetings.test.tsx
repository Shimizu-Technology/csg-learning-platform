// @vitest-environment jsdom

import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const state = vi.hoisted(() => ({ getPrivateMeetings: vi.fn(), createDirectConversation: vi.fn(), confirm: vi.fn() }))

vi.mock('../../lib/api', () => ({ api: { getPrivateMeetings: state.getPrivateMeetings, createDirectConversation: state.createDirectConversation } }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ success: vi.fn(), error: vi.fn() }) }))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => state.confirm }))

import { PrivateMeetings } from './PrivateMeetings'
import { configureSchoolTime } from '../../lib/schoolTime'

const DAY = 24 * 60 * 60 * 1000

describe('learner meetings week order', () => {
  let container: HTMLDivElement
  let root: Root

  beforeEach(() => {
    vi.useFakeTimers({ toFake: ['Date'] })
    vi.setSystemTime(new Date('2026-10-20T03:00:00+10:00'))
    const start = '2026-10-10'
    const pastMeeting = Date.parse('2026-10-12T09:00:00+10:00')
    state.getPrivateMeetings.mockResolvedValue({
      data: {
        cohorts: [{
          id: 2, name: 'Python pilot', start_date: start, end_date: null, instructor_id: 3, instructor_name: 'Audit Admin', weeks: 3,
          reschedule_cutoff_hours: 24, max_student_changes: 1, bookable_week_numbers: [2, 3],
          slots: [{ id: 9, starts_at: new Date(Date.now() + 3 * DAY).toISOString(), ends_at: new Date(Date.now() + 3 * DAY + 3600000).toISOString(), available: true, instructor_id: 3, instructor_name: 'Audit Admin' }],
          bookings: [{ id: 1, cohort_id: 2, instructor_name: 'Audit Admin', starts_at: new Date(pastMeeting).toISOString(), ends_at: new Date(pastMeeting + 3600000).toISOString(), zoom_url: 'https://zoom.us/j/1', status: 'confirmed', week_number: 1, reschedule_count: 0 }],
        }],
      },
      error: null,
    })
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(() => {
    act(() => root.unmount())
    container.remove()
    vi.useRealTimers()
    configureSchoolTime({ time_zone: 'Pacific/Guam', time_zone_label: 'ChST' })
  })

  it('shows a 30-minute configuration and actual booking/slot durations, including confirmation', async () => {
    const response = await state.getPrivateMeetings()
    const cohort = response.data.cohorts[0]
    cohort.duration_minutes = 30
    cohort.slots[0].ends_at = new Date(Date.parse(cohort.slots[0].starts_at) + 1800000).toISOString()
    cohort.bookings[0].ends_at = new Date(Date.parse(cohort.bookings[0].starts_at) + 1800000).toISOString()
    state.getPrivateMeetings.mockResolvedValue(response)
    state.confirm.mockResolvedValue(false)
    await act(async () => root.render(<MemoryRouter><PrivateMeetings /></MemoryRouter>))
    expect(container.textContent).toContain('30-minute one-to-one meeting')
    expect(container.textContent).toContain('30 minutes with Audit Admin')
    expect(container.textContent).not.toContain('60-minute')
    const slot = Array.from(container.querySelectorAll('button')).find(button => button.textContent?.includes('ChST'))!
    await act(async () => slot.click())
    expect(state.confirm).toHaveBeenCalledWith(expect.objectContaining({ description: expect.stringContaining('30 minutes') }))
    expect(state.confirm.mock.calls.at(-1)![0].description).not.toContain('full hour')
  })

  it('opens and highlights the exact past booking from its notification', async () => {
    Element.prototype.scrollIntoView = vi.fn()
    await act(async () => root.render(<MemoryRouter initialEntries={['/meetings?cohort_id=2&booking_id=1&week=1']}><PrivateMeetings /></MemoryRouter>))
    await act(async () => { await new Promise(resolve => requestAnimationFrame(resolve)) })
    expect(container.querySelector<HTMLDetailsElement>('[data-testid="past-meeting-weeks"]')!.open).toBe(true)
    expect(container.querySelector('#meeting-2-1')!.className).toContain('ring-2')
  })

  it('shows the current week first and folds finished weeks away', async () => {
    await act(async () => root.render(<MemoryRouter><PrivateMeetings /></MemoryRouter>))
    const headings = Array.from(container.querySelectorAll('h3')).map((h) => h.textContent)
    expect(headings).toEqual(['Week 2', 'Week 3', 'Week 1'])
    const past = container.querySelector<HTMLDetailsElement>('[data-testid="past-meeting-weeks"]')!
    expect(past.open).toBe(false)
    expect(past.textContent).toContain('Week 1')
    expect(past.textContent).toContain('Completed')
    // A finished meeting offers no Join button.
    expect(past.textContent).not.toContain('Join on Zoom')
  })
  it('uses the linked cohort instructor for both page-level message actions', async () => {
    const response = await state.getPrivateMeetings()
    state.getPrivateMeetings.mockResolvedValue({ data: { cohorts: [{ ...response.data.cohorts[0], id: 1, instructor_id: 11 }, { ...response.data.cohorts[0], id: 2, instructor_id: 22 }] } })
    state.createDirectConversation.mockResolvedValue({ data: {} })
    await act(async () => root.render(<MemoryRouter initialEntries={['/meetings?cohort_id=2']}><PrivateMeetings /></MemoryRouter>))
    const actions = Array.from(container.querySelectorAll('button')).filter(button => button.textContent === 'Message your instructor')
    for (const button of [actions[0], actions.at(-1)!]) {
      await act(async () => button.click())
      expect(state.createDirectConversation).toHaveBeenLastCalledWith({ cohort_id: 2, user_ids: [22] })
    }
  })

  it('never offers another host when an instructor destination does not match the cohort host', async () => {
    await act(async () => root.render(<MemoryRouter initialEntries={['/meetings?cohort_id=2&instructor_id=99']}><PrivateMeetings /></MemoryRouter>))
    expect(container.textContent).toContain('This instructor does not offer meetings in this cohort')
    expect(container.textContent).not.toContain('Audit Admin')
    expect(container.querySelector('button')).toBeNull()
  })

  it('asks which instructor when an unscoped meeting page has multiple cohorts', async () => {
    const response = await state.getPrivateMeetings()
    state.getPrivateMeetings.mockResolvedValue({ data: { cohorts: [{ ...response.data.cohorts[0], id: 1, instructor_id: 11 }, { ...response.data.cohorts[0], id: 2, instructor_id: 22 }] } })
    state.createDirectConversation.mockClear()
    await act(async () => root.render(<MemoryRouter><PrivateMeetings /></MemoryRouter>))
    await act(async () => (container.querySelector('button')!).click())
    expect(container.querySelector('[aria-label="Choose your course instructor"]')).toBeTruthy()
    expect(state.createDirectConversation).not.toHaveBeenCalled()
  })

  it('uses each cohort timezone over school default for opposite Guam/Chicago combinations', async () => {
    // 1. Guam school + Chicago cohort (Oct 23 is CDT, Nov 12 is CST)
    configureSchoolTime({ time_zone: 'Pacific/Guam', time_zone_label: 'ChST' })
    const response = await state.getPrivateMeetings()
    const chicagoCohort = {
      ...response.data.cohorts[0],
      timezone: 'America/Chicago',
      slots: [{ id: 19, starts_at: '2026-10-23T15:00:00Z', ends_at: '2026-10-23T16:00:00Z', available: true, instructor_id: 3, instructor_name: 'Audit Admin' }],
      bookings: [],
    }
    state.getPrivateMeetings.mockResolvedValue({ data: { cohorts: [chicagoCohort] }, error: null })
    state.confirm.mockResolvedValue(false)
    await act(async () => root.render(<MemoryRouter><PrivateMeetings /></MemoryRouter>))
    expect(container.textContent).toContain('Central Time (CT)')
    expect(container.textContent).not.toContain('CT time (CT)')
    expect(container.textContent).toContain('10:00 AM class time (CT)')
    const slotButton = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.includes('10:00 AM class time (CT)'))!
    await act(async () => slotButton.click())
    expect(state.confirm).toHaveBeenCalledWith(expect.objectContaining({ description: expect.stringContaining('10:00 AM class time (CT)') }))

    // 2. Chicago school + Guam cohort
    configureSchoolTime({ time_zone: 'America/Chicago', time_zone_label: 'CST' })
    const guamCohort = {
      ...response.data.cohorts[0],
      timezone: 'Pacific/Guam',
      slots: [{ id: 20, starts_at: '2026-10-23T03:00:00Z', ends_at: '2026-10-23T04:00:00Z', available: true, instructor_id: 3, instructor_name: 'Audit Admin' }],
      bookings: [],
    }
    state.getPrivateMeetings.mockResolvedValue({ data: { cohorts: [guamCohort] }, error: null })
    await act(async () => root.unmount())
    root = createRoot(container)
    await act(async () => root.render(<MemoryRouter><PrivateMeetings /></MemoryRouter>))
    expect(container.textContent).toContain('Guam time (ChST)')
    expect(container.textContent).toContain('1:00 PM ChST')
  })

  it('shows a single useful empty state when no courses offer meetings or a scoped cohort is ineligible', async () => {
    state.getPrivateMeetings.mockResolvedValue({ data: { cohorts: [] }, error: null })
    await act(async () => root.render(<MemoryRouter initialEntries={['/meetings']}><PrivateMeetings /></MemoryRouter>))
    expect(container.textContent).toContain('No meetings available')
    expect(container.textContent).not.toContain('No meetings yet')
    expect(container.textContent).not.toContain('Need a different time?')
    expect(container.querySelector('a[href="/messages"]')).toBeTruthy()
    expect(container.querySelector('a[href="/dashboard"]')).toBeTruthy()

    await act(async () => root.unmount())
    root = createRoot(container)
    await act(async () => root.render(<MemoryRouter initialEntries={['/meetings?cohort_id=99']}><PrivateMeetings /></MemoryRouter>))
    expect(container.textContent).toContain("This cohort doesn't offer meetings")
    expect(container.textContent).not.toContain('No meetings yet')
    expect(container.textContent).not.toContain('Need a different time?')
    expect(container.querySelector('[role="alert"]')).toBeTruthy()

    // When another course offers meetings, offer a link to view them.
    const response = await state.getPrivateMeetings()
    state.getPrivateMeetings.mockResolvedValue({
      data: {
        cohorts: [{
          id: 2, name: 'Eligible Cohort', start_date: '2026-10-10', end_date: null, instructor_id: 3, instructor_name: 'Audit Admin', weeks: 1,
          reschedule_cutoff_hours: 1, max_student_changes: 1, bookable_week_numbers: [1], slots: [], bookings: [],
        }],
      },
      error: null,
    })
    void response
    await act(async () => root.unmount())
    root = createRoot(container)
    await act(async () => root.render(<MemoryRouter initialEntries={['/meetings?cohort_id=99']}><PrivateMeetings /></MemoryRouter>))
    expect(container.textContent).toContain("This cohort doesn't offer meetings")
    expect(container.querySelector('a[href="/meetings"]')?.textContent).toContain('View meetings for your other courses')
  })

  it('uses singular grammar for 1-hour cutoff and 1 weekly meeting', async () => {
    const response = await state.getPrivateMeetings()
    state.getPrivateMeetings.mockResolvedValue({
      data: {
        cohorts: [{ ...response.data.cohorts[0], weeks: 1, reschedule_cutoff_hours: 1 }],
      },
      error: null,
    })
    await act(async () => root.render(<MemoryRouter><PrivateMeetings /></MemoryRouter>))
    expect(container.textContent).toContain('1 weekly meeting')
    expect(container.textContent).not.toContain('1 weekly meetings')
    expect(container.textContent).toContain('Changes close 1 hour before a meeting.')
    expect(container.textContent).not.toContain('1 hours')
  })

  it('targets message_instructor_id when different from host, and shows plain guidance when no contact is messageable', async () => {
    const response = await state.getPrivateMeetings()
    state.createDirectConversation.mockClear()
    state.createDirectConversation.mockResolvedValue({ data: { direct_conversation: { id: 88 } } })
    state.getPrivateMeetings.mockResolvedValue({
      data: {
        cohorts: [{ ...response.data.cohorts[0], instructor_id: 3, instructor_name: 'Meeting Host', message_instructor_id: 44, message_instructor_name: 'Support Coach', slots: [], bookings: [] }],
      },
      error: null,
    })
    await act(async () => root.render(<MemoryRouter><PrivateMeetings /></MemoryRouter>))
    const helpBtn = Array.from(container.querySelectorAll('button')).find((b) => b.textContent === 'Message your instructor')!
    await act(async () => helpBtn.click())
    expect(state.createDirectConversation).toHaveBeenCalledWith({ cohort_id: 2, user_ids: [44] })

    // When neither host nor support instructor is messageable, render plain guidance with no Message button.
    state.createDirectConversation.mockClear()
    state.getPrivateMeetings.mockResolvedValue({
      data: {
        cohorts: [{ ...response.data.cohorts[0], instructor_id: 3, instructor_name: 'Meeting Host', message_instructor_id: null, message_instructor_name: null, slots: [], bookings: [] }],
      },
      error: null,
    })
    await act(async () => root.unmount())
    root = createRoot(container)
    await act(async () => root.render(<MemoryRouter><PrivateMeetings /></MemoryRouter>))
    expect(Array.from(container.querySelectorAll('button')).filter((b) => b.textContent?.includes('Message your instructor'))).toHaveLength(0)
    expect(container.textContent).toContain('for scheduling help.')
    expect(container.textContent).not.toContain('Message your instructor')
  })

  it('keeps existing bookings visible with join link and cancel button when booking_enabled is false, without reschedule or book-more weeks', async () => {
    const response = await state.getPrivateMeetings()
    const base = response.data.cohorts[0]
    state.getPrivateMeetings.mockResolvedValue({
      data: {
        cohorts: [{
          ...base,
          booking_enabled: false,
          weeks: 3,
          bookable_week_numbers: [],
          slots: [],
          bookings: [{
            id: 51,
            cohort_id: base.id,
            instructor_name: base.instructor_name,
            starts_at: '2026-10-22T00:00:00Z',
            ends_at: '2026-10-22T01:00:00Z',
            zoom_url: 'https://zoom.example.com/j/existing',
            status: 'confirmed',
            week_number: 2,
            reschedule_count: 0,
          }],
        }],
      },
      error: null,
    })
    await act(async () => root.render(<MemoryRouter><PrivateMeetings /></MemoryRouter>))
    expect(container.textContent).toContain('Week 2')
    expect(container.textContent).not.toContain('Week 1')
    expect(container.textContent).not.toContain('Week 3')
    expect(container.querySelector('a[href="https://zoom.example.com/j/existing"]')?.textContent).toContain('Join on Zoom')
    expect(Array.from(container.querySelectorAll('button')).some((b) => b.textContent === 'Cancel meeting')).toBe(true)
    expect(Array.from(container.querySelectorAll('button')).some((b) => b.textContent === 'Reschedule')).toBe(false)
    expect(container.textContent).toContain('New bookings are currently turned off for this course.')
  })

})
