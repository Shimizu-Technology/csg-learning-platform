// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, expect, it, vi } from 'vitest'
import { ReviewResponseSettings } from './ReviewResponseSettings'
const api = vi.hoisted(() => ({ getFeatureSettings: vi.fn(), saveFeatureSettings: vi.fn() }))
vi.mock('../../lib/api', () => ({ api }))
let host: HTMLDivElement, root: ReturnType<typeof createRoot>
afterEach(() => { act(() => root.unmount()); host.remove(); vi.clearAllMocks() })
it.each([undefined, 13])('edits defaults or resets inheritance without writing other settings (%s)', async cohortId => {
  host = document.createElement('div'); document.body.append(host); root = createRoot(host)
  api.getFeatureSettings.mockResolvedValue({ data: { review_response_time: 'usually reviewed within 2 days', review_response_time_override: null, review_response_time_default: 'usually reviewed within 2 days' } }); api.saveFeatureSettings.mockResolvedValue({ data: {} })
  await act(async () => root.render(<ReviewResponseSettings cohortId={cohortId} />))
  const input = host.querySelector('input')!
  expect(input.value).toBe(cohortId ? '' : 'usually reviewed within 2 days')
  await act(async () => { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, 'usually reviewed within 4 days'); input.dispatchEvent(new Event('input', { bubbles: true })) })
  await act(async () => host.querySelector('button')!.click())
  expect(api.saveFeatureSettings).toHaveBeenCalledWith({ review_response_time: 'usually reviewed within 4 days' }, cohortId)
  if (cohortId) {
    await act(async () => { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, ''); input.dispatchEvent(new Event('input', { bubbles: true })) })
    await act(async () => host.querySelector('button')!.click())
    expect(api.saveFeatureSettings).toHaveBeenLastCalledWith({ review_response_time: null }, cohortId)
  }
})

it('stages response edits for the cohort save instead of exposing an independent save action', async () => {
  host = document.createElement('div'); document.body.append(host); root = createRoot(host)
  const draft = vi.fn()
  api.getFeatureSettings.mockResolvedValue({ data: { review_response_time_override: null, review_response_time_default: 'usually reviewed within 2 days' } })
  await act(async () => root.render(<ReviewResponseSettings cohortId={13} onDraftChange={draft} />))
  const field = host.querySelector('input')!
  await act(async () => { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(field, 'usually reviewed within 3 days'); field.dispatchEvent(new Event('input', { bubbles: true })) })
  expect(draft).toHaveBeenLastCalledWith({ review_response_time: 'usually reviewed within 3 days' })
  expect(host.querySelector('button')).toBeNull()
  expect(api.saveFeatureSettings).not.toHaveBeenCalled()
})

it('acknowledges an accepted save without overwriting a later edit', async () => {
  host = document.createElement('div'); document.body.append(host); root = createRoot(host)
  const draft = vi.fn()
  api.getFeatureSettings.mockResolvedValue({ data: { review_response_time_override: 'usually reviewed within 2 days' } })
  const render = (savedResponse?: { cohortId: number; changes: { review_response_time: string } }) => act(async () => root.render(<ReviewResponseSettings cohortId={13} onDraftChange={draft} savedResponse={savedResponse} />))
  await render()
  const field = host.querySelector('input')!
  const edit = async (value: string) => act(async () => { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(field, value); field.dispatchEvent(new Event('input', { bubbles: true })) })
  await edit('usually reviewed within 4 days')
  await render({ cohortId: 13, changes: { review_response_time: 'usually reviewed within 3 days' } })
  expect(field.value).toBe('usually reviewed within 4 days')
  expect(draft).toHaveBeenLastCalledWith({ review_response_time: 'usually reviewed within 4 days' })
  await edit('usually reviewed within 2 days')
  expect(draft).toHaveBeenLastCalledWith({ review_response_time: 'usually reviewed within 2 days' })
})

it('stages the promised review and its own reply time together', async () => {
  host = document.createElement('div'); document.body.append(host); root = createRoot(host)
  const draft = vi.fn()
  api.getFeatureSettings.mockResolvedValue({ data: { review_offer: null, review_response_time_default: 'within a week' } })
  await act(async () => root.render(<ReviewResponseSettings cohortId={13} onDraftChange={draft} />))
  const select = host.querySelector('select')!
  const choose = (value: string) => act(async () => {
    select.value = value
    select.dispatchEvent(new Event('change', { bubbles: true }))
  })
  await choose('check_card')
  expect(host.textContent).toContain('before enabling checkout')
  expect(host.textContent).not.toContain('within a week')
  const input = host.querySelector('input')!
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, 'within 3 Guam business days')
    input.dispatchEvent(new Event('input', { bubbles: true }))
  })
  expect(draft).toHaveBeenLastCalledWith({ review_offer: 'check_card', review_response_time: 'within 3 Guam business days' })
  await choose('none')
  expect(host.querySelector('input')).toBeNull()
  expect(draft).toHaveBeenLastCalledWith({ review_offer: 'none' })
})

it('shows a clear note when a review is promised but no work is marked yet, and names the block once marked', async () => {
  host = document.createElement('div'); document.body.append(host); root = createRoot(host)
  api.getFeatureSettings.mockResolvedValueOnce({
    data: { review_offer: 'project', review_response_time_override: 'within 5 Guam business days', course_review_work_marked: false, course_review_work_block: null },
  })
  await act(async () => root.render(<ReviewResponseSettings cohortId={13} />))
  expect(host.querySelector('[data-testid="missing-course-review-work"]')?.textContent)
    .toContain('No work is marked for review yet')

  api.getFeatureSettings.mockResolvedValueOnce({
    data: {
      review_offer: 'project',
      review_response_time_override: 'within 5 Guam business days',
      course_review_work_marked: true,
      course_review_work_block: { id: 8, title: 'Capstone project', lesson_id: 3, lesson_title: 'Capstone' },
    },
  })
  await act(async () => root.render(<MemoryRouter><ReviewResponseSettings cohortId={14} /></MemoryRouter>))
  expect(host.querySelector('[data-testid="missing-course-review-work"]')).toBeNull()
  expect(host.textContent).toContain('Capstone project')
  expect(host.textContent).toContain('Capstone')
})
