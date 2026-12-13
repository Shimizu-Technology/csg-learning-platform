// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { createMemoryRouter, Link, MemoryRouter, RouterProvider, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import { LeaveGuardProvider } from '../../../lib/useLeaveGuard'
import type { components } from '../../../types/api.generated'
import { CohortEmailOneOff } from './CohortEmailOneOff'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

type OneOff = components['schemas']['CohortEmailOneOff']

const signers = [
  { role_key: 'school', label: 'School', name: 'Harbor School', title: null },
  { role_key: 'program_lead', label: 'Program lead', name: 'Avery Admin', title: 'Director' },
]
const options: components['schemas']['CohortEmailOneOffOptions'] = {
  activation_version: 3, archived: false, signers, audience: { students: 12, staff: 2 },
  fields: ['first_name', 'cohort_name'], send_window: { weekdays: ['monday'], start_minute: 540, end_minute: 720 },
  validity_days: 7, one_offs: [],
}
const queued: OneOff = {
  id: 41, subject: 'Room change', body: 'Hello {first_name}, class meets in room 4.', message_digest: 'msg-digest-1',
  category: 'required_logistics', audience: { students: true, staff: false },
  signer: { role_key: 'program_lead', name: 'Avery Admin', title: 'Director' }, state: 'active',
  confirmed_at: '2027-03-15T08:30:00Z', expires_at: '2027-03-23T00:00:00Z',
  counts: { queued: 12, sent: 0, needs_review: 0, not_sent: 0 }, needs_confirmation: false,
}
const preview: components['schemas']['CohortEmailOneOffPreview'] = {
  preview: {
    subject: 'Room change', body: 'Hello Sample Learner, class meets in room 4.', signature: { name: 'Avery Admin', title: 'Director' },
    footer: '<p>This is essential class information.</p>', category: 'required_logistics', signer: signers[1],
  },
  audience: { students: 12, staff: 0 }, send_window: options.send_window, preview_digest: 'digest-1',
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

const mount = (onChanged = vi.fn()) => act(async () => root.render(
  <MemoryRouter><CohortEmailOneOff cohortId={9} onChanged={onChanged} /></MemoryRouter>,
))
const button = (label: string) => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === label)

function type(element: HTMLInputElement | HTMLTextAreaElement, value: string) {
  const prototype = element instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype
  Object.getOwnPropertyDescriptor(prototype, 'value')!.set!.call(element, value)
  element.dispatchEvent(new Event('input', { bubbles: true }))
}

async function compose() {
  await act(async () => {
    type(host.querySelector('input:not([type])')!, 'Room change')
    type(host.querySelector('textarea')!, 'Hello {first_name}, class meets in room 4.')
  })
  const select = host.querySelector('select')!
  await act(async () => {
    select.value = 'program_lead'
    select.dispatchEvent(new Event('change', { bubbles: true }))
  })
}

it('renders nothing when cohort email is off or the person cannot send', async () => {
  vi.spyOn(api, 'getCohortEmailOneOffs').mockResolvedValue({ data: null, error: 'Off', errorCode: 'cohort_email_unavailable', status: 403 })
  await mount()
  expect(host.innerHTML).toBe('')
})

it('previews, then confirms once and reuses the request id when a response is lost', async () => {
  vi.spyOn(api, 'getCohortEmailOneOffs').mockResolvedValue({ data: options, error: null })
  const previewing = vi.spyOn(api, 'previewCohortEmailOneOff').mockResolvedValue({ data: preview, error: null })
  const confirming = vi.spyOn(api, 'confirmCohortEmailOneOff')
    .mockResolvedValueOnce({ data: null, error: 'Network error' })
    .mockResolvedValueOnce({ data: { one_off: queued, replayed: true }, error: null })
  const changed = vi.fn()
  await mount(changed)
  expect(host.textContent).toContain('Learners · 12')
  expect(Array.from(host.querySelectorAll('option'), (option) => option.textContent))
    .toEqual(['School · Harbor School', 'Program lead · Avery Admin · Director'])

  await compose()
  await act(async () => button('Preview email')!.click())
  expect(previewing).toHaveBeenCalledWith(9, {
    subject: 'Room change', body: 'Hello {first_name}, class meets in room 4.', category: 'required_logistics',
    signer_role_key: 'program_lead', audience: { students: true, staff: false },
  }, expect.any(AbortSignal))
  const review = host.querySelector('[aria-label="Review before sending"]')!
  expect(review.textContent).toContain('Hello Sample Learner')
  expect(review.textContent).toContain('Signed by Program lead · Avery Admin · Director')
  expect(review.textContent).toContain('Required class information to 12 learners')

  await act(async () => button('Confirm and queue')!.click())
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('Network error')
  await act(async () => button('Confirm and queue')!.click())
  const ids = confirming.mock.calls.map(([, body]) => body.client_request_id)
  expect(ids[0]).toBe(ids[1])
  expect(confirming.mock.calls[1][1]).toMatchObject({ activation_version: 3, preview_digest: 'digest-1', signer_role_key: 'program_lead' })
  expect(host.textContent).toContain('This email was already queued. No second email was created.')
  expect(host.querySelector('[aria-label="Recent one-off emails"]')?.textContent).toContain('12 waiting')
  expect(changed).toHaveBeenCalledOnce()
})

it('editing after a preview asks for a new preview', async () => {
  vi.spyOn(api, 'getCohortEmailOneOffs').mockResolvedValue({ data: options, error: null })
  vi.spyOn(api, 'previewCohortEmailOneOff').mockResolvedValue({ data: preview, error: null })
  await mount()
  await compose()
  await act(async () => button('Preview email')!.click())
  expect(button('Confirm and queue')).toBeDefined()
  await act(async () => type(host.querySelector('textarea')!, 'Changed copy'))
  expect(button('Confirm and queue')).toBeUndefined()
  expect(button('Preview email')).toBeDefined()
})

it('distinguishes optional mail hold behavior in the preview summary', async () => {
  vi.spyOn(api, 'getCohortEmailOneOffs').mockResolvedValue({ data: options, error: null })
  vi.spyOn(api, 'previewCohortEmailOneOff').mockResolvedValue({
    data: { ...preview, preview: { ...preview.preview, category: 'optional' } }, error: null,
  })
  await mount()
  await compose()
  const optionalRadio = Array.from(host.querySelectorAll('input[type="radio"]'))[1] as HTMLInputElement
  await act(async () => optionalRadio.click())
  await act(async () => button('Preview email')!.click())
  const review = host.querySelector('[aria-label="Review before sending"]')!
  expect(review.textContent).toContain('if school sending is on hold or at its limit, optional email is skipped.')
})

it('shows the stored copy before a current admin confirms a held email again', async () => {
  const held: OneOff = { ...queued, counts: { queued: 0, sent: 3, needs_review: 2, not_sent: 0 }, state: 'review_required', needs_confirmation: true }
  vi.spyOn(api, 'getCohortEmailOneOffs').mockResolvedValue({ data: { ...options, one_offs: [held] }, error: null })
  const reconfirming = vi.spyOn(api, 'reconfirmCohortEmailOneOff').mockResolvedValue({
    data: { one_off: { ...held, state: 'active', needs_confirmation: false, counts: { queued: 2, sent: 3, needs_review: 0, not_sent: 0 } }, replayed: false },
    error: null,
  })
  await mount()
  const group = host.querySelector('[aria-label="Confirm Room change again"]')!
  expect(host.textContent).toContain('Held · 2 emails need confirming again')
  expect(group.textContent).toContain('reviews the stored copy and confirms it again')
  expect(button('Confirm again')).toBeUndefined()

  await act(async () => button('Review to confirm again')!.click())
  expect(group.textContent).toContain('Hello {first_name}, class meets in room 4.')
  expect(group.textContent).toContain('Required class information to learners')
  await act(async () => button('Confirm again')!.click())
  expect(reconfirming).toHaveBeenCalledWith(9, 41, { signer_role_key: 'school', activation_version: 3, message_digest: 'msg-digest-1' })
  expect(host.textContent).toContain('2 waiting · 3 sent')
  expect(host.querySelector('[aria-label="Confirm Room change again"]')).toBeNull()
})

it('requires another review when the held message changes before confirmation', async () => {
  const held: OneOff = { ...queued, state: 'review_required', needs_confirmation: true }
  const refreshed = { ...held, body: 'Class meets in room 8.', message_digest: 'msg-digest-2' }
  vi.spyOn(api, 'getCohortEmailOneOffs')
    .mockResolvedValueOnce({ data: { ...options, one_offs: [held] }, error: null })
    .mockResolvedValueOnce({ data: { ...options, one_offs: [refreshed] }, error: null })
  vi.spyOn(api, 'reconfirmCohortEmailOneOff').mockResolvedValue({
    data: null, error: 'This email changed since you opened it. Review it again.', errorCode: 'preview_changed', status: 409,
  })
  await mount()
  await act(async () => button('Review to confirm again')!.click())
  await act(async () => button('Confirm again')!.click())
  expect(button('Confirm again')).toBeUndefined()
  await act(async () => button('Review to confirm again')!.click())
  expect(host.textContent).toContain('Class meets in room 8.')
})

it('reloads the composer after activation changes, so confirming again uses the current settings', async () => {
  vi.spyOn(api, 'getCohortEmailOneOffs')
    .mockResolvedValueOnce({ data: options, error: null })
    .mockResolvedValueOnce({ data: { ...options, activation_version: 4 }, error: null })
  vi.spyOn(api, 'previewCohortEmailOneOff').mockResolvedValue({ data: preview, error: null })
  const confirming = vi.spyOn(api, 'confirmCohortEmailOneOff')
    .mockResolvedValueOnce({ data: null, error: 'Cohort email activation changed. Preview the email again.', errorCode: 'activation_changed', status: 409 })
    .mockResolvedValueOnce({ data: { one_off: queued, replayed: false }, error: null })
  await mount()
  await compose()
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm and queue')!.click())
  expect(api.getCohortEmailOneOffs).toHaveBeenCalledTimes(2)
  expect(host.querySelector('[role="alert"]')?.textContent)
    .toContain('Cohort email activation changed. Preview the email again. The composer now has the current settings.')
  expect(button('Confirm and queue')).toBeUndefined()

  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm and queue')!.click())
  expect(confirming.mock.calls.map(([, body]) => body.activation_version)).toEqual([3, 4])
  expect(host.textContent).toContain('Queued for 12 people.')
})

it('confirms held mail again with the reloaded activation and signer list after activation changes', async () => {
  const held: OneOff = { ...queued, counts: { queued: 0, sent: 0, needs_review: 2, not_sent: 0 }, state: 'review_required', needs_confirmation: true }
  vi.spyOn(api, 'getCohortEmailOneOffs')
    .mockResolvedValueOnce({ data: { ...options, one_offs: [held] }, error: null })
    .mockResolvedValueOnce({ data: { ...options, activation_version: 4, signers: [signers[1]], one_offs: [held] }, error: null })
  const reconfirming = vi.spyOn(api, 'reconfirmCohortEmailOneOff')
    .mockResolvedValueOnce({ data: null, error: 'Cohort email activation changed. Review the email again.', errorCode: 'activation_changed', status: 409 })
    .mockResolvedValueOnce({
      data: { one_off: { ...held, state: 'active', needs_confirmation: false, counts: { queued: 2, sent: 0, needs_review: 0, not_sent: 0 } }, replayed: false },
      error: null,
    })
  await mount()
  await act(async () => button('Review to confirm again')!.click())
  await act(async () => button('Confirm again')!.click())
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('The composer now has the current settings.')
  expect(api.getCohortEmailOneOffs).toHaveBeenCalledTimes(2)
  expect(Array.from(host.querySelectorAll('[aria-label="Confirm Room change again"] option'), (option) => option.textContent))
    .toEqual(['Program lead · Avery Admin · Director'])

  await act(async () => button('Confirm again')!.click())
  expect(reconfirming.mock.calls.map(([, , body]) => body)).toEqual([
    { signer_role_key: 'school', activation_version: 3, message_digest: 'msg-digest-1' },
    { signer_role_key: 'program_lead', activation_version: 4, message_digest: 'msg-digest-1' },
  ])
  expect(host.textContent).toContain('2 waiting')
})

it('keeps the one-off draft when the admin cancels a cohort tab change', async () => {
  vi.spyOn(api, 'getCohortEmailOneOffs').mockResolvedValue({ data: options, error: null })

  function Workspace() {
    const location = useLocation()
    return (
      <LeaveGuardProvider>
        <Link to="?tab=students">Students</Link>
        {location.search === '?tab=communication' && <CohortEmailOneOff cohortId={9} />}
      </LeaveGuardProvider>
    )
  }

  const router = createMemoryRouter([{ path: '*', element: <Workspace /> }], {
    initialEntries: ['/admin/cohorts/9?tab=communication'],
  })
  try {
    await act(async () => root.render(<RouterProvider router={router} />))
    await compose()
    await act(async () => host.querySelector('a')!.click())
    const dialog = document.querySelector('[role="dialog"]')!
    expect(dialog.textContent).toContain('Leave without saving?')
    const keep = Array.from(dialog.querySelectorAll('button')).find((item) => item.textContent === 'Keep editing')
    await act(async () => keep!.click())
    expect(router.state.location.search).toBe('?tab=communication')
    expect(host.querySelector('textarea')?.value).toBe('Hello {first_name}, class meets in room 4.')
  } finally {
    router.dispose()
  }
})
