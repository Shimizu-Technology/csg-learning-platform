// @vitest-environment jsdom
import { act, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { components } from '../../../types/api.generated'
import type { Announcement, CohortSummary } from '../../../types/api'

const mocks = vi.hoisted(() => ({
  user: { is_admin: true, is_staff: true } as { is_admin: boolean; is_staff: boolean },
  options: vi.fn(), preview: vi.fn(), create: vi.fn(), update: vi.fn(), get: vi.fn(), confirm: vi.fn(async () => true),
}))
vi.mock('../../../contexts/AuthContext', () => ({ useAuthContext: () => ({ user: mocks.user }) }))
vi.mock('../../../lib/api', () => ({
  api: {
    getCohortUpdateEmail: mocks.options, previewCohortUpdateEmail: mocks.preview,
    createAnnouncement: mocks.create, updateAnnouncement: mocks.update, getAnnouncement: mocks.get,
  },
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
  const scheduledFor = '2099-03-16T09:00:00Z'
  mocks.preview.mockImplementation(async (_id, draft) => ({
    data: { ...preview, send_time: draft.send_time ?? (draft.scheduled_for ? 'learner_local' : 'school'), preview_digest: `digest-${draft.send_time ?? 'default'}-${draft.scheduled_for ?? 'now'}` },
  }))
  await render({ scheduling: true, scheduledFor })
  await act(async () => checkbox().click())
  const timing = () => host.querySelectorAll('select')[2] as HTMLSelectElement
  expect(timing().value).toBe('learner_local')
  expect(Array.from(timing().options).map((option) => option.textContent)).toEqual(['In each learner’s time zone', 'In the school’s time zone'])
  await act(async () => button('Preview email')!.click())
  expect(mocks.preview).toHaveBeenLastCalledWith(9, expect.objectContaining({ send_time: 'learner_local', scheduled_for: scheduledFor }), expect.anything())
  expect(host.textContent).toContain('after the update posts, Mon, Tue, 9:00 AM–12:00 PM in their own time zone')
  await act(async () => button('Confirm email')!.click())
  expect(choice.request).toEqual({
    enabled: true, category: 'required_logistics', signer_role_key: 'school',
    preview_digest: `digest-learner_local-${scheduledFor}`, activation_version: 3, send_time: 'learner_local',
  })
  expect(host.textContent).toContain('Email confirmed. It’s queued when the update posts.')

  // Choosing the school's time zone asks for a new preview and explicitly carries send_time: 'school'.
  await act(async () => {
    timing().value = 'school'
    timing().dispatchEvent(new Event('change', { bubbles: true }))
  })
  expect(choice.problem).toBe('Preview and confirm the email, or turn off “Also email”.')
  await act(async () => button('Preview email')!.click())
  expect(mocks.preview).toHaveBeenLastCalledWith(9, expect.objectContaining({ send_time: 'school', scheduled_for: scheduledFor }), expect.anything())
  expect(host.textContent).toContain('in the school’s time zone')
  await act(async () => button('Confirm email')!.click())
  expect(choice.request).toEqual({
    enabled: true, category: 'required_logistics', signer_role_key: 'school',
    preview_digest: `digest-school-${scheduledFor}`, activation_version: 3, send_time: 'school',
  })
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
  mocks.create.mockImplementation(async (data) => ({
    data: { announcement: { ...data, id: 31, status: 'published', cohort_email: status({ state: 'queued', counts: { queued: 12, sent: 0, needs_review: 0, not_sent: 0 } }) } as unknown as Announcement },
    error: null,
  }))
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
    .mockImplementation(async (data) => ({
      data: { announcement: { ...data, id: 31, status: 'published', cohort_email: status({ state: 'queued', counts: { queued: 12, sent: 0, needs_review: 0, not_sent: 0 } }) } as unknown as Announcement },
      error: null,
    }))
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

it('preserves an explicit opt-out after an uncertain email-enabled create and reconciles on replay', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  const onSaved = vi.fn()
  const queued = status({ state: 'queued', counts: { queued: 12, sent: 0, needs_review: 0, not_sent: 0 } })
  const stopped = status({ state: 'stopped', consent: false, confirmed_by: null, counts: { queued: 0, sent: 0, needs_review: 0, not_sent: 12 } })
  mocks.create
    .mockRejectedValueOnce(new Error('Network error'))
    .mockResolvedValueOnce({
      data: { announcement: { id: 51, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'published', cohort_email: queued } as unknown as Announcement },
      error: null,
    })
  mocks.update.mockResolvedValueOnce({
    data: { announcement: { id: 51, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'published', cohort_email: stopped } as unknown as Announcement },
    error: null,
  })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={onSaved} />
  }
  await act(async () => root.render(<Harness />))
  const post = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Post update')!
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!

  await act(async () => emailBox().click())
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => post().click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Network error')
  expect(onSaved).not.toHaveBeenCalled()

  // Unchecking after the uncertain create emits an explicit opt-out and reconciles the replayed Update via PATCH.
  await act(async () => emailBox().click())
  await act(async () => post().click())
  expect(mocks.create).toHaveBeenCalledTimes(2)
  expect(mocks.create.mock.calls[1][0].cohort_email).toEqual({ enabled: false })
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0]).toEqual([51, expect.objectContaining({ cohort_email: { enabled: false } })])
  expect(onSaved).toHaveBeenCalledWith(expect.objectContaining({ id: 51, cohort_email: stopped }), 'posted')
})

it('shows server refusal instead of reporting success when retrying a lost-response post with Also email enabled', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  const onSaved = vi.fn()
  mocks.create
    .mockRejectedValueOnce(new Error('Network error'))
    .mockResolvedValueOnce({
      data: { announcement: { id: 61, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'published' } as unknown as Announcement },
      error: null,
    })
  mocks.update.mockResolvedValueOnce({
    data: null,
    error: 'This Update was posted without email. Post a new Update to email it.',
    errorCode: 'already_posted',
    status: 422,
  })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={onSaved} />
  }
  await act(async () => root.render(<Harness />))
  const post = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Post update')!
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!

  await act(async () => post().click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Network error')

  await act(async () => emailBox().click())
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => post().click())
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0][1]).toMatchObject({ cohort_email: { enabled: true } })
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('This Update was posted without email. Post a new Update to email it.')
  expect(onSaved).not.toHaveBeenCalled()
})

it.each([
  ['queued', { queued: 12, sent: 0, needs_review: 0, not_sent: 0 }],
  ['needs_confirmation', { queued: 0, sent: 0, needs_review: 12, not_sent: 0 }],
  ['stopped', { queued: 0, sent: 0, needs_review: 0, not_sent: 12 }],
] as const)('keeps an identical-confirmation create replay as a no-op when the email is %s', async (state, counts) => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  const onSaved = vi.fn()
  const savedEmail = status({ state, counts })
  mocks.create
    .mockRejectedValueOnce(new Error('Network error'))
    .mockResolvedValueOnce({
      data: { announcement: { id: 62, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'published', cohort_email: savedEmail } as unknown as Announcement },
      error: null,
    })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={onSaved} />
  }
  await act(async () => root.render(<Harness />))
  const post = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Post update')!
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!

  await act(async () => emailBox().click())
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => post().click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Network error')

  await act(async () => post().click())
  expect(mocks.update).not.toHaveBeenCalled()
  expect(onSaved).toHaveBeenCalledWith(expect.objectContaining({ id: 62, cohort_email: savedEmail }), 'posted')
})

it('reconciles email-only changes on a replayed draft while keeping unchanged draft replays as no-ops', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  const onSaved = vi.fn()
  const confirmed = status({ state: 'confirmed', consent: true })
  mocks.create
    .mockRejectedValueOnce(new Error('Network error'))
    .mockResolvedValueOnce({
      data: { announcement: { id: 71, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'draft', scheduled_for: null } as unknown as Announcement },
      error: null,
    })
    .mockRejectedValueOnce(new Error('Network error'))
    .mockResolvedValueOnce({
      data: { announcement: { id: 72, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'draft', scheduled_for: null, cohort_email: confirmed } as unknown as Announcement },
      error: null,
    })
  mocks.update.mockResolvedValueOnce({
    data: { announcement: { id: 71, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'draft', scheduled_for: null, cohort_email: confirmed } as unknown as Announcement },
    error: null,
  })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={onSaved} />
  }
  await act(async () => root.render(<Harness />))
  const saveDraft = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Save draft')!
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!

  // Draft without email commits (response lost), then admin confirms email and saves draft again.
  await act(async () => saveDraft().click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Network error')

  await act(async () => emailBox().click())
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => saveDraft().click())
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0]).toEqual([71, expect.objectContaining({ status: 'draft', cohort_email: expect.objectContaining({ enabled: true }) })])
  expect(onSaved).toHaveBeenCalledWith(expect.objectContaining({ id: 71, cohort_email: confirmed }), 'draft')

  // Unchanged draft replay with matching confirmation stays a no-op (no PATCH).
  await act(async () => saveDraft().click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Network error')
  await act(async () => saveDraft().click())
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(onSaved).toHaveBeenLastCalledWith(expect.objectContaining({ id: 72, cohort_email: confirmed }), 'draft')
})

it.each(['Save draft', 'Post update'])('keeps the new cohort email confirmation after a lost draft save (%s)', async (action) => {
  const initial = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  const next = { id: 10, name: 'Second demo cohort', enrolled_count: 12 } as CohortSummary
  const onSaved = vi.fn()
  const draft = {
    id: 73, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: initial.id,
    pinned: false, status: 'draft', scheduled_for: null, cohort_email: status({}),
  } as unknown as Announcement
  const nextStatus = action === 'Post update' ? 'published' : 'draft'
  mocks.create.mockRejectedValueOnce(new Error('Network error')).mockResolvedValueOnce({ data: { announcement: draft }, error: null })
  mocks.update.mockResolvedValueOnce({
    data: { announcement: { ...draft, cohort_id: next.id, status: nextStatus } }, error: null,
  })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: draft.title!, body: draft.body!, cohort_id: String(initial.id) })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[initial, next]} contextCohort={initial}
      defaultCohortId={String(initial.id)} onSaved={onSaved} />
  }
  await act(async () => root.render(<Harness />))
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!
  await act(async () => emailBox().click())
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => button('Save draft')!.click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Network error')

  const cohortPicker = host.querySelector<HTMLSelectElement>('select[aria-label="Cohort for this update"]')!
  await act(async () => {
    cohortPicker.value = String(next.id)
    cohortPicker.dispatchEvent(new Event('change', { bubbles: true }))
  })
  expect(emailBox().checked).toBe(true)
  mocks.preview.mockResolvedValueOnce({ data: { ...preview, preview_digest: 'second-cohort-digest' } })
  await act(async () => button('Preview email')!.click())
  expect(mocks.preview).toHaveBeenLastCalledWith(next.id, expect.anything(), expect.anything())
  await act(async () => button('Confirm email')!.click())
  await act(async () => button(action)!.click())

  expect(mocks.create.mock.calls[0][0].client_request_id).toEqual(mocks.create.mock.calls[1][0].client_request_id)
  expect(mocks.update).toHaveBeenCalledExactlyOnceWith(draft.id, expect.objectContaining({
    status: nextStatus, cohort_id: next.id, cohort_email: expect.objectContaining({
      enabled: true, preview_digest: 'second-cohort-digest',
    }),
  }))
  expect(onSaved).toHaveBeenCalledWith(expect.objectContaining({ id: draft.id, cohort_id: next.id }), action === 'Post update' ? 'posted' : 'draft')
})

it('refreshes email status on update_email_closed and allows an ordinary in-app edit once email finished', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  const onSaved = vi.fn()
  const queued = status({ state: 'queued', counts: { queued: 1, sent: 11, needs_review: 0, not_sent: 0 } })
  const finished = status({ state: 'sent', consent: false, confirmed_by: null, counts: { queued: 0, sent: 12, needs_review: 0, not_sent: 0 } })
  const editing = {
    id: 81, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, status: 'published', pinned: false,
    updated_at: '2027-03-15T08:30:00Z', cohort_email: queued,
  } as unknown as Announcement
  mocks.update
    .mockResolvedValueOnce({ data: null, error: 'No copy of this Update’s email is still waiting to go out.', errorCode: 'update_email_closed', status: 422 })
    .mockResolvedValueOnce({ data: { announcement: { ...editing, body: 'Class meets in room 5.', cohort_email: finished } }, error: null })
  mocks.get.mockResolvedValueOnce({ data: { announcement: { ...editing, cohort_email: finished } }, error: null })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 5.', cohort_id: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" editing={editing} onSaved={onSaved} />
  }
  await act(async () => root.render(<Harness />))
  const save = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Save changes')!

  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => save().click())
  expect(mocks.get).toHaveBeenCalledWith(81)
  expect(host.querySelector('[data-testid="update-email-status"]')?.textContent).toBe('Email sent to 12 learners')
  expect(host.querySelector('[data-testid="update-email-option"]')).toBeNull()

  // Saving again now sends the ordinary in-app edit without cohort_email.
  await act(async () => save().click())
  expect(mocks.update).toHaveBeenCalledTimes(2)
  expect(mocks.update.mock.calls[1][1]).not.toHaveProperty('cohort_email')
  expect(onSaved).toHaveBeenCalledWith(expect.objectContaining({ id: 81, body: 'Class meets in room 5.' }), 'edited')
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

it('offers a Retry button when email settings fail to load and preserves the update text', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  mocks.options
    .mockResolvedValueOnce({ data: null, error: 'Temporary network error', status: 503 })
    .mockResolvedValueOnce({ data: options, error: null })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={vi.fn()} />
  }
  await act(async () => root.render(<Harness />))
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!
  expect(host.querySelector('[role="alert"]')!.textContent).toContain('Temporary network error')
  expect(emailBox().disabled).toBe(true)

  await act(async () => button('Retry')!.click())
  expect(mocks.options).toHaveBeenCalledTimes(2)
  expect(emailBox().disabled).toBe(false)
  expect(host.querySelector<HTMLInputElement>('input[value="Room change"]')).not.toBeNull()
})

it('reconciles a changed send_time on a replayed scheduled draft create', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  const onSaved = vi.fn()
  const savedLocal = status({ state: 'confirmed', consent: true, send_time: 'learner_local' })
  const savedSchool = status({ state: 'confirmed', consent: true, send_time: 'school' })
  mocks.preview.mockImplementation(async (_id, draft) => ({
    data: { ...preview, send_time: draft.send_time ?? 'school', preview_digest: `digest-${draft.send_time ?? 'school'}` },
  }))
  mocks.create
    .mockRejectedValueOnce(new Error('Network error'))
    .mockResolvedValueOnce({
      data: { announcement: { id: 91, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'draft', scheduled_for: '2099-03-16T09:00:00Z', scheduled_send_push: true, cohort_email: savedLocal } as unknown as Announcement },
      error: null,
    })
  mocks.update.mockResolvedValueOnce({
    data: { announcement: { id: 91, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'draft', scheduled_for: '2099-03-16T09:00:00Z', scheduled_send_push: true, cohort_email: savedSchool } as unknown as Announcement },
    error: null,
  })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9',
      when: 'schedule', schedule_date: '2099-03-16', schedule_hour: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={onSaved} />
  }
  await act(async () => root.render(<Harness />))
  const schedule = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Schedule update')!
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!

  await act(async () => emailBox().click())
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => schedule().click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Network error')

  // Switch send_time to school window and retry: replay reconciles via PATCH.
  const sendTimeSelect = Array.from(host.querySelectorAll('label')).find((label) => label.textContent?.includes('Send each copy'))!.querySelector('select')!
  await act(async () => {
    sendTimeSelect.value = 'school'
    sendTimeSelect.dispatchEvent(new Event('change', { bubbles: true }))
  })
  await act(async () => button('Preview email')!.click())
  await act(async () => button('Confirm email')!.click())
  await act(async () => schedule().click())
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0][1]).toMatchObject({ cohort_email: { enabled: true, send_time: 'school', preview_digest: 'digest-school' } })
  expect(onSaved).toHaveBeenCalledWith(expect.objectContaining({ id: 91, cohort_email: savedSchool }), 'scheduled')
})

it('asks to confirm a scheduled update’s stored email again when its send time, schedule instant, or type of email changes, and when switching to Post now', async () => {
  await render({ scheduling: true, scheduledFor: '2099-03-16T09:00:00Z', status: status({ send_time: 'school' }) })
  expect(choice).toEqual({ request: undefined, problem: '' })

  // Equivalent timestamp in another offset keeps the stored confirmation.
  await render({ scheduling: true, scheduledFor: '2099-03-16T19:00:00+10:00', status: status({ send_time: 'school' }) })
  expect(choice).toEqual({ request: undefined, problem: '' })

  // Changing the scheduled instant requires a fresh confirmation.
  await render({ scheduling: true, scheduledFor: '2099-03-16T10:00:00Z', status: status({ send_time: 'school' }) })
  expect(choice).toEqual({ request: undefined, problem: 'Preview and confirm the email, or turn off “Also email”.' })

  // Returning to the original instant restores the stored confirmation.
  await render({ scheduling: true, scheduledFor: '2099-03-16T09:00:00Z', status: status({ send_time: 'school' }) })
  expect(choice).toEqual({ request: undefined, problem: '' })

  // Switching from confirmed scheduled school-time to Post now requires a fresh confirmation.
  await render({ scheduling: false, scheduledFor: null, status: status({ send_time: 'school' }) })
  expect(choice).toEqual({ request: undefined, problem: 'Preview and confirm the email, or turn off “Also email”.' })

  // Returning to scheduled, changing send_time or category also requires fresh confirmation.
  await render({ scheduling: true, scheduledFor: '2099-03-16T09:00:00Z', status: status({ send_time: 'school' }) })
  expect(choice).toEqual({ request: undefined, problem: '' })
  await choose('Send each copy', 'learner_local')
  expect(choice).toEqual({ request: undefined, problem: 'Preview and confirm the email, or turn off “Also email”.' })
  await choose('Send each copy', 'school')
  expect(choice).toEqual({ request: undefined, problem: '' })
  await choose('Type of email', 'optional')
  expect(choice.request).toBeUndefined()
  expect(choice.problem).toBe('Preview and confirm the email, or turn off “Also email”.')
})

it('reconciles a rescheduled create replay with the new time-bound email confirmation', async () => {
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  const onSaved = vi.fn()
  const savedLocal = status({ state: 'confirmed', consent: true, send_time: 'learner_local' })
  mocks.preview.mockImplementation(async (_id, draft) => ({
    data: { ...preview, send_time: draft.send_time ?? 'learner_local', preview_digest: `digest-${draft.scheduled_for}` },
  }))
  mocks.create
    .mockRejectedValueOnce(new Error('Network error'))
    .mockResolvedValueOnce({
      data: { announcement: { id: 92, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'draft', scheduled_for: '2099-03-16T09:00:00+10:00', scheduled_send_push: true, cohort_email: savedLocal } as unknown as Announcement },
      error: null,
    })
  mocks.update.mockResolvedValueOnce({
    data: { announcement: { id: 92, title: 'Room change', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9, pinned: false, status: 'draft', scheduled_for: '2099-03-16T10:00:00+10:00', scheduled_send_push: true, cohort_email: savedLocal } as unknown as Announcement },
    error: null,
  })
  function Harness() {
    const [form, setForm] = useState<UpdateForm>({ ...EMPTY_UPDATE_FORM, title: 'Room change', body: 'Class meets in room 4.', cohort_id: '9',
      when: 'schedule', schedule_date: '2099-03-16', schedule_hour: '9' })
    return <UpdateComposer form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={onSaved} />
  }
  await act(async () => root.render(<Harness />))
  const schedule = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Schedule update')!
  const emailBox = () => host.querySelector<HTMLInputElement>('[data-testid="update-email-option"] input[type="checkbox"]')!

  await act(async () => emailBox().click())
  await act(async () => button('Preview email')!.click())
  const firstScheduledFor = mocks.preview.mock.calls.at(-1)![1].scheduled_for
  await act(async () => button('Confirm email')!.click())
  await act(async () => schedule().click())
  expect(host.querySelector('[role="alert"]')!.textContent).toBe('Network error')

  // Change hour to 10:00, re-preview and re-confirm, then retry: replay reconciles with the new time-bound confirmation.
  const hourSelect = Array.from(host.querySelectorAll('label')).find((label) => label.textContent?.startsWith('Time ('))!.querySelector('select')!
  await act(async () => {
    hourSelect.value = '10'
    hourSelect.dispatchEvent(new Event('change', { bubbles: true }))
  })
  await act(async () => button('Preview email')!.click())
  const newScheduledFor = mocks.preview.mock.calls.at(-1)![1].scheduled_for
  expect(newScheduledFor).not.toBe(firstScheduledFor)
  expect(Date.parse(newScheduledFor) - Date.parse(firstScheduledFor)).toBe(3_600_000)
  await act(async () => button('Confirm email')!.click())
  await act(async () => schedule().click())
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0][1]).toMatchObject({
    scheduled_for: newScheduledFor,
    cohort_email: { enabled: true, preview_digest: `digest-${newScheduledFor}`, send_time: 'learner_local' },
  })
  expect(onSaved).toHaveBeenCalledWith(expect.objectContaining({ id: 92 }), 'scheduled')
})

it('preserves exact off-hour and sub-millisecond instants when schedule controls are unchanged, and requires confirmation on explicit changes', async () => {
  const { formFromUpdate } = await import('../../../pages/shared/UpdateComposer')
  const cohort = { id: 9, name: 'Demo cohort', enrolled_count: 12 } as CohortSummary
  const onSaved = vi.fn()
  const savedLocal = status({ state: 'confirmed', consent: true, send_time: 'learner_local' })
  mocks.preview.mockImplementation(async (_id, draft) => ({
    data: { ...preview, send_time: draft.send_time ?? 'learner_local', preview_digest: `digest-${draft.scheduled_for ?? 'now'}` },
  }))
  mocks.update.mockImplementation(async (id, data) => ({
    data: { announcement: { id, ...data, cohort_email: savedLocal } as unknown as Announcement },
    error: null,
  }))

  // 1. Off-hour API-created draft (09:20+10:00 -> displayed as 10:00+10:00).
  const offHourDraft = {
    id: 93, title: 'Off-hour update', body: 'Class meets in room 4.', audience: 'cohort', cohort_id: 9,
    pinned: false, status: 'draft', scheduled_for: '2099-03-16T09:20:00+10:00', schedule_time_zone: 'Australia/Brisbane',
    scheduled_send_push: true, updated_at: '2099-03-15T00:00:00Z', cohort_email: savedLocal,
  } as unknown as Announcement
  function OffHourHarness() {
    const [form, setForm] = useState<UpdateForm>(() => formFromUpdate(offHourDraft))
    return <UpdateComposer editing={offHourDraft} form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={onSaved} />
  }
  await act(async () => root.render(<OffHourHarness />))
  const saveSchedule = () => Array.from(host.querySelectorAll('button')).find((item) => item.textContent === 'Save schedule')!
  const hourSelect = () => Array.from(host.querySelectorAll('label')).find((label) => label.textContent?.startsWith('Time ('))!.querySelector('select')!

  expect(hourSelect().value).toBe('10')
  expect(host.textContent).not.toContain('Saving will reschedule this update to the hourly time above.')
  // The original minute has passed, but this draft is still waiting for the next hourly run.
  const clock = vi.spyOn(Date, 'now').mockReturnValue(Date.parse('2099-03-16T09:40:00+10:00'))
  try {
    await act(async () => saveSchedule().click())
  } finally {
    clock.mockRestore()
  }
  expect(mocks.preview).not.toHaveBeenCalled()
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0][1].scheduled_for).toBe('2099-03-16T09:20:00+10:00')
  expect(mocks.update.mock.calls[0][1].cohort_email).toBeUndefined()

  // 2. Explicit time edit (10:00 -> 11:00) builds the new hourly instant and requires fresh confirmation.
  mocks.update.mockClear()
  await act(async () => {
    hourSelect().value = '11'
    hourSelect().dispatchEvent(new Event('change', { bubbles: true }))
  })
  expect(host.textContent).toContain('Saving will reschedule this update to the hourly time above.')
  await act(async () => saveSchedule().click())
  expect(mocks.update).not.toHaveBeenCalled()
  await act(async () => button('Preview email')!.click())
  const editedIso = mocks.preview.mock.calls.at(-1)![1].scheduled_for
  expect(Date.parse(editedIso)).toBe(Date.parse('2099-03-16T11:00:00+10:00'))
  await act(async () => button('Confirm email')!.click())
  await act(async () => saveSchedule().click())
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0][1]).toMatchObject({
    scheduled_for: editedIso,
    cohort_email: { enabled: true, preview_digest: `digest-${editedIso}`, send_time: 'learner_local' },
  })

  // 3. Sub-millisecond API-created confirmed draft preserves exact microseconds on untouched save,
  //    while switching to Post now still requires fresh confirmation.
  mocks.update.mockClear()
  mocks.preview.mockClear()
  const microDraft = {
    ...offHourDraft, id: 94, scheduled_for: '2099-03-16T10:00:00.000400Z', schedule_time_zone: 'UTC',
  } as unknown as Announcement
  function MicroHarness() {
    const [form, setForm] = useState<UpdateForm>(() => formFromUpdate(microDraft))
    return <UpdateComposer editing={microDraft} form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={onSaved} />
  }
  await act(async () => root.render(<MicroHarness />))
  expect(hourSelect().value).toBe('11')
  await act(async () => saveSchedule().click())
  expect(mocks.preview).not.toHaveBeenCalled()
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0][1].scheduled_for).toBe('2099-03-16T10:00:00.000400Z')
  expect(mocks.update.mock.calls[0][1].cohort_email).toBeUndefined()

  mocks.update.mockClear()
  await act(async () => button('Post now')!.click())
  await act(async () => button('Post update')!.click())
  expect(mocks.update).not.toHaveBeenCalled()
  expect(host.querySelector('[role="alert"]')!.textContent).toContain('Preview and confirm the email')

  // 4. Normalized equal on-hour instant (UTC 'Z' vs '+10:00') preserves confirmation on untouched save without extra preview.
  mocks.update.mockClear()
  mocks.preview.mockClear()
  const equalOffsetDraft = {
    ...offHourDraft, id: 95, scheduled_for: '2099-03-16T00:00:00Z', // 10:00+10:00 in Australia/Brisbane
  } as unknown as Announcement
  function EqualOffsetHarness() {
    const [form, setForm] = useState<UpdateForm>(() => formFromUpdate(equalOffsetDraft))
    return <UpdateComposer editing={equalOffsetDraft} form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={onSaved} />
  }
  await act(async () => root.render(<EqualOffsetHarness />))
  expect(host.textContent).not.toContain('Saving will reschedule this update to the hourly time above.')
  await act(async () => saveSchedule().click())
  expect(mocks.preview).not.toHaveBeenCalled()
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0][1].scheduled_for).toBe('2099-03-16T00:00:00Z')
  expect(mocks.update.mock.calls[0][1].cohort_email).toBeUndefined()

  // 5. Off-hour draft without confirmed email preserves its exact stored instant on untouched save.
  mocks.update.mockClear()
  const noEmailOffHourDraft = {
    ...offHourDraft, id: 96, cohort_email: undefined,
  } as unknown as Announcement
  function NoEmailHarness() {
    const [form, setForm] = useState<UpdateForm>(() => formFromUpdate(noEmailOffHourDraft))
    return <UpdateComposer editing={noEmailOffHourDraft} form={form} setForm={setForm} cohorts={[cohort]} contextCohort={cohort} defaultCohortId="9" onSaved={onSaved} />
  }
  await act(async () => root.render(<NoEmailHarness />))
  await act(async () => saveSchedule().click())
  expect(mocks.update).toHaveBeenCalledTimes(1)
  expect(mocks.update.mock.calls[0][1].scheduled_for).toBe('2099-03-16T09:20:00+10:00')
  expect(mocks.update.mock.calls[0][1].cohort_email).toBeUndefined()
})
