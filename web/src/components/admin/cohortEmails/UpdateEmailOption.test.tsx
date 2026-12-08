// @vitest-environment jsdom
import { act, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { components } from '../../../types/api.generated'
import type { Announcement, CohortSummary } from '../../../types/api'

const mocks = vi.hoisted(() => ({
  user: { is_admin: true, is_staff: true } as { is_admin: boolean; is_staff: boolean },
  options: vi.fn(), preview: vi.fn(), create: vi.fn(), update: vi.fn(), confirm: vi.fn(async () => true),
}))
vi.mock('../../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: mocks.user }) }))
vi.mock('../../../lib/api', () => ({
  api: { getCohortUpdateEmail: mocks.options, previewCohortUpdateEmail: mocks.preview, createAnnouncement: mocks.create, updateAnnouncement: mocks.update },
}))
vi.mock('../../../contexts/ConfirmContext', () => ({ useConfirm: () => mocks.confirm }))
vi.mock('../../shared/LazyMarkdownEditor', () => ({ LazyMarkdownEditor: () => null }))
import { UpdateEmailOption, type UpdateEmailChoice } from './UpdateEmailOption'
import { EMPTY_UPDATE_FORM, UpdateComposer, type UpdateForm } from '../../../pages/shared/UpdateComposer'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

type Status = components['schemas']['CohortUpdateEmailStatus']
const signers = [
  { role_key: 'school', label: 'School', name: 'Harbor Demo School', title: null },
  { role_key: 'program_lead', label: 'Program lead', name: 'Avery Demo', title: 'Program director' },
]
const options: components['schemas']['CohortUpdateEmailOptions'] = {
  activation_version: 3, archived: false, signers, audience: { students: 12 },
  send_window: { weekdays: ['monday', 'tuesday'], start_minute: 540, end_minute: 720 }, validity_days: 7,
}
const preview: components['schemas']['CohortUpdateEmailPreview'] = {
  preview: {
    subject: 'Room change', body: 'Class meets in room 4.', signature: { name: 'Avery Demo', title: 'Program director' },
    footer: '<p>This is essential class information.</p>', category: 'required_logistics', signer: signers[0],
  },
  audience: { students: 12 }, send_window: options.send_window, send_time: 'school', activation_version: 3, preview_digest: 'digest-1',
}
const status = (fields: Partial<Status>): Status => ({
  state: 'confirmed', consent: true, category: 'required_logistics', signer_role_key: 'school', send_time: 'school', confirmed_by: 'Avery Demo',
  confirmed_at: '2027-03-15T08:30:00Z', cleared_reason: null, counts: null, ...fields,
})

let host: HTMLDivElement
let root: ReturnType<typeof createRoot>
let choice: UpdateEmailChoice
const onChange = (next: UpdateEmailChoice) => { choice = next }
beforeEach(() => {
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
  mocks.user.is_admin = true
  mocks.options.mockResolvedValue({ data: options })
  mocks.preview.mockResolvedValue({ data: preview })
  choice = { request: undefined, problem: 'unset' }
})
afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
  vi.clearAllMocks()
})

const render = (props: Partial<Parameters<typeof UpdateEmailOption>[0]> = {}) => act(async () => root.render(
  <UpdateEmailOption cohortId={9} title="Room change" body="Class meets in room 4." posted={false} scheduling={false}
    disabled={false} onChange={onChange} {...props} />,
))
const checkbox = () => host.querySelector<HTMLInputElement>('input[type="checkbox"]')!
const button = (label: string) => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === label)

it('renders nothing for instructors and asks nothing of the server', async () => {
  mocks.user.is_admin = false
  await render()
  expect(host.innerHTML).toBe('')
  expect(mocks.options).not.toHaveBeenCalled()
  expect(choice).toEqual({ request: undefined, problem: '' })
})

it('renders nothing when the school has cohort email off', async () => {
  mocks.options.mockResolvedValue({ data: null, error: 'Cohort email is off or unavailable', errorCode: 'cohort_email_unavailable', status: 403 })
  await render()
  expect(host.innerHTML).toBe('')
  expect(choice).toEqual({ request: undefined, problem: '' })
})

it('starts unchecked, needs a confirmed preview, and asks again after the words change', async () => {
  await render()
  expect(checkbox().checked).toBe(false)
  expect(host.textContent).toContain('Also email')
  expect(host.textContent).toContain('to 12 learners in this cohort')
  expect(choice).toEqual({ request: undefined, problem: '' })

  await act(async () => checkbox().click())
  expect(choice.problem).toBe('Preview and confirm the email, or turn off “Also email”.')
  await act(async () => button('Preview email')!.click())
  expect(mocks.preview).toHaveBeenCalledWith(9, { title: 'Room change', body: 'Class meets in room 4.', category: 'required_logistics', signer_role_key: 'school' }, expect.anything())
  expect(host.textContent).toContain('Required class information to 12 learners, signed by School · Harbor Demo School.')
  expect(host.textContent).toContain('Mon, Tue')
  await act(async () => button('Confirm email')!.click())
  expect(choice).toEqual({ request: { enabled: true, category: 'required_logistics', signer_role_key: 'school', preview_digest: 'digest-1', activation_version: 3 }, problem: '' })
  expect(host.textContent).toContain('Email confirmed. It’s queued when you post.')

  await render({ body: 'Class meets in room 5.' })
  expect(choice.request).toBeUndefined()
  expect(choice.problem).toBe('Preview and confirm the email, or turn off “Also email”.')
})

it('hides for everyone and staff Updates', async () => {
  await render({ cohortId: null })
  expect(host.innerHTML).toBe('')
  expect(choice).toEqual({ request: undefined, problem: '' })
})

it('while scheduling, sends in each learner’s time zone by default and offers the school’s', async () => {
  mocks.preview.mockImplementation(async (_id, draft) => ({ data: { ...preview, send_time: draft.send_time ?? 'school', preview_digest: `digest-${draft.send_time}` } }))
  await render({ scheduling: true })
  await act(async () => checkbox().click())
  const timing = () => host.querySelectorAll('select')[2] as HTMLSelectElement
  expect(timing().value).toBe('learner_local')
  expect(Array.from(timing().options).map((option) => option.textContent)).toEqual(['In each learner’s time zone', 'In the school’s time zone'])
  await act(async () => button('Preview email')!.click())
  expect(mocks.preview).toHaveBeenLastCalledWith(9, expect.objectContaining({ send_time: 'learner_local' }), expect.anything())
  expect(host.textContent).toContain('after the update posts, Mon, Tue, 9:00 AM–12:00 PM in their own time zone')
  await act(async () => button('Confirm email')!.click())
  expect(choice.request).toEqual({ enabled: true, category: 'required_logistics', signer_role_key: 'school', preview_digest: 'digest-learner_local', activation_version: 3, send_time: 'learner_local' })
  expect(host.textContent).toContain('Email confirmed. It’s queued when the update posts.')

  // Choosing the school's time zone asks for a new preview.
  await act(async () => {
    timing().value = 'school'
    timing().dispatchEvent(new Event('change', { bubbles: true }))
  })
  expect(choice.problem).toBe('Preview and confirm the email, or turn off “Also email”.')
  await act(async () => button('Preview email')!.click())
  expect(mocks.preview).toHaveBeenLastCalledWith(9, expect.objectContaining({ send_time: 'school' }), expect.anything())
  expect(host.textContent).toContain('in the school’s time zone')
  await act(async () => button('Confirm email')!.click())
  expect(choice.request).toEqual({ enabled: true, category: 'required_logistics', signer_role_key: 'school', preview_digest: 'digest-school', activation_version: 3 })
})

it('asks a current admin to confirm again when the confirming admin lost authority before the update posted', async () => {
  await render({ scheduling: true, status: status({ state: 'needs_confirmation', consent: false, confirmed_by: null, cleared_reason: 'authority_lost', send_time: 'learner_local' }) })
  expect(checkbox().checked).toBe(true)
  expect(host.textContent).toContain('Email needs a current admin to confirm it again')
  expect(choice).toEqual({ request: undefined, problem: 'Preview and confirm the email, or turn off “Also email”.' })
  await act(async () => checkbox().click())
  expect(choice).toEqual({ request: { enabled: false }, problem: '' })
})

it('keeps a posted update’s learner-local email time when an admin confirms it again', async () => {
  mocks.preview.mockResolvedValue({ data: { ...preview, send_time: 'learner_local' } })
  await render({ posted: true, status: status({ state: 'needs_confirmation', consent: false, send_time: 'learner_local', counts: { queued: 0, sent: 0, needs_review: 12, not_sent: 0 } }) })
  expect(host.textContent).toContain('Email held · confirm it again to send')
  expect(host.querySelectorAll('select')).toHaveLength(2)
  await act(async () => button('Preview email')!.click())
  expect(mocks.preview).toHaveBeenLastCalledWith(9, expect.objectContaining({ send_time: 'learner_local' }), expect.anything())
  await act(async () => button('Confirm email')!.click())
  expect(choice.request).toMatchObject({ enabled: true, send_time: 'learner_local' })
})

it('keeps a stored confirmation while the words are unchanged and turns it off when unchecked', async () => {
  await render({ status: status({}) })
  expect(checkbox().checked).toBe(true)
  expect(host.textContent).toContain('Email confirmed by Avery Demo · queued when posted')
  expect(choice).toEqual({ request: undefined, problem: '' })
  await act(async () => checkbox().click())
  expect(choice).toEqual({ request: { enabled: false }, problem: '' })
})

it('shows a posted Update’s email and asks to confirm new words again', async () => {
  await render({ posted: true, status: status({ state: 'queued', counts: { queued: 12, sent: 3, needs_review: 0, not_sent: 0 } }) })
  expect(host.textContent).toContain('Email queued · 12 waiting · 3 sent')
  expect(choice).toEqual({ request: undefined, problem: '' })
  await render({ posted: true, body: 'Class meets in room 5.', status: status({ state: 'queued', counts: { queued: 12, sent: 3, needs_review: 0, not_sent: 0 } }) })
  expect(choice.problem).toContain('Preview and confirm the email again, or turn email off.')

  await act(async () => root.unmount())
  root = createRoot(host)
  await render({ posted: true, status: status({ state: 'sent', consent: false, counts: { queued: 0, sent: 12, needs_review: 0, not_sent: 0 } }) })
  expect(host.textContent).toBe('Email sent to 12 learners')
  expect(host.querySelector('input')).toBeNull()
})

it('lets the composer post with the confirmed email', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  mocks.create.mockImplementation(async (data) => ({ data: { announcement: { ...data, id: 31, status: 'published' } as unknown as Announcement }, error: null }))
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={vi.fn()} />
  }
  await act(async () => root.render(<Harness />))
  const post = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Post update')!
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!

  await act(async () => emailBox().click())
  await act(async () => post().click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Preview and confirm the email, or turn off “Also email”.')
  expect(mocks.create).not.toHaveBeenCalled()

  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => post().click())
  expect(mocks.create).toHaveBeenCalledTimes(1)
  expect(mocks.create.mock.calls[0][0]).toMatchObject({
    title: 'Room change', status: 'published',
    cohort_email: { enabled: true, category: 'required_logistics', signer_role_key: 'school', preview_digest: 'digest-1', activation_version: 3 },
  })
})

it('asks for a new preview with the current settings when a save is refused because activation changed', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  mocks.create
    .mockResolvedValueOnce({ data: null, error: 'Cohort email activation changed. Preview the email again.', errorCode: 'activation_changed', status: 409 })
    .mockImplementation(async (data) => ({ data: { announcement: { ...data, id: 31, status: 'published' } as unknown as Announcement }, error: null }))
  mocks.options.mockResolvedValueOnce({ data: options }).mockResolvedValue({ data: { ...options, activation_version: 4 } })
  mocks.preview.mockResolvedValueOnce({ data: preview }).mockResolvedValue({ data: { ...preview, activation_version: 4, preview_digest: 'digest-2' } })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={vi.fn()} />
  }
  await act(async () => root.render(<Harness />))
  const post = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Post update')!
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!

  await act(async () => emailBox().click())
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => post().click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Cohort email activation changed. Preview the email again.')
  expect(mocks.options).toHaveBeenCalledTimes(2)
  expect(emailBox().checked).toBe(true)

  // The stale confirmation is gone: posting again asks for a new preview instead of repeating the refusal.
  await act(async () => post().click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Preview and confirm the email again, or turn off “Also email”.')
  expect(mocks.create).toHaveBeenCalledTimes(1)

  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => post().click())
  expect(mocks.create.mock.calls.map(([data]) => data.cohort_email.activation_version)).toEqual([3, 4])
})

const select = (label: string) => Array.from(host.querySelectorAll('label')).find((item) => item.textContent?.startsWith(label))!.querySelector('select')!
const choose = (label: string, value: string) => act(async () => {
  const element = select(label)
  Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, 'value')!.set!.call(element, value)
  element.dispatchEvent(new Event('change', { bubbles: true }))
})

it('drops a confirmation when the type of email or the signer changes after confirming', async () => {
  await render()
  await act(async () => checkbox().click())
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  expect(choice.request).toMatchObject({ enabled: true, category: 'required_logistics', signer_role_key: 'school' })

  await choose('Type of email', 'optional')
  expect(host.textContent).not.toContain('Email confirmed')
  expect(choice).toEqual({ request: undefined, problem: 'Preview and confirm the email, or turn off “Also email”.' })
  // Changing back does not bring the old confirmation back either.
  await choose('Type of email', 'required_logistics')
  expect(choice.request).toBeUndefined()

  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  expect(choice.request).toMatchObject({ enabled: true, signer_role_key: 'school' })
  await choose('Sign as', 'program_lead')
  expect(host.textContent).not.toContain('Email confirmed')
  expect(choice.request).toBeUndefined()
  expect(choice.problem).toBe('Preview and confirm the email, or turn off “Also email”.')
})

it('asks to confirm a stored confirmation again when its type of email or signer changes', async () => {
  await render({ status: status({}) })
  expect(choice).toEqual({ request: undefined, problem: '' })
  await choose('Type of email', 'optional')
  expect(choice).toEqual({ request: undefined, problem: 'Preview and confirm the email, or turn off “Also email”.' })
  await choose('Type of email', 'required_logistics')
  expect(choice).toEqual({ request: undefined, problem: '' })
  await choose('Sign as', 'program_lead')
  expect(choice.request).toBeUndefined()
  expect(choice.problem).toBe('Preview and confirm the email, or turn off “Also email”.')

  await act(async () => root.unmount())
  root = createRoot(host)
  const queued = status({ state: 'queued', counts: { queued: 12, sent: 0, needs_review: 0, not_sent: 0 } })
  await render({ posted: true, status: queued })
  expect(choice).toEqual({ request: undefined, problem: '' })
  await choose('Type of email', 'optional')
  expect(choice.request).toBeUndefined()
  expect(choice.problem).toContain('Preview and confirm the email again, or turn email off.')
})

it('asks to confirm a held posted Update’s email again instead of saving nothing', async () => {
  const held = status({ state: 'needs_confirmation', consent: false, confirmed_by: null, counts: { queued: 0, sent: 2, needs_review: 10, not_sent: 0 } })
  await render({ posted: true, status: held })
  expect(checkbox().checked).toBe(true)
  expect(choice).toEqual({ request: undefined, problem: 'This update’s email is held. Preview and confirm it again, or turn off “Also email” to stop it.' })
  await act(async () => checkbox().click())
  expect(choice).toEqual({ request: { enabled: false }, problem: '' })
})

it('closes a preview, shown or still loading, when the words change', async () => {
  await render()
  await act(async () => checkbox().click())
  await act(async () => button('Preview email')!.click())
  expect(button('Confirm email')).toBeDefined()
  await render({ body: 'Class meets in room 5.' })
  expect(button('Confirm email')).toBeUndefined()
  expect(host.querySelector('[aria-label="Review the email"]')).toBeNull()
  expect(choice.request).toBeUndefined()

  let finish: (value: { data: typeof preview }) => void = () => {}
  mocks.preview.mockImplementationOnce(() => new Promise((resolve) => { finish = resolve }))
  await act(async () => button('Preview email')!.click())
  expect(button('Preparing preview…')).toBeDefined()
  await render({ body: 'Class meets in room 6.' })
  await act(async () => finish({ data: preview }))
  expect(button('Confirm email')).toBeUndefined()
  expect(button('Preview email')).toBeDefined()
})

it('keeps the email choice and asks for a new confirmation after a confirmed draft’s post is refused', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  const draft = {
    id: 41, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, status: 'draft', pinned: false,
    updated_at: '2027-03-15T08:30:00Z', cohort_email: status({}),
  } as unknown as Announcement
  mocks.update.mockResolvedValue({ data: null, error: 'Confirm the email again, or turn it off, before posting.', errorCode: 'update_email_reconfirm', status: 409 })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" editing={draft} onSaved={vi.fn()} />
  }
  await act(async () => root.render(<Harness />))
  const post = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Post update')!
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!
  expect(emailBox().checked).toBe(true)

  await act(async () => post().click())
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0][1]).not.toHaveProperty('cohort_email')
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Confirm the email again, or turn it off, before posting.')
  expect(mocks.options).toHaveBeenCalledTimes(2)
  expect(emailBox().checked).toBe(true)

  await act(async () => post().click())
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Preview and confirm the email again, or turn off “Also email”.')
})

it('lets the composer schedule an update with its confirmed email', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  mocks.preview.mockImplementation(async (_id, draft) => ({ data: { ...preview, send_time: draft.send_time ?? 'school', preview_digest: 'digest-local' } }))
  mocks.create.mockImplementation(async (data) => ({ data: { announcement: { ...data, id: 32, status: 'draft', scheduled_send_push: data.send_push } as unknown as Announcement }, error: null }))
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9',
      when: 'schedule', schedule_date: '2099-03-16', schedule_hour: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={vi.fn()} />
  }
  await act(async () => root.render(<Harness />))
  const schedule = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Schedule update')!
  await act(async () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!.click())
  await act(async () => schedule().click())
  expect(mocks.create).not.toHaveBeenCalled()
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => schedule().click())
  expect(mocks.create).toHaveBeenCalledTimes(1)
  expect(mocks.create.mock.calls[0][0]).toMatchObject({
    status: 'draft', scheduled_for: expect.any(String),
    cohort_email: { enabled: true, preview_digest: 'digest-local', send_time: 'learner_local' },
  })
})

it('asks to confirm a scheduled update’s stored email again when its send time or type of email changes', async () => {
  await render({ scheduling: true, status: status({ send_time: 'learner_local' }) })
  expect(choice).toEqual({ request: undefined, problem: '' })
  await choose('Send each copy', 'school')
  expect(choice).toEqual({ request: undefined, problem: 'Preview and confirm the email, or turn off “Also email”.' })
  await choose('Send each copy', 'learner_local')
  expect(choice).toEqual({ request: undefined, problem: '' })
  await choose('Type of email', 'optional')
  expect(choice.request).toBeUndefined()
  expect(choice.problem).toBe('Preview and confirm the email, or turn off “Also email”.')
})
