// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { CohortEmailAttention } from './CohortEmailAttention'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

it('shows the in-progress count and requires review and duplicate-risk confirmation for an uncertain replacement', async () => {
  const item: components['schemas']['CohortEmailAttentionItem'] = {
    id: 9, reason_code: 'required_mail_uncertain', cutoff_at: null, resolved_at: null, resolution_code: null,
    delivery_id: 5, prior_state: 'uncertain', recipient_name: 'Sample Learner', template_name: 'Class access',
    requires_duplicate_ack: true, can_reapprove: false, can_record_replacement: true, outcome_version: 'prior-outcome',
  }
  const get = vi.spyOn(api, 'getCohortEmailAttention').mockResolvedValue({ data: { actionable: true, paused_at: null, items: [item] }, error: null })
  const pause = vi.spyOn(api, 'setCohortEmailPause').mockResolvedValue({
    data: { paused_at: '2027-03-15T09:00:00Z', in_flight_count: 2, current_queued_count: 3 }, error: null,
  })
  const resolved = { ...item, resolved_at: '2027-03-15T09:00:00Z', resolution_code: 'replaced_with_one_off' }
  const resolve = vi.spyOn(api, 'resolveCohortEmailAttention').mockImplementation(async () => {
    get.mockResolvedValue({ data: { actionable: true, paused_at: '2027-03-15T09:00:00Z', items: [resolved] }, error: null })
    return { data: resolved, error: null }
  })
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  const button = (label: string) => Array.from(host.querySelectorAll('button')).find((node) => node.textContent === label)!
  try {
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={0} />))
    await act(async () => button('Pause cohort email').click())
    expect(pause).toHaveBeenCalledWith(7, true)
    expect(host.textContent).toContain('2 sends had already started and can finish.')
    expect(button('Resume cohort email')).toBeDefined()

    await act(async () => button('Review replacement').click())
    expect(host.textContent).toContain('The provider may have accepted the email.')
    expect(button('Confirm resolution').disabled).toBe(true)
    await act(async () => host.querySelector<HTMLInputElement>('input[type=checkbox]')!.click())
    expect(button('Confirm resolution').disabled).toBe(true)
    await act(async () => host.querySelectorAll<HTMLInputElement>('input[type=radio]')[1].click())
    await act(async () => button('Confirm resolution').click())
    expect(resolve).toHaveBeenCalledExactlyOnceWith(7, 9, {
      resolution_code: 'replaced_with_one_off', outcome_version: 'prior-outcome',
      reconciled_prior_outcome: false, acknowledge_duplicate_risk: true,
    })
    expect(host.textContent).toContain('Replacement recorded')
  } finally {
    await act(async () => root.unmount())
    host.remove()
    vi.restoreAllMocks()
  }
})
