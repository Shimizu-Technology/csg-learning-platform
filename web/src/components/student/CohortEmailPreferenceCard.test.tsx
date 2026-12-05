// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../lib/api'
import { CohortEmailPreferenceCard } from './CohortEmailPreferenceCard'

vi.mock('../../lib/api', () => ({
  api: { getCohortEmailPreference: vi.fn(), updateCohortEmailPreference: vi.fn() },
}))

let host: HTMLDivElement
let root: Root

beforeEach(() => {
  vi.resetAllMocks()
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})

afterEach(() => {
  act(() => root.unmount())
  host.remove()
})

it('saves only the displayed school and reads the server again on reentry', async () => {
  const inherited = { optional_cohort_email_enabled: null, effective_enabled: true, inherited_from_account: true, school_name: 'West School' }
  const off = { ...inherited, optional_cohort_email_enabled: false, effective_enabled: false, inherited_from_account: false }
  vi.mocked(api.getCohortEmailPreference)
    .mockResolvedValueOnce({ data: inherited, error: null })
    .mockResolvedValueOnce({ data: { ...off, optional_cohort_email_enabled: true, effective_enabled: true }, error: null })
  vi.mocked(api.updateCohortEmailPreference).mockResolvedValue({ data: off, error: null })

  const toggle = () => host.querySelector<HTMLButtonElement>('[role="switch"]')!
  await act(async () => root.render(<CohortEmailPreferenceCard schoolSlug="west" />))
  expect(toggle().getAttribute('aria-label')).toBe('Optional cohort emails from West School')
  expect(toggle().getAttribute('aria-checked')).toBe('true')
  expect(host.textContent).toContain('follows your account’s course reminder setting')
  await act(async () => toggle().click())
  expect(api.updateCohortEmailPreference).toHaveBeenCalledWith('west', false)
  expect(toggle().getAttribute('aria-checked')).toBe('false')
  expect(host.textContent).not.toContain('follows your account’s course reminder setting')

  await act(async () => root.render(null))
  await act(async () => root.render(<CohortEmailPreferenceCard schoolSlug="west" />))
  expect(api.getCohortEmailPreference).toHaveBeenCalledTimes(2)
  expect(toggle().getAttribute('aria-checked')).toBe('true')
})

it('refreshes on foreground return and discards a read superseded by a save', async () => {
  const off = { optional_cohort_email_enabled: false, effective_enabled: false, inherited_from_account: false, school_name: 'West School' }
  const on = { ...off, optional_cohort_email_enabled: true, effective_enabled: true }
  let finishRead!: (result: { data: typeof on; error: null }) => void
  const lateRead = new Promise<{ data: typeof on; error: null }>(resolve => { finishRead = resolve })
  vi.mocked(api.getCohortEmailPreference)
    .mockResolvedValueOnce({ data: off, error: null })
    .mockResolvedValueOnce({ data: on, error: null })
    .mockReturnValueOnce(lateRead)
  vi.mocked(api.updateCohortEmailPreference).mockResolvedValue({ data: off, error: null })
  const toggle = () => host.querySelector<HTMLButtonElement>('[role="switch"]')!

  await act(async () => root.render(<CohortEmailPreferenceCard schoolSlug="west" />))
  expect(toggle().getAttribute('aria-checked')).toBe('false')
  await act(async () => window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true })))
  expect(toggle().getAttribute('aria-checked')).toBe('true')
  await act(async () => window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true })))
  await act(async () => toggle().click())
  expect(vi.mocked(api.getCohortEmailPreference).mock.calls[2][1]?.aborted).toBe(true)
  await act(async () => finishRead({ data: on, error: null }))
  expect(toggle().getAttribute('aria-checked')).toBe('false')
})
