// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import { configureSchoolTime, schoolTimeZone } from '../../../lib/schoolTime'
import type { components } from '../../../types/api.generated'
import { CohortEmailAttention } from './CohortEmailAttention'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true
const defaultSchoolTimeZone = 'America/Chicago'

it('shows the in-progress count and requires review and duplicate-risk confirmation for an uncertain replacement', async () => {
  const item: components['schemas']['CohortEmailAttentionItem'] = {
    id: 9, reason_code: 'required_mail_uncertain', cutoff_at: null, resolved_at: null, resolution_code: null,
    delivery_id: 5, prior_state: 'uncertain', recipient_name: 'Sample Learner', template_name: 'Class access',
    requires_duplicate_ack: true, can_reapprove: false, can_reconfirm_one_off: false, can_reconfirm_update: false, announcement_id: null, can_resolve_separately: true, can_record_replacement: true, outcome_version: 'prior-outcome',
    update_email: null,
  }
  const scheduleReview = {
    ...item, id: 10, reason_code: 'reapproval_required', delivery_id: null, prior_state: null,
    recipient_name: null, template_name: null, outcome_version: null, requires_duplicate_ack: false,
    can_reapprove: true, can_reconfirm_one_off: false, can_reconfirm_update: false, announcement_id: null, can_resolve_separately: false, can_record_replacement: false,
  }
  const get = vi.spyOn(api, 'getCohortEmailAttention').mockResolvedValue({
    data: { actionable: true, paused_at: null, school_time_zone: defaultSchoolTimeZone, items: [item, scheduleReview] }, error: null,
  })
  const pause = vi.spyOn(api, 'setCohortEmailPause').mockImplementation(async () => {
    const paused_at = '2027-03-15T09:00:00Z'
    get.mockResolvedValue({ data: { actionable: true, paused_at, school_time_zone: defaultSchoolTimeZone, items: [item] }, error: null })
    return { data: { paused_at, in_flight_count: 2, current_queued_count: 3 }, error: null }
  })
  const resolved = { ...item, resolved_at: '2027-03-15T09:00:00Z', resolution_code: 'replaced_with_one_off' }
  const resolve = vi.spyOn(api, 'resolveCohortEmailAttention').mockImplementation(async () => {
    get.mockResolvedValue({ data: { actionable: true, paused_at: '2027-03-15T09:00:00Z', school_time_zone: defaultSchoolTimeZone, items: [resolved] }, error: null })
    return { data: resolved, error: null }
  })
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  const button = (label: string) => Array.from(host.querySelectorAll('button')).find((node) => node.textContent === label)!
  try {
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={0} />))
    const scheduleItem = host.querySelectorAll('li')[1]
    expect(scheduleItem.querySelector('a')?.getAttribute('href')).toBe('#email-timeline')
    expect(scheduleItem.textContent).not.toContain('Save outside resolution')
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
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={1} />))
    expect(button('Confirm resolution').disabled).toBe(false)
    expect(host.querySelector<HTMLInputElement>('input[type=checkbox]')?.checked).toBe(true)
    expect(host.querySelectorAll<HTMLInputElement>('input[type=radio]')[1].checked).toBe(true)

    get.mockResolvedValue({
      data: { actionable: true, paused_at: null, school_time_zone: defaultSchoolTimeZone, items: [{ ...item, outcome_version: 'new-outcome' }] }, error: null,
    })
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={2} />))
    expect(button('Confirm resolution')).toBeUndefined()
    await act(async () => button('Review replacement').click())
    expect(button('Confirm resolution').disabled).toBe(true)
    await act(async () => host.querySelector<HTMLInputElement>('input[type=checkbox]')!.click())
    await act(async () => host.querySelectorAll<HTMLInputElement>('input[type=radio]')[1].click())
    await act(async () => button('Confirm resolution').click())
    expect(resolve).toHaveBeenCalledExactlyOnceWith(7, 9, {
      resolution_code: 'replaced_with_one_off', outcome_version: 'new-outcome',
      reconciled_prior_outcome: false, acknowledge_duplicate_risk: true,
    })
    expect(host.textContent).toContain('Replacement recorded')
  } finally {
    await act(async () => root.unmount())
    host.remove()
    vi.restoreAllMocks()
  }
})

it('keeps the committed pause across a stale read and reports an outside resolution to history', async () => {
  const item: components['schemas']['CohortEmailAttentionItem'] = {
    id: 9, reason_code: 'required_mail_held', cutoff_at: null, resolved_at: null, resolution_code: null,
    delivery_id: 5, prior_state: 'held', recipient_name: 'Sample Learner', template_name: 'Class access',
    requires_duplicate_ack: false, can_reapprove: false, can_reconfirm_one_off: false, can_reconfirm_update: false, announcement_id: null, can_resolve_separately: true, can_record_replacement: false, outcome_version: 'prior-outcome',
    update_email: null,
  }
  const unpaused = { actionable: true, paused_at: null, school_time_zone: defaultSchoolTimeZone, items: [item] }
  const paused_at = '2027-03-15T09:00:00Z'
  const paused = { ...unpaused, paused_at }
  let finishStaleRead!: (result: { data: typeof unpaused; error: null }) => void
  const stale = new Promise<{ data: typeof unpaused; error: null }>((resolve) => { finishStaleRead = resolve })
  const get = vi.spyOn(api, 'getCohortEmailAttention')
    .mockResolvedValueOnce({ data: unpaused, error: null })
    .mockReturnValueOnce(stale)
    .mockResolvedValue({ data: paused, error: null })
  vi.spyOn(api, 'setCohortEmailPause').mockResolvedValue({ data: { paused_at, in_flight_count: 0, current_queued_count: 1 }, error: null })
  const changed = vi.fn()
  const resolved = { ...item, prior_state: 'cancelled', resolved_at: paused_at, resolution_code: 'resolved_separately' }
  vi.spyOn(api, 'resolveCohortEmailAttention').mockImplementation(async () => {
    get.mockResolvedValue({ data: { ...paused, items: [resolved] }, error: null })
    return { data: resolved, error: null }
  })
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  const render = (refreshKey: number) => root.render(<CohortEmailAttention cohortId={7} refreshKey={refreshKey} onDeliveryChanged={changed} />)
  const button = (label: string) => [...host.querySelectorAll('button')].find((node) => node.textContent === label)!
  try {
    await act(async () => render(0))
    await act(async () => render(1))
    await act(async () => button('Pause cohort email').click())
    expect(get.mock.calls[1][1]?.aborted).toBe(true)
    await act(async () => finishStaleRead({ data: unpaused, error: null }))
    expect(button('Resume cohort email')).toBeDefined()
    expect(host.textContent).toContain('Dispatch paused')

    await act(async () => button('Save outside resolution').click())
    await act(async () => button('Confirm resolution').click())
    expect(changed).toHaveBeenCalledTimes(1)
    expect(host.textContent).toContain('Resolved separately')
  } finally {
    await act(async () => root.unmount())
    host.remove()
    vi.restoreAllMocks()
  }
})

it('shows the cutoff in the page’s date-time format with the school zone', async () => {
  configureSchoolTime({ time_zone: 'Pacific/Guam', time_zone_label: 'ChST' })
  const item: components['schemas']['CohortEmailAttentionItem'] = {
    id: 11, reason_code: 'required_mail_at_cutoff', cutoff_at: '2027-04-17T05:00:00Z', resolved_at: null, resolution_code: null,
    delivery_id: 6, prior_state: 'expired', recipient_name: 'Sample Learner', template_name: 'Guam welcome',
    requires_duplicate_ack: false, can_reapprove: false, can_reconfirm_one_off: false, can_reconfirm_update: false, announcement_id: null, can_resolve_separately: true, can_record_replacement: true, outcome_version: 'v1',
    update_email: null,
  }
  vi.spyOn(api, 'getCohortEmailAttention').mockResolvedValue({ data: { actionable: true, paused_at: null, school_time_zone: schoolTimeZone, items: [item] }, error: null })
  const host = document.createElement('div')
  const root = createRoot(host)
  try {
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={0} />))
    const cutoff = Array.from(host.querySelectorAll('p')).find((node) => node.textContent?.startsWith('Cutoff'))
    expect(cutoff?.textContent).toBe('Cutoff Apr 17, 2027, 3:00 PM ChST')
    expect(cutoff?.querySelector('time')?.dateTime).toBe('2027-04-17T05:00:00Z')
  } finally {
    await act(async () => root.unmount())
    vi.restoreAllMocks()
  }
})

it('formats cutoff using the authoritative attention school_time_zone after a mid-session non-CSG zone change while the viewer session is stale', async () => {
  configureSchoolTime({ time_zone: 'America/New_York', time_zone_label: 'EDT' })
  const item: components['schemas']['CohortEmailAttentionItem'] = {
    id: 111, reason_code: 'required_mail_at_cutoff', cutoff_at: '2027-04-17T18:00:00Z', resolved_at: null, resolution_code: null,
    delivery_id: 61, prior_state: 'expired', recipient_name: 'Sample Learner', template_name: 'Non-CSG welcome',
    requires_duplicate_ack: false, can_reapprove: false, can_reconfirm_one_off: false, can_reconfirm_update: false, announcement_id: null, can_resolve_separately: true, can_record_replacement: true, outcome_version: 'v1',
    update_email: null,
  }
  vi.spyOn(api, 'getCohortEmailAttention')
    .mockResolvedValueOnce({ data: { actionable: true, paused_at: null, school_time_zone: 'America/New_York', items: [item] }, error: null })
    .mockResolvedValueOnce({ data: { actionable: true, paused_at: null, school_time_zone: 'America/Los_Angeles', items: [item] }, error: null })
  const host = document.createElement('div')
  const root = createRoot(host)
  const cutoffText = () => Array.from(host.querySelectorAll('p')).find((node) => node.textContent?.startsWith('Cutoff'))
  try {
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={0} />))
    expect(cutoffText()?.textContent).toBe('Cutoff Apr 17, 2027, 2:00 PM EDT')
    expect(cutoffText()?.querySelector('time')?.dateTime).toBe('2027-04-17T18:00:00Z')

    // Viewer session remains stale at America/New_York; attention reload carries the updated authoritative zone.
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={1} />))
    expect(cutoffText()?.textContent).toBe('Cutoff Apr 17, 2027, 11:00 AM PDT')
    expect(cutoffText()?.querySelector('time')?.dateTime).toBe('2027-04-17T18:00:00Z')
  } finally {
    await act(async () => root.unmount())
    configureSchoolTime()
    vi.restoreAllMocks()
  }
})

it('routes one-off reassignment alerts to the one-off composer instead of the schedule', async () => {
  const oneOffAlert: components['schemas']['CohortEmailAttentionItem'] = {
    id: 12, reason_code: 'signer_needs_reassignment', cutoff_at: '2027-04-20T05:00:00Z', resolved_at: null, resolution_code: null,
    delivery_id: 7, prior_state: 'review_required', recipient_name: 'Sample Learner', template_name: 'Room change',
    requires_duplicate_ack: false, can_reapprove: false, can_reconfirm_one_off: true, can_reconfirm_update: false, announcement_id: null, can_resolve_separately: true, can_record_replacement: false, outcome_version: 'v2',
    update_email: null,
  }
  vi.spyOn(api, 'getCohortEmailAttention').mockResolvedValue({ data: { actionable: true, paused_at: null, school_time_zone: defaultSchoolTimeZone, items: [oneOffAlert] }, error: null })
  const host = document.createElement('div')
  const root = createRoot(host)
  try {
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={0} />))
    const link = host.querySelector('a')
    expect(link?.getAttribute('href')).toBe('#cohort-email-one-off')
    expect(link?.textContent).toBe('Review one-off email')
    expect(host.textContent).not.toContain('Review schedule')
  } finally {
    await act(async () => root.unmount())
    vi.restoreAllMocks()
  }
})

it('routes held Update alerts to the Update editor instead of the schedule or one-off composer', async () => {
  const updateAlert: components['schemas']['CohortEmailAttentionItem'] = {
    id: 13, reason_code: 'reapproval_required', cutoff_at: '2027-04-20T05:00:00Z', resolved_at: null, resolution_code: null,
    delivery_id: 8, prior_state: 'review_required', recipient_name: 'Sample Learner', template_name: 'Room change',
    requires_duplicate_ack: false, can_reapprove: false, can_reconfirm_one_off: false, can_reconfirm_update: true, announcement_id: 42,
    can_resolve_separately: true, can_record_replacement: false, outcome_version: 'v3',
    update_email: { update_id: 42, school_signed: false },
  }
  vi.spyOn(api, 'getCohortEmailAttention').mockResolvedValue({ data: { actionable: true, paused_at: null, school_time_zone: defaultSchoolTimeZone, items: [updateAlert] }, error: null })
  const host = document.createElement('div')
  const root = createRoot(host)
  try {
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={0} />))
    const link = host.querySelector('a')
    expect(link?.getAttribute('href')).toBe('/announcements/42?scope=manage&audience=cohort&cohort_id=7&edit=1')
    expect(link?.textContent).toBe('Review update')
    expect(host.textContent).not.toContain('Review schedule')
    expect(host.textContent).not.toContain('Review one-off email')
  } finally {
    await act(async () => root.unmount())
    vi.restoreAllMocks()
  }
})

it('says an update’s held email is confirmed again from the update, and when the school still signs', async () => {
  const base: components['schemas']['CohortEmailAttentionItem'] = {
    id: 21, reason_code: 'signer_needs_reassignment', cutoff_at: null, resolved_at: null, resolution_code: null,
    delivery_id: 5, prior_state: 'review_required', recipient_name: 'Sample Learner', template_name: 'Room change',
    requires_duplicate_ack: false, can_reapprove: false, can_reconfirm_one_off: false, can_reconfirm_update: true, announcement_id: 31,
    can_resolve_separately: true, can_record_replacement: false, outcome_version: 'v1',
    update_email: { update_id: 31, school_signed: true },
  }
  const items = [
    base,
    { ...base, id: 22, announcement_id: 32, update_email: { update_id: 32, school_signed: false } },
    { ...base, id: 23, can_reapprove: true, can_reconfirm_update: false, announcement_id: null, update_email: null },
    { ...base, id: 24, can_reconfirm_update: false, resolved_at: '2027-03-15T09:00:00Z', resolution_code: 'reapproved' },
  ]
  vi.spyOn(api, 'getCohortEmailAttention').mockResolvedValue({ data: { actionable: true, paused_at: null, school_time_zone: defaultSchoolTimeZone, items }, error: null })
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  try {
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={0} />))
    const [school, role, schedule, closed] = Array.from(host.querySelectorAll('li'))
    expect(school.querySelector('h3')!.textContent).toBe('Update email needs a current admin')
    expect(school.textContent).toContain('It still signs as the school. A current admin confirms it again from the update.')
    expect(school.querySelector('a')!.getAttribute('href')).toBe('/announcements/31?scope=manage&audience=cohort&cohort_id=7&edit=1')
    expect(school.textContent).not.toContain('Review schedule')
    expect(role.textContent).toContain('confirming admin or signer for this email needs review')
    expect(role.querySelector('a')!.textContent).toBe('Review update')
    expect(schedule.querySelector('h3')!.textContent).toBe('Signer needs reassignment')
    expect(schedule.querySelector('a')!.textContent).toBe('Review schedule')
    expect(closed.querySelector('h3')!.textContent).toBe('Update email review')
    expect(closed.textContent).not.toContain('confirms it again')
    expect(closed.querySelector('a')).toBeNull()
  } finally {
    await act(async () => root.unmount())
    host.remove()
    vi.restoreAllMocks()
  }
})

it('explains send window and quiet hours when an update email has no eligible tick, while keeping edit and read-only copy accurate', async () => {
  const base: components['schemas']['CohortEmailAttentionItem'] = {
    id: 31, reason_code: 'reapproval_required', cutoff_at: '2027-04-20T05:00:00Z', resolved_at: null, resolution_code: null,
    delivery_id: 9, prior_state: 'review_required', recipient_name: 'Sample Learner', template_name: 'Room change',
    requires_duplicate_ack: false, can_reapprove: false, can_reconfirm_one_off: false, can_reconfirm_update: true, announcement_id: 42,
    can_resolve_separately: true, can_record_replacement: false, outcome_version: 'v1',
    update_email: { update_id: 42, school_signed: false, no_eligible_tick: true },
  }
  const items = [
    base,
    { ...base, id: 32, announcement_id: 43, update_email: { update_id: 43, school_signed: false, no_eligible_tick: false } },
    { ...base, id: 33, can_reconfirm_update: false, announcement_id: null, resolved_at: '2027-03-15T09:00:00Z', resolution_code: 'reapproved' },
  ]
  vi.spyOn(api, 'getCohortEmailAttention').mockResolvedValue({ data: { actionable: true, paused_at: null, school_time_zone: defaultSchoolTimeZone, items }, error: null })
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  try {
    await act(async () => root.render(<CohortEmailAttention cohortId={7} refreshKey={0} />))
    const [blocked, edited, closed] = Array.from(host.querySelectorAll('li'))
    expect(blocked.querySelector('h3')!.textContent).toBe('No send window fits this update email')
    expect(blocked.textContent).toContain('allowed send window and quiet hours')
    expect(blocked.textContent).toContain('preview and confirm the email again from the update')
    expect(blocked.querySelector('a')!.getAttribute('href')).toBe('/announcements/42?scope=manage&audience=cohort&cohort_id=7&edit=1')
    expect(edited.querySelector('h3')!.textContent).toBe('Update email needs confirming again')
    expect(edited.textContent).toContain('Review and confirm the current update copy from the update before emailing it.')
    expect(edited.textContent).not.toContain('quiet hours')
    expect(closed.querySelector('h3')!.textContent).toBe('Update email review')
    expect(closed.textContent).not.toContain('quiet hours')
    expect(closed.querySelector('a')).toBeNull()
  } finally {
    await act(async () => root.unmount())
    host.remove()
    vi.restoreAllMocks()
  }
})
