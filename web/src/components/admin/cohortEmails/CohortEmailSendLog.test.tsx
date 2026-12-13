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
  template_key: 'welcome', occurrence_key: 'schedule:welcome', email_name: 'Welcome to class', source_kind: 'fixed_schedule',
  variant_key: 'returning', variant_label: 'Already started',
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
  expect(rows?.[0].textContent).toContain('Welcome to class')
  expect(rows?.[0].textContent).toContain('Variant: Already started')
  expect(rows?.[0].textContent).not.toContain('schedule:welcome')
  expect(rows?.[0].textContent).not.toContain('returning')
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

it('names manual sends and variants without internal keys', async () => {
  vi.spyOn(api, 'getCohortEmailHistory').mockResolvedValue({
    data: { deliveries: [
      { ...accepted, template_key: '029418de-bf74-4576-9d1a-1f0c6b7e2a11', occurrence_key: 'manual:4557ead4-0000-4000-8000-000000000000',
        email_name: 'Progress check-in now', source_kind: 'manual', variant_key: 'great_start', variant_label: 'Already started' },
      { ...accepted, template_key: 'blockers_follow_up', email_name: null, variant_key: '7b0c-unknown', variant_label: null },
    ], next_cursor: null },
    error: null,
  })
  await mount(true)
  const rows = Array.from(host.querySelectorAll('tbody tr'), (row) => row.textContent ?? '')
  expect(rows[0]).toContain('Sent by staff · Progress check-in now')
  expect(rows[0]).toContain('Variant: Already started')
  expect(rows[0]).not.toMatch(/029418de|manual:|great_start/)
  expect(rows[1]).toContain('Blockers follow up')
  expect(rows[1]).toContain('Variant: Message variant')
  expect(rows[1]).not.toContain('7b0c-unknown')
  expect(host.textContent).toContain('Email and variant')
})

it('renders stacked mobile cards with all five fields, breakable long emails, mixed states, and coarse scrubbed cards', async () => {
  const longEmail = 'alexandra.montgomery-villanueva+orientation2027@engineering-fellowship.pacific-academy.example.test'
  const longSegmentEmail = 'superlongunbrokenlocalpartsegmentwithoutdotsorhyphens1234567890@example.test'
  vi.spyOn(api, 'getCohortEmailHistory').mockResolvedValue({
    data: {
      deliveries: [
        { ...accepted, recipient: { name: 'Alexandra Montgomery-Villanueva', email: longEmail } },
        {
          ...accepted,
          state: 'failed',
          recipient: { name: '', email: longSegmentEmail },
          source_kind: 'manual',
          email_name: 'Pre-course setup checklist',
          variant_key: null,
          variant_label: null,
          accepted_at: null,
          provider_feedback: 'bounced',
        },
        { scrubbed: true, state: 'uncertain' },
      ],
      next_cursor: null,
    },
    error: null,
  })
  await mount(true)

  const region = host.querySelector('[aria-label="Email deliveries"]')
  expect(region?.getAttribute('tabindex')).toBe('0')
  expect(host.textContent).not.toContain('Scroll across to see all delivery details.')

  const cards = Array.from(region?.querySelectorAll('ul > li') ?? [])
  expect(cards).toHaveLength(3)

  const firstLabels = Array.from(cards[0].querySelectorAll('dt'), (dt) => dt.textContent)
  expect(firstLabels).toEqual(['Recipient', 'Email and variant', 'Planned', 'Actual times', 'Outcome'])
  expect(cards[0].textContent).toContain(longEmail)
  expect(cards[0].querySelectorAll('wbr').length).toBeGreaterThanOrEqual(5)
  expect(Array.from(cards[0].querySelectorAll('time'), (time) => time.dateTime))
    .toEqual([accepted.scheduled_at, accepted.attempted_at, accepted.accepted_at])

  expect(cards[1].textContent).toContain(longSegmentEmail)
  expect(cards[1].textContent).toContain('Sent by staff · Pre-course setup checklist')
  expect(cards[1].textContent).toContain('Failed')
  expect(cards[1].textContent).toContain('Bounced')

  const scrubbedLabels = Array.from(cards[2].querySelectorAll('dt'), (dt) => dt.textContent)
  expect(scrubbedLabels).toEqual(['Recipient', 'Outcome'])
  expect(cards[2].textContent).toContain('Anonymous recipient')
  expect(cards[2].textContent).toContain('Acceptance unconfirmed, retries stopped')
})

it('shows the section error state when history fails to load', async () => {
  vi.spyOn(api, 'getCohortEmailHistory').mockResolvedValue({ data: null, error: 'Could not load cohort email history.' })
  await mount(true)
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('Could not load cohort email history.')
})

it('uses the one-off label only when there is no saved email name', async () => {
  const oneOff = { ...accepted, source_kind: 'manual' as const, template_key: '_ad_hoc' }
  vi.spyOn(api, 'getCohortEmailHistory').mockResolvedValue({
    data: { deliveries: [{ ...oneOff, email_name: null }, { ...oneOff, email_name: 'Room change' }], next_cursor: null },
    error: null,
  })
  await mount(true)
  for (const selector of ['tbody tr', '[aria-label="Email deliveries"] ul > li']) {
    const [unnamed, named] = host.querySelectorAll(selector)
    expect(unnamed.textContent).toContain('One-off email')
    expect(named.textContent).toContain('Room change')
    expect(named.textContent).not.toContain('One-off email')
  }
})

it('labels Update emails from announcement rows even when email_name is stored', async () => {
  const updateMail = {
    ...accepted,
    source_kind: 'announcement' as const,
    template_key: '_ad_hoc',
    occurrence_key: 'announcement:42',
    variant_key: null,
    variant_label: null,
  }
  vi.spyOn(api, 'getCohortEmailHistory').mockResolvedValue({
    data: { deliveries: [{ ...updateMail, email_name: 'Room change' }, { ...updateMail, email_name: null }], next_cursor: null },
    error: null,
  })
  await mount(true)
  for (const selector of ['tbody tr', '[aria-label="Email deliveries"] ul > li']) {
    const [named, unnamed] = host.querySelectorAll(selector)
    expect(named.textContent).toContain('Update email · Room change')
    expect(named.textContent).not.toContain('announcement:42')
    expect(named.textContent).not.toContain('Sent by staff')
    expect(unnamed.textContent).toContain('Update email')
    expect(unnamed.textContent).not.toContain('Update email ·')
  }
})
