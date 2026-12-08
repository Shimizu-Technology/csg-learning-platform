// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { CohortDetail, CohortHome } from '../../../types/api'
import { Communication } from './Communication'

vi.mock('../../../components/admin/ReleaseCommunicationsPanel', () => ({
  ReleaseCommunicationsPanel: () => null,
}))

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true
it.each(['loading', 'unavailable', 'empty'] as const)(
  'distinguishes %s updates and offers retry on failure',
  async (state) => {
    const host = document.createElement('div')
    document.body.append(host)
    const root = createRoot(host),
      retry = vi.fn()
    const home = state === 'empty' ? ({ recent_announcements: [] } as unknown as CohortHome) : null
    try {
      await act(async () =>
        root.render(
          <MemoryRouter>
            <Communication
              cohort={{ id: 1 } as CohortDetail}
              home={home}
              messages={false}
              announcements
              cohortEmailEnabled={false}
              canConfigureEmail={false}
              loading={state === 'loading'}
              error={state === 'unavailable' ? 'Updates unavailable' : null}
              onRetry={retry}
            />
          </MemoryRouter>,
        ),
      )
      if (state === 'loading') {
        expect(host.textContent).toContain('Loading cohort updates')
        expect(host.textContent).not.toContain('No updates for this cohort yet.')
      } else if (state === 'unavailable') {
        expect(host.querySelector('[role="alert"]')?.textContent).toContain('Updates unavailable')
        expect(host.textContent).not.toContain('No updates for this cohort yet.')
        await act(async () => host.querySelector('button')!.click())
        expect(retry).toHaveBeenCalledOnce()
      } else {
        expect(host.textContent).toContain('No updates for this cohort yet.')
        expect(host.querySelector('[role="alert"]')).toBeNull()
      }
    } finally {
      await act(async () => root.unmount())
      host.remove()
    }
  },
)

it('shows and loads email setup only when cohort email is enabled for the school', async () => {
  const errors = vi.spyOn(console, 'error')
  const getDraft = vi.spyOn(api, 'getCohortEmailConfiguration').mockResolvedValue({ data: null, error: 'Draft unavailable' })
  const getTimeline = vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: null, error: 'Timeline unavailable' })
  const getOneOffs = vi.spyOn(api, 'getCohortEmailOneOffs').mockResolvedValue({ data: null, error: 'Composer unavailable' })
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  const render = (enabled: boolean, admin = true) => act(async () => root.render(
    <MemoryRouter initialEntries={['/admin/cohorts/17?tab=communication#email-timeline']}>
      <Communication
        cohort={{ id: 17 } as CohortDetail}
        home={null}
        messages={false}
        announcements={false}
        cohortEmailEnabled={enabled}
        canConfigureEmail={admin}
        loading={false}
        error={null}
        onRetry={vi.fn()}
      />
    </MemoryRouter>,
  ))

  try {
    await render(false)
    expect(host.textContent).not.toContain('Cohort email setup')
    expect(getDraft).not.toHaveBeenCalled()
    expect(getTimeline).not.toHaveBeenCalled()
    expect(getOneOffs).not.toHaveBeenCalled()

    // Instructors keep in-app Updates and never see the one-off composer.
    await render(true, false)
    expect(host.textContent).not.toContain('Email this cohort')
    expect(getOneOffs).not.toHaveBeenCalled()

    await render(true)
    expect(host.textContent).toContain('Cohort email setup')
    expect(document.activeElement?.id).toBe('email-timeline')
    expect(getDraft).toHaveBeenCalledExactlyOnceWith(17, expect.any(AbortSignal))
    expect(getTimeline).toHaveBeenCalledExactlyOnceWith(17, expect.any(AbortSignal))
    expect(getOneOffs).toHaveBeenCalledExactlyOnceWith(17, expect.any(AbortSignal))
    expect(host.textContent).toContain('Email this cohort')
    expect(errors).not.toHaveBeenCalledWith(expect.stringContaining('same key'), expect.anything())
  } finally {
    await act(async () => root.unmount())
    host.remove()
    errors.mockRestore()
    getDraft.mockRestore()
    getTimeline.mockRestore()
    getOneOffs.mockRestore()
  }
})
