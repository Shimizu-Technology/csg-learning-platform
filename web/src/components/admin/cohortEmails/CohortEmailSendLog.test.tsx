// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { CohortEmailSendLog } from './CohortEmailSendLog'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const accepted: components['schemas']['CohortEmailHistoryDelivery'] = {
  scrubbed: false, state: 'accepted', recipient: { name: 'Jordan', email: 'jordan@example.test' },
  template_key: 'welcome', occurrence_key: 'schedule:welcome', variant_key: 'returning',
  scheduled_at: '2027-03-15T14:00:00Z', attempted_at: '2027-03-15T14:01:00Z', settled_at: '2027-03-15T14:02:00Z',
  accepted_at: '2027-03-15T14:02:00Z', provider_feedback: null, reason_label: 'The email provider accepted the message for delivery.',
}

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>
beforeEach(() => {
  host = document.createElement('div')
  root = createRoot(host)
})
afterEach(async () => {
  await act(async () => root.unmount())
  vi.restoreAllMocks()
})

function mount(emailEnabled: boolean) {
  return act(async () => root.render(<CohortEmailSendLog cohortId={7} emailEnabled={emailEnabled} />))
}

it('shows the empty history and read-only context', async () => {
  vi.spyOn(api, 'getCohortEmailHistory').mockResolvedValue({ data: { deliveries: [], next_cursor: null }, error: null })
  await mount(false)
  expect(host.textContent).toContain('No cohort email deliveries yet.')
  expect(host.textContent).toContain('Cohort email is off. History is read-only.')
  expect(host.querySelector('button')).toBeNull()
})

it('renders planned and actual times, pages in both directions and keeps anonymous entries coarse', async () => {
  const read = vi.spyOn(api, 'getCohortEmailHistory').mockImplementation(async (_id, page) => ({
    data: page?.cursor ? {
      deliveries: [{ ...accepted, state: 'skipped', reason_label: 'Not eligible for email', attempted_at: null, accepted_at: null }],
      next_cursor: null,
    } : { deliveries: [accepted, { scrubbed: true, state: 'uncertain' }], next_cursor: 'next-page' },
    error: null,
  }))
  await mount(true)
  const region = host.querySelector('[aria-label="Email deliveries"]')
  expect(region?.getAttribute('tabindex')).toBe('0')
  const rows = region?.querySelectorAll('tbody tr')
  expect(rows?.[0].textContent).toContain('jordan@example.test')
  expect(rows?.[0].textContent).toContain('schedule:welcome')
  expect(rows?.[0].textContent).toContain('Variant: returning')
  expect(rows?.[0].textContent).toContain('Accepted for delivery')
  expect(Array.from(rows?.[0].querySelectorAll('time') ?? [], (time) => time.dateTime))
    .toEqual([accepted.scheduled_at, accepted.attempted_at, accepted.accepted_at])
  expect(rows?.[1].textContent).toBe('Anonymous recipientAcceptance unconfirmed, retries stopped')

  const buttons = () => Array.from(host.querySelectorAll('button'))
  await act(async () => buttons().find((button) => button.textContent === 'Next')?.click())
  expect(read).toHaveBeenLastCalledWith(7, { cursor: 'next-page' })
  expect(host.textContent).toContain('Page 2')
  expect(host.textContent).toContain('Not eligible for email')
  expect(buttons().find((button) => button.textContent === 'Next')?.disabled).toBe(true)
  await act(async () => buttons().find((button) => button.textContent === 'Previous')?.click())
  expect(host.textContent).toContain('Page 1')
  expect(host.textContent).toContain('Accepted for delivery')
})

it('shows bounce and complaint alongside provider acceptance', async () => {
  vi.spyOn(api, 'getCohortEmailHistory').mockResolvedValue({
    data: { deliveries: [{ ...accepted, provider_feedback: 'bounced' }, { ...accepted, provider_feedback: 'complained' }], next_cursor: null },
    error: null,
  })
  await mount(true)
  const rows = Array.from(host.querySelectorAll('tbody tr'), (row) => row.textContent)
  expect(rows[0]).toContain('Accepted for deliveryBounced')
  expect(rows[1]).toContain('Accepted for deliveryComplaint reported')
})
