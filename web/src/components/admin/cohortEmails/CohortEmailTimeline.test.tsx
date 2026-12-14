// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import type { components } from '../../../types/api.generated'
import { CohortEmailTimeline } from './CohortEmailTimeline'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

type Timeline = components['schemas']['CohortEmailTimeline']
const dateFormat = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeZone: 'UTC' })
const localDate = (date: string) => dateFormat.format(new Date(`${date}T00:00:00Z`))
const baseline: Timeline = {
  activation_version: 3, draft_fingerprint: 'review-1', cohort_start: '2027-03-15', cohort_end: '2027-04-15',
  school_time_zone: 'America/Chicago', send_window: { weekdays: ['monday'], start_minute: 540, end_minute: 600 },
  inactivity_reminder_overlap: false,
  phases: [{ key: 'live', label: 'Live classes', start_date: '2027-03-15', end_date: '2027-03-26' }],
  entries: [{
    key: 'welcome', template: { id: 11, name: 'Welcome to class', version: 1, subject: 'Welcome to class', body: 'Previous copy' },
    newer_template: { id: 12, name: 'Welcome to class', version: 2, subject: 'Class starts soon', body: 'New copy',
      audience_rule: { students: true, staff: false, include_pending_students: false, progress_filter: 'not_started' } },
    date: '2027-03-15', cutoff: '2027-03-25', trigger: { kind: 'date_offset', anchor: 'phase_start', phase_key: 'live', offset_days: 0 },
    recipient_local: true, late_joiner_policy: 'catch_up', audience: { students: 20, pending_students: 1, staff: 0 }, warnings: [],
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

function mount(canEdit = true, refreshKey = 0) {
  return act(async () => root.render(<CohortEmailTimeline cohortId={7} canEdit={canEdit} refreshKey={refreshKey} />))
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
  expect(host.textContent).toContain(`End of ${localDate('2027-03-25')}`)
  expect(host.textContent).toContain('Catch up before the cutoff')
  await click('Compare version 2')
  expect(host.textContent).toContain('Previous copy')
  expect(host.textContent).toContain('New copy')
  expect(host.textContent).toContain('Hasn’t started')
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

it('shows when a dated email skips late enrollments', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ error: null, data: {
    ...baseline, entries: [{ ...baseline.entries[0], late_joiner_policy: 'skip' }],
  } })
  await mount()
  expect(host.textContent).toContain('Skip if enrollment is at or after the scheduled send')
})

it('shows the school start limit alongside the dated cutoff for pending learners', async () => {
  const entry = baseline.entries[0]
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ error: null, data: {
    ...baseline, entries: [{ ...entry, template: { ...entry.template!,
      audience_rule: { students: true, staff: false, include_pending_students: true } } }],
  } })
  await mount()
  expect(host.textContent).toContain('Catch up before the cutoff')
  expect(host.textContent).toContain(`End of ${localDate('2027-03-25')} on the school calendar`)
  expect(host.textContent).toContain(`Pending learners can receive this email only before ${localDate('2027-03-15')}.`)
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
  expect(host.textContent).toContain(`${localDate('2027-03-15')} locally · ${localDate('2027-03-14')} at school`)
  expect(button('Approve reviewed schedule')?.disabled).toBe(true)
  await act(async () => host.querySelector<HTMLInputElement>('input[type=checkbox]')?.click())
  expect(button('Approve reviewed schedule')?.disabled).toBe(false)
})

it('warns about an unreachable window in the timeline and at approval', async () => {
  const entry = baseline.entries[0]
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({
    data: { ...baseline, entries: [{ ...entry, warnings: [{ code: 'no_eligible_tick', count: 1, zone: 'Asia/Kolkata' }] }] },
    error: null,
  })
  await mount()
  expect(host.textContent).toContain('No eligible send time in Asia/Kolkata for 1 recipient.')
  expect(host.textContent).toContain('Some zones have no eligible send time under the current rules.')
  expect(host.querySelector('input[type=checkbox]')).toBeNull()
  expect(button('Approve reviewed schedule')?.disabled).toBe(false)
})

it('explains session crossings without repeating dates and requires acknowledgment', async () => {
  const entry = baseline.entries[0]
  const schoolTime = new Intl.DateTimeFormat(undefined, { timeStyle: 'short', timeZone: 'America/Chicago' })
  const recipientTime = new Intl.DateTimeFormat(undefined, { timeStyle: 'short', timeZone: 'America/New_York' })
  const session = '2027-03-15T15:00:00Z'
  const schoolSend = '2027-03-15T16:00:00Z'
  const recipientSend = '2027-03-15T14:00:00Z'
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({
    data: { ...baseline, entries: [{ ...entry, warnings: [{
      code: 'recipient_before_session', count: 1, zone: 'America/New_York',
      session_at: session, school_send_at: schoolSend, recipient_send_at: recipientSend,
    }] }] },
    error: null,
  })
  await mount()
  expect(host.textContent).toContain('1 in America/New_York · The local send is before the session starts.')
  expect(host.textContent).toContain(`Recipient send at ${recipientTime.format(new Date(recipientSend))} local time`)
  expect(host.textContent).toContain(`school send at ${schoolTime.format(new Date(schoolSend))}`)
  expect(host.textContent).toContain(`session start at ${schoolTime.format(new Date(session))} school time`)
  expect(host.textContent).not.toContain('locally')
  expect(button('Approve reviewed schedule')?.disabled).toBe(true)
  await act(async () => host.querySelector<HTMLInputElement>('input[type=checkbox]')?.click())
  expect(button('Approve reviewed schedule')?.disabled).toBe(false)
})

it.each([
  ['recipient_before_phase', 'before', '2027-03-15T05:00:00Z', '2027-03-15T04:00:00Z', 'America/New_York'],
  ['recipient_at_or_after_phase', 'at or after', '2027-03-15T04:00:00Z', '2027-03-15T06:00:00Z', 'America/Los_Angeles'],
] as const)('shows dates for %s and requires acknowledgment of the current review', async (code, side, schoolSend, recipientSend, zone) => {
  const phaseStart = '2027-03-15T05:00:00Z'
  const reviewed: Timeline = {
    ...baseline,
    entries: [{ ...baseline.entries[0], warnings: [{
      code, count: 1, zone, phase_at: phaseStart, school_send_at: schoolSend, recipient_send_at: recipientSend,
    }] }],
  }
  vi.spyOn(api, 'getCohortEmailTimeline')
    .mockResolvedValueOnce({ data: reviewed, error: null })
    .mockResolvedValueOnce({ data: { ...reviewed, draft_fingerprint: 'review-2' }, error: null })
  const approve = vi.spyOn(api, 'approveCohortEmailSchedule').mockResolvedValue({ data: { ...reviewed, can_approve: false }, error: null })
  const zonedTime = (instant: string, timeZone: string) =>
    new Intl.DateTimeFormat(undefined, {
      year: 'numeric', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit',
      timeZone, timeZoneName: 'shortOffset',
    }).format(new Date(instant))

  await mount()
  const warning = Array.from(host.querySelectorAll('p')).find((item) => item.textContent?.includes('the phase starts.'))
  expect(warning?.textContent).toContain(`1 in ${zone} · The local send is ${side} the phase starts.`)
  expect(warning?.textContent).toContain(`Recipient send at ${zonedTime(recipientSend, zone)} local time`)
  expect(warning?.textContent).toContain(`school send at ${zonedTime(schoolSend, 'America/Chicago')}`)
  expect(warning?.textContent).toContain(`phase start at ${zonedTime(phaseStart, 'America/Chicago')} school time`)

  const acknowledgment = () => host.querySelector<HTMLInputElement>('input[type=checkbox]')!
  expect(button('Approve reviewed schedule')?.disabled).toBe(true)
  await act(async () => acknowledgment().click())
  expect(button('Approve reviewed schedule')?.disabled).toBe(false)

  await mount(true, 1)
  expect(acknowledgment().checked).toBe(false)
  expect(button('Approve reviewed schedule')?.disabled).toBe(true)
  expect(approve).not.toHaveBeenCalled()

  await act(async () => acknowledgment().click())
  await click('Approve reviewed schedule')
  expect(approve).toHaveBeenCalledWith(7, {
    draft_fingerprint: 'review-2', activation_version: 3, acknowledge_date_shift_warnings: true,
  })
})

it.each([false, true])('shows the inactivity reminder notice only when overlap is %s and leaves approval available', async (overlap) => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({
    data: { ...baseline, inactivity_reminder_overlap: overlap },
    error: null,
  })
  await mount()
  expect(host.textContent!.includes('Inactivity reminders and the progress follow-up email both run. Each keeps its own settings and copy.')).toBe(overlap)
  expect(host.querySelector('input[type=checkbox]')).toBeNull()
  expect(button('Approve reviewed schedule')?.disabled).toBe(false)
})

it.each([
  [0, 'On the day of purchase fulfillment'],
  [1, '1 day after purchase fulfillment'],
  [2, '2 days after purchase fulfillment'],
])('labels a personal start offset of %s days', async (offset_days, label) => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({
    data: { ...baseline, entries: [{
      ...baseline.entries[0],
      date: null,
      trigger: { kind: 'personal_start', event: 'purchase_fulfillment', offset_days },
    }] },
    error: null,
  })
  await mount()
  expect(host.textContent).toContain(label)
  expect(host.textContent).toContain('Event based')
})

it('shows date unresolved when a fixed email is missing its date', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({
    data: { ...baseline, entries: [{ ...baseline.entries[0], date: null }] },
    error: null,
  })
  await mount()
  expect(host.textContent).toContain('Date unresolved')
  expect(host.textContent).not.toContain('Event based')
})

it('ignores a timeline response started before a successful approval', async () => {
  let finishEarlierRead!: (result: Awaited<ReturnType<typeof api.getCohortEmailTimeline>>) => void
  vi.spyOn(api, 'getCohortEmailTimeline')
    .mockResolvedValueOnce({ data: baseline, error: null })
    .mockImplementationOnce(() => new Promise((resolve) => { finishEarlierRead = resolve }))
  const approved: Timeline = { ...baseline, can_approve: false,
    last_approval: { revision: 1, approved_by_id: 6, approved_at: '2027-03-10T12:00:00Z', active: true } }
  vi.spyOn(api, 'approveCohortEmailSchedule').mockResolvedValue({ data: approved, error: null })
  await mount()
  await mount(true, 1)
  await click('Approve reviewed schedule')
  await act(async () => finishEarlierRead({ data: baseline, error: null }))

  expect(host.querySelector('[role="status"]')?.textContent).toBe('Revision 1 approved.')
  expect(button('Approve reviewed schedule')).toBeUndefined()
})

it('keeps approval feedback for a current revision and clears it when a draft save needs reapproval', async () => {
  const revision = { revision: 1, approved_by_id: 6, approved_at: '2027-03-10T12:00:00Z', active: true }
  const approved: Timeline = { ...baseline, can_approve: false, last_approval: revision }
  vi.spyOn(api, 'getCohortEmailTimeline')
    .mockResolvedValueOnce({ data: baseline, error: null })
    .mockResolvedValueOnce({ data: approved, error: null })
    .mockResolvedValueOnce({ data: { ...baseline, needs_reapproval: true, last_approval: { ...revision, active: false } }, error: null })
  vi.spyOn(api, 'approveCohortEmailSchedule').mockResolvedValue({ data: approved, error: null })
  await mount()
  await click('Approve reviewed schedule')
  await mount(true, 1)
  expect(host.querySelector('[role="status"]')?.textContent).toBe('Revision 1 approved.')

  await mount(true, 2)
  expect(host.textContent).toContain('Needs reapproval')
  expect(host.querySelector('[role="status"]')).toBeNull()
})

it('shows first-open access help warnings without requiring date-shift acknowledgment', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({
    data: {
      ...baseline,
      entries: [{
        ...baseline.entries[0],
        date: null,
        trigger: { kind: 'personal_start', event: 'first_course_open', offset_days: 3 },
        warnings: [{
          code: 'first_open_access_help',
          message: 'Learners who never open the course will not receive this email from the first course open trigger.',
        }],
      }],
    },
    error: null,
  })
  await mount()
  expect(host.textContent).toContain('Learners who never open the course will not receive this email from the first course open trigger.')
  expect(host.querySelector('input[type=checkbox]')).toBeNull()
  expect(button('Approve reviewed schedule')?.disabled).toBe(false)
})

it('keeps the existing surface for a school with the feature off', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({
    data: null, error: 'Cohort email is off or unavailable', errorCode: 'cohort_email_unavailable', status: 403,
  })
  await mount()
  expect(host.textContent).toBe('')
})

const manualTimeline: Timeline = {
  ...baseline,
  can_approve: false,
  last_approval: { revision: 4, approved_by_id: 6, approved_at: '2027-03-10T12:00:00Z', active: true },
  entries: [{
    key: 'blockers', template: { id: 21, name: 'Blockers follow-up', version: 1 }, newer_template: null,
    date: null, cutoff: null, trigger: { kind: 'manual' }, recipient_local: true, warnings: [],
    audience: { students: 18, pending_students: 0, staff: 2 },
    signer: { role_key: 'lead_instructor', label: 'Lead instructor', name: 'Instructor Synthetic', title: 'Instructor' },
  }],
  manual_sends: [],
}

function buttonContaining(label: string) {
  return Array.from(host.querySelectorAll('button')).find((control) => control.textContent?.trim() === label)
}

it('confirms a manual send with its signer and audience and retries with the same request id', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: manualTimeline, error: null })
  const queued = { id: 91, entry_key: 'blockers', name: 'Blockers follow-up', state: 'active' as const,
    confirmed_at: '2027-03-16T15:05:00Z', recipients: 0, skipped_recipients: 0 }
  const confirm = vi.spyOn(api, 'confirmCohortEmailManualSend')
    .mockResolvedValueOnce({ data: null, error: 'The server did not respond.', status: 503 })
    .mockResolvedValueOnce({ data: { manual_send: queued, replayed: false }, error: null })
  await mount()
  expect(host.textContent).toContain('Signed by Instructor Synthetic · Instructor · Lead instructor')
  expect(host.textContent).not.toContain('Lead instructor · Lead instructor')
  await act(async () => buttonContaining('Review and send')!.click())
  expect(host.textContent).toContain('About 18 learners and 2 staff, including learners already enrolled')
  expect(confirm).not.toHaveBeenCalled()

  await click('Confirm send')
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('The server did not respond.')
  await click('Confirm send')
  expect(confirm).toHaveBeenCalledTimes(2)
  const [first, second] = confirm.mock.calls.map(([, data]) => data)
  expect(first).toMatchObject({ entry_key: 'blockers', revision: 4, activation_version: 3 })
  expect(first.client_request_id).toMatch(/^[A-Za-z0-9_-]{16,64}$/)
  expect(second.client_request_id).toBe(first.client_request_id)
  expect(host.textContent).toContain('Blockers follow-up queued.')
  expect(host.textContent).toContain('Addressed at the next email run')
  expect(button('Confirm send')).toBeUndefined()
})

it('reports a replayed confirmation and starts a new request after a refusal', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: manualTimeline, error: null })
  const queued = { id: 92, entry_key: 'blockers', name: 'Blockers follow-up', state: 'active' as const,
    confirmed_at: '2027-03-16T15:05:00Z', recipients: 18, skipped_recipients: 0 }
  const confirm = vi.spyOn(api, 'confirmCohortEmailManualSend')
    .mockResolvedValueOnce({ data: null, error: 'Choose a current staff member for Lead instructor.', status: 422, errorCode: 'unavailable_signer' })
    .mockResolvedValueOnce({ data: { manual_send: queued, replayed: true }, error: null })
  await mount()
  await act(async () => buttonContaining('Review and send')!.click())
  await click('Confirm send')
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('Choose a current staff member')
  await click('Confirm send')
  const [first, second] = confirm.mock.calls.map(([, data]) => data)
  expect(second.client_request_id).not.toBe(first.client_request_id)
  expect(host.textContent).toContain('was already queued. No second send was created.')
  expect(host.textContent).toContain('18 recipients addressed')
})

it('hides manual send controls from read-only staff and for an entry changed since approval', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline')
    .mockResolvedValueOnce({ data: manualTimeline, error: null })
    .mockResolvedValueOnce({ data: { ...manualTimeline, changes: [{ key: 'blockers', name: 'Blockers follow-up', kind: 'changed',
      previous_date: null, date: null, previous_version: 1, version: 2 }] }, error: null })
  await mount(false)
  expect(host.textContent).toContain('Signed by Instructor Synthetic')
  expect(buttonContaining('Review and send')).toBeUndefined()
  await mount(true, 1)
  expect(buttonContaining('Review and send')).toBeUndefined()
})

const twoManual: Timeline = {
  ...manualTimeline,
  entries: [
    manualTimeline.entries[0],
    { ...manualTimeline.entries[0], key: 'reminder', template: { id: 22, name: 'Project reminder', version: 1 } },
  ],
}

function reviewButtons() {
  return Array.from(host.querySelectorAll('button')).filter((control) => control.textContent?.trim() === 'Review and send')
}

it('keeps an unresolved request id per entry, so retrying one after confirming another reuses it', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: twoManual, error: null })
  const queued = (entry_key: string, id: number) => ({ data: { manual_send: { id, entry_key, name: entry_key, state: 'active' as const,
    confirmed_at: '2027-03-16T15:05:00Z', recipients: 0, skipped_recipients: 0 }, replayed: false }, error: null })
  const confirm = vi.spyOn(api, 'confirmCohortEmailManualSend')
    .mockResolvedValueOnce({ data: null, error: 'The server did not respond.', status: 503 })
    .mockResolvedValueOnce(queued('reminder', 2))
    .mockResolvedValueOnce(queued('blockers', 1))
  await mount()
  await act(async () => reviewButtons()[0].click())
  await click('Confirm send')
  await click('Cancel')
  await act(async () => reviewButtons()[1].click())
  await click('Confirm send')
  await act(async () => reviewButtons()[0].click())
  await click('Confirm send')
  const [blockersFirst, reminder, blockersRetry] = confirm.mock.calls.map(([, data]) => data)
  expect(blockersFirst.entry_key).toBe('blockers')
  expect(reminder.entry_key).toBe('reminder')
  expect(reminder.client_request_id).not.toBe(blockersFirst.client_request_id)
  expect(blockersRetry.client_request_id).toBe(blockersFirst.client_request_id)
})

it('keeps the request id across a changed schedule so a lost confirmation replays after review', async () => {
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: manualTimeline, error: null })
  const confirm = vi.spyOn(api, 'confirmCohortEmailManualSend')
    .mockResolvedValueOnce({ data: null, error: 'The approved schedule changed.', status: 409, errorCode: 'draft_changed' })
    .mockResolvedValueOnce({ data: { manual_send: { id: 93, entry_key: 'blockers', name: 'Blockers follow-up', state: 'cancelled',
      confirmed_at: '2027-03-16T15:05:00Z', recipients: 0, skipped_recipients: 0 }, replayed: true }, error: null })
  await mount()
  await act(async () => buttonContaining('Review and send')!.click())
  await click('Confirm send')
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('The approved schedule changed.')
  await click('Review latest timeline')
  await act(async () => buttonContaining('Review and send')!.click())
  await click('Confirm send')
  const [first, second] = confirm.mock.calls.map(([, data]) => data)
  expect(second.client_request_id).toBe(first.client_request_id)
  expect(host.textContent).toContain('was already confirmed, and that send was stopped.')
  expect(host.textContent).not.toContain('was already queued')
  expect(host.textContent).toContain('Stopped')
})

it('keeps a confirmed send when an older timeline load finishes afterwards', async () => {
  let finishStale: (value: Awaited<ReturnType<typeof api.getCohortEmailTimeline>>) => void = () => {}
  vi.spyOn(api, 'getCohortEmailTimeline')
    .mockResolvedValueOnce({ data: manualTimeline, error: null })
    .mockImplementationOnce(() => new Promise((resolve) => { finishStale = resolve }))
  vi.spyOn(api, 'confirmCohortEmailManualSend').mockResolvedValue({ data: { manual_send: { id: 94, entry_key: 'blockers',
    name: 'Blockers follow-up', state: 'active', confirmed_at: '2027-03-16T15:05:00Z', recipients: 0, skipped_recipients: 0 }, replayed: false }, error: null })
  await mount()
  await mount(true, 1)
  await act(async () => buttonContaining('Review and send')!.click())
  await click('Confirm send')
  expect(host.textContent).toContain('Addressed at the next email run')
  await act(async () => finishStale({ data: manualTimeline, error: null }))
  expect(host.textContent).toContain('Addressed at the next email run')
})

it('hides manual sending on a superseded approval and keeps recent sends after approving again', async () => {
  const queued = { id: 95, entry_key: 'blockers', name: 'Blockers follow-up', state: 'active' as const,
    confirmed_at: '2027-03-16T15:05:00Z', recipients: 0, skipped_recipients: 0 }
  const superseded: Timeline = { ...manualTimeline, needs_reapproval: true, can_approve: true, manual_sends: [queued],
    last_approval: { ...manualTimeline.last_approval!, active: false } }
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: superseded, error: null })
  const approvedWithoutSends: Timeline = { ...manualTimeline }
  delete approvedWithoutSends.manual_sends
  vi.spyOn(api, 'approveCohortEmailSchedule').mockResolvedValue({ error: null, data: { ...approvedWithoutSends,
    last_approval: { revision: 5, approved_by_id: 6, approved_at: '2027-03-17T12:00:00Z', active: true } } })
  await mount()
  expect(host.textContent).toContain('Needs reapproval')
  expect(host.textContent).toContain('Addressed at the next email run')
  expect(buttonContaining('Review and send')).toBeUndefined()

  await click('Approve reviewed schedule')
  expect(host.textContent).toContain('Revision 5 approved.')
  expect(host.textContent).toContain('Addressed at the next email run')
  expect(buttonContaining('Review and send')).toBeDefined()
})

it('shows each version’s sender role, so a sender-only change is visible when comparing', async () => {
  const current = baseline.entries[0]
  const senderOnly: Timeline = { ...baseline, entries: [{
    ...current,
    template: { ...current.template!, body: 'Same copy', signer_role: { key: 'lead_instructor', label: 'Lead instructor' } },
    newer_template: { ...current.template!, id: 12, version: 2, body: 'Same copy', signer_role: { key: 'school', label: 'School' } },
  }] }
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: senderOnly, error: null })
  await mount()
  await click('Compare version 2')
  const versions = Array.from(host.querySelectorAll('section section'), (section) => section.textContent)
  expect(versions[0]).toContain('Sender role · Lead instructor')
  expect(versions[0]).not.toContain('(lead_instructor)')
  expect(versions[1]).toContain('Sender role · School')
  expect(versions[1]).not.toContain('(school)')
})

it('distinguishes colliding sender role labels with role keys when comparing versions with different role keys', async () => {
  const current = baseline.entries[0]
  const collidingRoles: Timeline = { ...baseline, entries: [{
    ...current,
    template: { ...current.template!, body: 'Same copy', signer_role: { key: 'lead_instructor', label: 'Lead instructor' } },
    newer_template: { ...current.template!, id: 12, version: 2, body: 'Same copy', signer_role: { key: 'cohort_lead', label: 'Lead instructor' } },
  }] }
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: collidingRoles, error: null })
  await mount()
  await click('Compare version 2')
  const versions = Array.from(host.querySelectorAll('section section'), (section) => section.textContent)
  expect(versions[0]).toContain('Sender role · Lead instructor (lead_instructor)')
  expect(versions[1]).toContain('Sender role · Lead instructor (cohort_lead)')
})

it('keeps the label-only sender role presentation when both compared versions use the same role key', async () => {
  const current = baseline.entries[0]
  const unchangedRole: Timeline = { ...baseline, entries: [{
    ...current,
    template: { ...current.template!, body: 'Previous copy', signer_role: { key: 'lead_instructor', label: 'Lead instructor' } },
    newer_template: { ...current.template!, id: 12, version: 2, body: 'New copy', signer_role: { key: 'lead_instructor', label: 'Lead instructor' } },
  }] }
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: unchangedRole, error: null })
  await mount()
  await click('Compare version 2')
  const versions = Array.from(host.querySelectorAll('section section'), (section) => section.textContent)
  expect(versions[0]).toContain('Sender role · Lead instructor')
  expect(versions[0]).not.toContain('(lead_instructor)')
  expect(versions[1]).toContain('Sender role · Lead instructor')
  expect(versions[1]).not.toContain('(lead_instructor)')
})

it('counts one learner in the singular', async () => {
  const one: Timeline = { ...baseline, entries: [{ ...baseline.entries[0], audience: { students: 1, pending_students: 0, staff: 0 } }] }
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: one, error: null })
  await mount()
  expect(host.textContent).toContain('1 learner · 0 pending · 0 staff')
  expect(host.textContent).not.toContain('1 learners')
})

it('offers no confirmation when nobody is eligible for a manual send', async () => {
  const nobody: Timeline = { ...manualTimeline, entries: [{ ...manualTimeline.entries[0], audience: { students: 0, pending_students: 0, staff: 0 } }] }
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: nobody, error: null })
  const confirm = vi.spyOn(api, 'confirmCohortEmailManualSend')
  await mount()
  await act(async () => buttonContaining('Review and send')!.click())
  expect(host.textContent).toContain('No one is eligible for Blockers follow-up right now')
  expect(host.textContent).toContain('0 learners and 0 staff')
  expect(button('Confirm send')).toBeUndefined()
  await click('Close')
  expect(buttonContaining('Review and send')).toBeDefined()
  expect(confirm).not.toHaveBeenCalled()
})

it('says a manual send’s recipients were skipped, in step with the email history', async () => {
  const sends = [
    { id: 96, entry_key: 'blockers', name: 'Blockers follow-up', state: 'active' as const, confirmed_at: '2027-03-16T15:05:00Z', recipients: 1, skipped_recipients: 1 },
    { id: 97, entry_key: 'blockers', name: 'Blockers follow-up', state: 'completed' as const, confirmed_at: '2027-03-15T15:05:00Z', recipients: 3, skipped_recipients: 1 },
  ]
  vi.spyOn(api, 'getCohortEmailTimeline').mockResolvedValue({ data: { ...manualTimeline, manual_sends: sends }, error: null })
  await mount()
  const lines = Array.from(host.querySelectorAll('[aria-label="Confirmed sends"] li'), (item) => item.textContent)
  expect(lines[0]).toMatch(/· 1 recipient skipped \(reason in Cohort email history\)$/)
  expect(lines[0]).not.toContain('addressed')
  expect(lines[1]).toMatch(/· 2 recipients addressed · 1 recipient skipped \(reason in Cohort email history\)$/)
})
