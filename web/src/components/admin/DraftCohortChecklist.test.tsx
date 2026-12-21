// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../lib/api'
import type { CohortDetail } from '../../types/api'
import { DraftCohortChecklist } from './DraftCohortChecklist'
import type { SetupChecklist } from './useCohortSetupChecklist'

const base: SetupChecklist = {
  dates: [],
  curriculum: { ready: true, missing: [] },
  staff_confirmed: true,
  chat_issues: [],
  sessions: {},
  meetings: null,
  invitations: { invited: 0, accepted: 0, total: 0, pending: 0, expired: 0, not_invited: 0 },
}
const ready: NonNullable<SetupChecklist['email']> = {
  configured: true, signers_ready: true, sender_ready: true, reply_to_configured: true,
  schedule: 'approved', review_blocked: false, required_timing_issues: 0, open_delivery_issues: 0, personal_rules: [],
}

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>
beforeEach(() => {
  Object.assign(globalThis, { IS_REACT_ACT_ENVIRONMENT: true })
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
  vi.restoreAllMocks()
})

async function render(email?: SetupChecklist['email'], isAdmin = true, extra: Partial<CohortDetail> = {}) {
  const cohort = { id: 17, course_delivery: 'self_paced', ...extra } as CohortDetail
  vi.spyOn(api, 'getCohortSetupChecklist').mockResolvedValue({ data: { ...base, email }, error: null })
  await act(async () => root.render(
    <MemoryRouter>
      <DraftCohortChecklist cohort={cohort} isAdmin={isAdmin} fallback={null} />
    </MemoryRouter>,
  ))
}

function row(label: string) {
  return Array.from(host.querySelectorAll('li')).find(li => li.querySelector('h3')?.textContent === label)
}

it('keeps the existing checklist when the response has no email setup', async () => {
  await render()
  expect(Array.from(host.querySelectorAll('h3'), h => h.textContent)).toEqual([
    'Cohort dates', 'Curriculum and module assignments', 'Teaching team', 'Class chat', 'Student invitations',
  ])
  expect(host.textContent).toContain('4 of 5 ready')
})

it('shows text statuses and links for email configuration, signers, sender and reapproval', async () => {
  await render({
    ...ready, signers_ready: false, schedule: 'needs_reapproval', review_blocked: true,
    required_timing_issues: 1, open_delivery_issues: 2,
  })
  expect(row('Cohort email setup')?.textContent).toContain('Configured')
  expect(row('Cohort email setup')?.querySelector('a')?.hash).toBe('#cohort-email-setup')
  expect(row('Email signers')?.textContent).toContain('Needs setup')
  expect(row('Email signers')?.querySelector('a')?.textContent).toBe('Manage signers')
  expect(row('School email sender')?.querySelector('a')?.getAttribute('href')).toBe('/admin/settings?tab=sending')
  expect(row('Email schedule review')?.textContent).toContain('Needs reapproval')
  expect(row('Email schedule review')?.querySelector('a')?.getAttribute('href')).toBe('/admin/cohorts/17?tab=communication#email-timeline')
  expect(row('Required email delivery')?.textContent).toContain('Needs attention')
  expect(row('Required email delivery')?.textContent).toContain('1 required email has no eligible send time')
  expect(row('Required email delivery')?.textContent).toContain('2 open delivery issues')
})

it.each([
  [0, 2, 'Review email timeline'],
  [1, 0, 'Check email timing'],
])('labels the delivery action for %i timing issues and %i delivery issues', async (timing, delivery, label) => {
  await render({ ...ready, required_timing_issues: timing, open_delivery_issues: delivery })
  const action = row('Required email delivery')?.querySelector('a')
  expect(action?.textContent).toBe(label)
  expect(action?.hash).toBe('#email-timeline')
})

it('shows the approved personal rules and read-only timeline to an assigned instructor', async () => {
  await render({
    ...ready, open_delivery_issues: undefined,
    personal_rules: [{
      key: 'welcome', name: 'Welcome email', event: 'purchase_fulfillment', offset_days: 3, recipient_local: true,
    }],
  }, false)
  expect(row('Email schedule review')?.textContent).toContain('Approved')
  expect(row('Email schedule review')?.textContent).toContain('3 days after purchase fulfillment · Recipient’s local time')
  expect(row('Email schedule review')?.querySelector('a')?.textContent).toBe('View email timeline')
  expect(row('Cohort email setup')?.querySelector('a')?.textContent).toBe('View email setup')
  expect(row('Email signers')?.querySelector('a')).toBeNull()
  expect(row('School email sender')?.querySelector('a')).toBeNull()
})

it('points an admin to sending settings when sender or reply-to setup is incomplete', async () => {
  await render({
    ...ready, configured: false, signers_ready: undefined, sender_ready: false, reply_to_configured: false,
    schedule: 'needs_review', review_blocked: true,
  })
  expect(row('Cohort email setup')?.textContent).toContain('Needs setup')
  expect(row('Email signers')).toBeUndefined()
  expect(row('School email sender')?.textContent).toContain('A verified school sender is required.')
  expect(row('School email sender')?.textContent).toContain('The platform owner must confirm a reply-to address.')
  expect(row('School email sender')?.querySelector('a')?.textContent).toBe('View sending settings')
  expect(row('Email schedule review')?.querySelector('a')).toBeNull()
})

it('asks for the course review work when a reviewed course has none marked', async () => {
  await render(undefined, true, { review_offer: 'project', course_review_work_marked: false } as Partial<CohortDetail>)
  expect(row('Course review work marked')?.textContent).toContain('mark the one exercise or code challenge')
  expect(row('Course review work marked')?.querySelector('a')?.getAttribute('href')).toBe('/admin/cohorts/17?tab=learning')
})

it('leaves the review work row out once work is marked, or when the course has no review', async () => {
  await render(undefined, true, { review_offer: 'check_card', course_review_work_marked: true } as Partial<CohortDetail>)
  expect(row('Course review work marked')).toBeUndefined()
  await render(undefined, true, { review_offer: 'none', course_review_work_marked: false } as Partial<CohortDetail>)
  expect(row('Course review work marked')).toBeUndefined()
})
