// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { expect, it, vi } from 'vitest'
import { api } from '../../lib/api'
import { QuietWindowWarning } from './QuietWindowWarning'

vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => ({ schoolSlug: 'actualize' }) }))
vi.mock('../../lib/api', () => ({ api: { getCohortQuietWindow: vi.fn() } }))

it('offers a retry after a failed check and leaves the enclosing form available', async () => {
  vi.useFakeTimers()
  const host = document.createElement('div')
  const root = createRoot(host)
  const save = vi.fn((event) => event.preventDefault())
  const check = vi.mocked(api.getCohortQuietWindow)
  check.mockResolvedValueOnce({ data: null, error: 'Unavailable' })
  check.mockResolvedValueOnce({ data: { warning: true, quiet_window: null, time_zone: 'America/Chicago' }, error: null })
  try {
    await act(async () => root.render(
      <form onSubmit={save}>
        <QuietWindowWarning cohortId={11} at="2027-03-12T18:00:00Z">This deadline falls within the quiet window.</QuietWindowWarning>
        <button type="submit">Save</button>
      </form>,
    ))
    await act(async () => vi.advanceTimersByTimeAsync(200))
    expect(host.querySelector('[role="status"]')?.textContent).toBe('Could not check the quiet window')
    const retry = host.querySelector<HTMLButtonElement>('button[type="button"]')!
    expect(retry.textContent).toBe('Retry')
    expect(host.querySelector<HTMLButtonElement>('button[type="submit"]')?.disabled).toBe(false)
    await act(async () => retry.click())
    expect(save).not.toHaveBeenCalled()
    await act(async () => vi.advanceTimersByTimeAsync(200))
    expect(check).toHaveBeenCalledTimes(2)
    expect(host.querySelector('[role="status"]')?.textContent).toBe('This deadline falls within the quiet window.')
  } finally {
    await act(async () => root.unmount())
    vi.useRealTimers()
  }
})
