// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api, type FeatureSettingsData } from '../../../lib/api'
import { CohortDictationSetting } from './CohortDictationSetting'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const cohort = { id: 42, name: 'Web development' }

function settings(schoolEnabled: boolean, cohortEnabled: boolean): FeatureSettingsData {
  return {
    cohort,
    defaults: { voice_dictation: schoolEnabled },
    features: { voice_dictation: cohortEnabled },
    overrides: {},
    public_catalog_mode: 'automatic',
  }
}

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
  vi.restoreAllMocks()
})

it('hides the class setting when dictation is off for the school', async () => {
  const load = vi.spyOn(api, 'getFeatureSettings').mockResolvedValue({ data: settings(false, false), error: null })

  await act(async () => root.render(<CohortDictationSetting cohortId={cohort.id} />))

  expect(load).toHaveBeenCalledWith(cohort.id)
  expect(container.querySelector('select')).toBeNull()
})

it('shows a load failure and retries the same class', async () => {
  const load = vi.spyOn(api, 'getFeatureSettings')
    .mockResolvedValueOnce({ data: null, error: 'Network error' })
    .mockResolvedValueOnce({ data: settings(true, true), error: null })
  await act(async () => root.render(<CohortDictationSetting cohortId={cohort.id} />))

  expect(container.querySelector('[role="alert"]')?.textContent).toContain('Could not load voice dictation')
  const retry = container.querySelector('button')!
  expect(retry.textContent).toBe('Retry')
  await act(async () => retry.click())

  expect(load.mock.calls).toEqual([[cohort.id], [cohort.id]])
  expect(container.querySelector('[role="alert"]')).toBeNull()
  expect(container.querySelector('select')?.value).toBe('on')
})

it('shows the class value and saves a change for that class', async () => {
  vi.spyOn(api, 'getFeatureSettings').mockResolvedValue({ data: settings(true, false), error: null })
  const save = vi.spyOn(api, 'saveFeatureSettings').mockResolvedValue({ data: settings(true, true), error: null })
  await act(async () => root.render(<CohortDictationSetting cohortId={cohort.id} />))

  const select = container.querySelector('select')!
  expect(select.value).toBe('off')
  await act(async () => {
    select.value = 'on'
    select.dispatchEvent(new Event('change', { bubbles: true }))
  })

  expect(save).toHaveBeenCalledWith({ features: { voice_dictation: true } }, cohort.id)
  expect(select.value).toBe('on')
  expect(container.querySelector('[role="status"]')?.textContent).toBe('Voice dictation setting saved.')
})
