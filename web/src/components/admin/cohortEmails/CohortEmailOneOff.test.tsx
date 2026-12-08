// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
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
  id: 41, subject: 'Room change', category: 'required_logistics', audience: { students: true, staff: false },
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

const mount = (onChanged = vi.fn()) => act(async () => root.render(<CohortEmailOneOff cohortId={9} onChanged={onChanged} />))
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

it('offers a held email to a current admin to confirm again', async () => {
  const held: OneOff = { ...queued, counts: { queued: 0, sent: 3, needs_review: 2, not_sent: 0 }, state: 'review_required', needs_confirmation: true }
  vi.spyOn(api, 'getCohortEmailOneOffs').mockResolvedValue({ data: { ...options, one_offs: [held] }, error: null })
  const reconfirming = vi.spyOn(api, 'reconfirmCohortEmailOneOff').mockResolvedValue({
    data: { one_off: { ...held, state: 'active', needs_confirmation: false, counts: { queued: 2, sent: 3, needs_review: 0, not_sent: 0 } }, replayed: false },
    error: null,
  })
  await mount()
  const group = host.querySelector('[aria-label="Confirm Room change again"]')!
  expect(host.textContent).toContain('Held · 2 emails need a current signer')
  await act(async () => (group.querySelector('button') as HTMLButtonElement).click())
  expect(reconfirming).toHaveBeenCalledWith(9, 41, { signer_role_key: 'school', activation_version: 3 })
  expect(host.textContent).toContain('2 waiting · 3 sent')
  expect(host.querySelector('[aria-label="Confirm Room change again"]')).toBeNull()
})
