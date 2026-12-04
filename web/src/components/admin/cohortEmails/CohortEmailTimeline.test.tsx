// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { CohortEmailTimeline } from './CohortEmailTimeline'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

type Timeline = components['schemas']['CohortEmailTimeline']
const baseline: Timeline = {
  activation_version: 3, draft_fingerprint: 'review-1', cohort_start: '2027-03-15', cohort_end: '2027-04-15',
  school_time_zone: 'America/Chicago', send_window: { weekdays: ['monday'], start_minute: 540, end_minute: 600 },
  phases: [{ key: 'live', label: 'Live classes', start_date: '2027-03-15', end_date: '2027-03-26' }],
  entries: [{
    key: 'welcome', template: { id: 11, name: 'Welcome to class', version: 1, subject: 'Welcome to class', body: 'Previous copy' },
    newer_template: { id: 12, name: 'Welcome to class', version: 2, subject: 'Class starts soon', body: 'New copy' },
    date: '2027-03-15', cutoff: '2027-03-25', trigger: { kind: 'date_offset', anchor: 'phase_start', phase_key: 'live', offset_days: 0 },
    recipient_local: true, audience: { students: 20, pending_students: 1, staff: 0 }, warnings: [],
  }],
  needs_reapproval: false, can_approve: true, changes: [], validation_errors: [], last_approval: null,
}

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>
beforeEach(() => {
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
  vi.restoreAllMocks()
})

function mount(canEdit = true) {
  return act(async () => root.render(<CohortEmailTimeline cohortId={7} canEdit={canEdit} />))
}
function button(label: string) {
  return Array.from(host.querySelectorAll('button')).find((control) => control.textContent === label)
}
async function click(label: string) {
  const control = button(label)
  expect(control).toBeDefined()
  await act(async () => control!.click())
}

it('compares the versions and adopts explicitly before approving the updated review', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: baseline, error: null })
  const current = baseline.entries[0]
  const updated: Timeline = {
    ...baseline,
    draft_fingerprint: 'review-2',
    entries: [{ ...current, template: current.newer_template, newer_template: null }],
    changes: [{ key: 'welcome', name: 'Welcome to class', kind: 'changed', previous_date: current.date,
      date: current.date, previous_version: 1, version: 2 }],
  }
  const adopt = vi.spyOn(api, 'adoptCohortEmailTemplate').mockResolvedValue({ data: updated, error: null })
  const approve = vi.spyOn(api, 'approveCohortEmailSchedule').mockResolvedValue({
    error: null,
    data: { ...updated, changes: [], can_approve: false,
      last_approval: { revision: 1, approved_by_id: 6, approved_at: '2027-03-10T12:00:00Z', active: true } },
  })
  await mount()
  expect(host.textContent).toContain('20 learners · 1 pending')
  expect(host.textContent).toContain('On Live classes start')
  expect(host.textContent).toContain('End of Mar 25, 2027')
  await click('Compare version 2')
  expect(host.textContent).toContain('Previous copy')
  expect(host.textContent).toContain('New copy')
  expect(adopt).not.toHaveBeenCalled()
  await click('Adopt version 2')
  expect(adopt).toHaveBeenCalledWith(7, { draft_fingerprint: 'review-1', activation_version: 3, entry_key: 'welcome', template_version_id: 12 })
  expect(host.textContent).toContain('Review the updated timeline')
  expect(host.textContent).toContain('v1 → v2')
  await click('Approve reviewed schedule')
  expect(approve).toHaveBeenCalledWith(7, { draft_fingerprint: 'review-2', activation_version: 3, acknowledge_date_shift_warnings: false })
  expect(host.textContent).toContain('Revision 1 approved')
  expect(button('Approve reviewed schedule')).toBeUndefined()
})

it('blocks a stale approval until the admin reloads and reviews the new timeline', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline')
    .mockResolvedValueOnce({ data: baseline, error: null })
    .mockResolvedValueOnce({ data: { ...baseline, draft_fingerprint: 'review-2' }, error: null })
  const approve = vi.spyOn(api, 'approveCohortEmailSchedule').mockResolvedValue({
    data: null, error: 'The schedule changed. Review the current timeline before continuing.', status: 409, errorCode: 'draft_changed',
  })
  await mount()
  await click('Approve reviewed schedule')
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('The schedule changed')
  expect(button('Approve reviewed schedule')?.disabled).toBe(true)
  await click('Review latest timeline')
  expect(approve).toHaveBeenCalledTimes(1)
  expect(button('Approve reviewed schedule')?.disabled).toBe(false)
})

it('shows instructor estimates without adoption or approval actions', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: baseline, error: null })
  await mount(false)
  expect(host.textContent).toContain('Read only')
  expect(host.textContent).toContain('20 learners · 1 pending')
  expect(button('Approve reviewed schedule')).toBeUndefined()
  expect(button('Compare version 2')).toBeUndefined()
})

it('requires acknowledgment for the displayed date differences', async () => {
  const entry = baseline.entries[0]
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({
    data: { ...baseline, entries: [{ ...entry, warnings: [{ code: 'date_shift', count: 2, zone: 'Pacific/Guam',
      recipient_date: '2027-03-15', school_date: '2027-03-14' }] }] },
    error: null,
  })
  await mount()
  expect(host.textContent).toContain('Mar 15, 2027 locally · Mar 14, 2027 at school')
  expect(button('Approve reviewed schedule')?.disabled).toBe(true)
  await act(async () => host.querySelector<HTMLInputElement>('input[type=checkbox]')?.click())
  expect(button('Approve reviewed schedule')?.disabled).toBe(false)
})

it('keeps the existing surface for a school with the feature off', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({
    data: null, error: 'Cohort email is off or unavailable', errorCode: 'cohort_email_unavailable', status: 403,
  })
  await mount()
  expect(host.textContent).toBe('')
})
