// @vitest-environment jsdom

import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { api } from '../../../lib/api'
import type { StudyHelperReadiness } from '../../../types/api'
import { readinessLabel, StudyHelperReadinessControl } from './StudyHelperReadiness'

describe('study helper readiness on the roster', () => {
  let container: HTMLDivElement
  let root: Root
  let onSaved: ReturnType<typeof vi.fn<() => Promise<boolean>>>

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
    onSaved = vi.fn(async () => true)
  })

  afterEach(() => {
    act(() => root.unmount())
    container.remove()
    vi.restoreAllMocks()
  })

  function render(readiness: StudyHelperReadiness | null) {
    act(() => root.render(
      <StudyHelperReadinessControl cohortId={4} userId={11} name="Kelvan Learner" readiness={readiness} onSaved={onSaved} />,
    ))
  }

  function button(label: string) {
    return [...container.querySelectorAll('button')].find((item) => item.textContent === label)!
  }

  function choose(label: string) {
    const input = [...container.querySelectorAll('label')].find((item) => item.textContent === label)!.querySelector('input')!
    act(() => input.click())
  }

  it('labels each state: Adult, 13–17 with the notification date, or Not set', () => {
    expect(readinessLabel(null)).toBe('Not set')
    expect(readinessLabel({ status: 'adult', family_notified_on: null })).toBe('Adult')
    expect(readinessLabel({ status: 'minor_family_notified', family_notified_on: '2026-12-01' })).toBe('13–17, family notified Dec 1, 2026')

    render({ status: 'minor_family_notified', family_notified_on: '2026-12-01' })
    expect(container.textContent).toContain('Study helper: 13–17, family notified Dec 1, 2026')
  })

  it('offers no under-13 value and collects no age, birth date or ID', () => {
    render(null)
    act(() => button('Set readiness').click())
    const options = [...container.querySelectorAll('input[type="radio"]')].map((input) => (input as HTMLInputElement).value)
    expect(options).toEqual(['adult', 'minor_family_notified', 'not_set'])
    const optionLabels = [...container.querySelectorAll('label')].map((label) => label.textContent)
    expect(optionLabels).toEqual(['Adult', '13–17, family notified', 'Not set'])
    expect([...container.querySelectorAll('input, select, textarea')].map((input) => input.getAttribute('type'))).toEqual(['radio', 'radio', 'radio'])

    choose('13–17, family notified')
    expect([...container.querySelectorAll('input, select, textarea')].map((input) => input.getAttribute('type'))).toEqual(['radio', 'radio', 'radio', 'date'])
    expect(container.textContent).toContain('Date the family was notified')
  })

  it('saves 13–17 with the notification date and refreshes the roster', async () => {
    const set = vi.spyOn(api, 'setStudyHelperReadiness').mockResolvedValue({
      data: { readiness: { user_id: 11, status: 'minor_family_notified', family_notified_on: '2026-12-01' } },
      error: null,
    })
    render(null)
    act(() => button('Set readiness').click())
    choose('13–17, family notified')

    await act(async () => button('Save').click())
    expect(set).not.toHaveBeenCalled()
    expect(container.querySelector('[role="alert"]')?.textContent).toBe('Enter the date the family was notified.')

    const date = container.querySelector('input[type="date"]') as HTMLInputElement
    act(() => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(date, '2026-12-01')
      date.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => button('Save').click())

    expect(set).toHaveBeenCalledWith(11, { status: 'minor_family_notified', family_notified_on: '2026-12-01', cohort_id: 4 })
    expect(onSaved).toHaveBeenCalledTimes(1)
    expect(container.querySelector('fieldset')).toBeNull()
  })

  it('drops a stale validation error as soon as the date or the choice changes', async () => {
    render(null)
    act(() => button('Set readiness').click())
    choose('13–17, family notified')
    await act(async () => button('Save').click())
    expect(container.querySelector('[role="alert"]')?.textContent).toBe('Enter the date the family was notified.')

    const date = container.querySelector('input[type="date"]') as HTMLInputElement
    act(() => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(date, '2026-12-01')
      date.dispatchEvent(new Event('input', { bubbles: true }))
    })
    expect(container.querySelector('[role="alert"]')).toBeNull()

    // A refusal from the server goes the same way when the choice changes.
    vi.spyOn(api, 'clearStudyHelperReadiness').mockResolvedValue({ data: null, error: 'Not allowed', status: 403 })
    choose('Not set')
    await act(async () => button('Save').click())
    expect(container.querySelector('[role="alert"]')?.textContent).toBe('Not allowed')
    choose('Adult')
    expect(container.querySelector('[role="alert"]')).toBeNull()
  })

  it('clears readiness with Not set and shows a refusal from the server', async () => {
    const clear = vi.spyOn(api, 'clearStudyHelperReadiness')
      .mockResolvedValueOnce({ data: null, error: 'You are not assigned to teach a cohort for this learner', status: 403 })
      .mockResolvedValueOnce({ data: { readiness: null }, error: null })
    render({ status: 'adult', family_notified_on: null })
    act(() => button('Change').click())
    choose('Not set')

    await act(async () => button('Save').click())
    expect(container.querySelector('[role="alert"]')?.textContent).toBe('You are not assigned to teach a cohort for this learner')
    expect(onSaved).not.toHaveBeenCalled()

    await act(async () => button('Save').click())
    expect(clear).toHaveBeenLastCalledWith(11, { cohort_id: 4 })
    expect(onSaved).toHaveBeenCalledTimes(1)
  })
})
