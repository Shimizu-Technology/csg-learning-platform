// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { api } from '../../../lib/api'
import { CohortEmailOptionsEditor } from './CohortEmailOptionsEditor'
import { CohortEmailSetupPanel } from './CohortEmailSetupPanel'
import type { EmailConfiguration } from './configurationFields'

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const draft: EmailConfiguration = {
  phase_bindings: { live: { label: 'Live' } },
  class_schedule_override: null,
  approved_resource_links: [],
  field_alias_bindings: {},
  sequence_overrides: { mode: 'inherit', entries: [], omitted_keys: [] },
  send_window_override: {},
  updated_at: null,
  school_time_zone: 'America/Chicago',
  inherited_send_window: { weekdays: ['monday'], start_minute: 540, end_minute: 600 },
  validation_errors: [],
  resolved_phases: {},
  templates: [],
  modules: [],
  sessions: [],
  roles: {},
}
const savedAt = '2026-12-04T00:00:00.000000Z'
let host: HTMLDivElement
let root: Root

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

function control<T extends HTMLInputElement | HTMLSelectElement>(name: string) {
  const label = [...host.querySelectorAll('label')].find((element) => (
    element.firstElementChild?.matches('span') ? element.firstElementChild.textContent : element.textContent?.trim()
  ) === name)
  return label!.control as T
}

async function select(name: string, value: string) {
  await act(async () => {
    const field = control<HTMLSelectElement>(name)
    field.value = value
    field.dispatchEvent(new Event('change', { bubbles: true }))
  })
}

async function type(field: HTMLInputElement, value: string) {
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(field, value)
    field.dispatchEvent(new Event('input', { bubbles: true }))
  })
}

function button(name: string) {
  return [...host.querySelectorAll('button')].find((element) => (
    element.getAttribute('aria-label') ?? element.textContent?.trim()
  ) === name)!
}

async function openDraft(data: EmailConfiguration = draft, responseFields: Partial<EmailConfiguration> = {}) {
  vi.spyOn(api, 'getCohortEmailConfiguration').mockResolvedValue({ data, error: null })
  vi.spyOn(api, 'getCohortEmailRoleAssignments').mockResolvedValue({ data: { revision: 'initial', roles: [], staff: [] }, error: null })
  const save = vi.spyOn(api, 'saveCohortEmailConfiguration').mockImplementation(async (_id, { cohort_email_configuration }) => ({
    data: { ...data, ...cohort_email_configuration, updated_at: savedAt, ...responseFields },
    error: null,
  }))
  await act(async () => root.render(<CohortEmailSetupPanel cohortId={17} canEdit />))
  return save
}

it('shows an inherited phase alias without pinning it on save and supports an explicit no-binding override', async () => {
  const save = await openDraft({
    ...draft,
    inherited_phase_alias_bindings: { live_start_date: 'live', live_class_link: 'live' },
    field_alias_bindings: { live_class_link: null },
  })
  const start = control<HTMLSelectElement>('Live class start date')
  const link = control<HTMLSelectElement>('Live class link')
  expect(start.selectedOptions[0].textContent).toBe('Live (inherited)')
  expect(link.selectedOptions[0].textContent).toBe('No binding')

  await select('Start date', 'cohort_start')
  await act(async () => button('Save draft').click())
  expect(save.mock.calls[0][1].cohort_email_configuration.field_alias_bindings).toEqual({ live_class_link: null })
  expect(start.selectedOptions[0].textContent).toBe('Live (inherited)')

  await select('Live class start date', '')
  await act(async () => button('Save draft').click())
  expect(save.mock.calls[1][1].cohort_email_configuration.field_alias_bindings).toEqual({ live_class_link: null, live_start_date: null })
  expect(start.selectedOptions[0].textContent).toBe('No binding')
})

it('keeps a dirty draft after a stale save until the admin loads the saved setup', async () => {
  const save = await openDraft({ ...draft, updated_at: savedAt })
  await select('Start date', 'date')
  const savedSetup: EmailConfiguration = {
    ...draft, updated_at: '2026-12-05T00:00:00.000000Z',
    phase_bindings: { live: { label: 'Live', start_anchor: { kind: 'cohort_start' } } },
  }
  vi.mocked(api.getCohortEmailConfiguration).mockResolvedValue({ data: savedSetup, error: null })
  await act(async () => root.render(<CohortEmailSetupPanel cohortId={17} canEdit refreshKey={1} />))
  save.mockResolvedValueOnce({ data: null, error: 'The draft changed.', status: 409, errorCode: 'stale_resource' })
  await act(async () => button('Save draft').click())

  expect(control<HTMLSelectElement>('Start date').value).toBe('date')
  expect(button('Save draft').disabled).toBe(true)
  expect(host.textContent).toContain('discard your unsaved edits')

  await act(async () => button('Load saved setup').click())
  expect(control<HTMLSelectElement>('Start date').value).toBe('cohort_start')
  expect(button('Load saved setup')).toBeUndefined()
  expect(host.querySelector('[role="alert"]')).toBeNull()
})

it.each([false, true])('retries a failed setup refresh and preserves any local edits (dirty=%s)', async (dirty) => {
  await openDraft({ ...draft, updated_at: savedAt })
  if (dirty) await select('Start date', 'date')
  vi.mocked(api.getCohortEmailConfiguration)
    .mockResolvedValueOnce({ data: null, error: 'Setup could not be refreshed.' })
    .mockResolvedValueOnce({ data: {
      ...draft, updated_at: '2026-12-05T00:00:00.000000Z',
      phase_bindings: { live: { label: 'Live', start_anchor: { kind: 'cohort_start' } } },
    }, error: null })
  await act(async () => root.render(<CohortEmailSetupPanel cohortId={17} canEdit refreshKey={1} />))
  expect(host.querySelector('[role="alert"]')?.textContent).toBe('Setup could not be refreshed.')

  await act(async () => button('Retry').click())
  expect(host.querySelector('[role="alert"]')).toBeNull()
  expect(control<HTMLSelectElement>('Start date').value).toBe(dirty ? 'date' : 'cohort_start')
})

it.each([
  ['date', 'date'],
  ['module_start', 'module_id'],
  ['module_end', 'module_id'],
] as const)('saves an incomplete %s anchor and shows its setup error', async (kind, valueKey) => {
  const message = 'Choose a date that can be resolved for Live.'
  const save = await openDraft(draft, {
    validation_errors: [{ path: 'phase_bindings.live.start_anchor', code: 'unresolved_anchor', message }],
  })

  await select('Start date', kind)
  await act(async () => button('Save draft').click())

  expect(save).toHaveBeenCalledExactlyOnceWith(17, expect.objectContaining({
    cohort_email_configuration: expect.objectContaining({
      phase_bindings: { live: { label: 'Live', start_anchor: { kind, [valueKey]: null } } },
    }),
  }))
  expect(control<HTMLSelectElement>('Start date').value).toBe(kind)
  expect(host.textContent).toContain('Draft saved with setup errors.')
  expect(host.querySelector('[role="status"] li')?.textContent).toBe(message)
  expect(button('Save draft').disabled).toBe(true)
})

it('adds, replaces and omits entries while keeping inherited entry keys stable', async () => {
  const templates = ['welcome', 'reminder', 'replacement', 'follow-up'].map((key, index) => ({
    id: index + 1, template_key: key, name: key, version: 1, cohort_id: null, archived_at: null,
    selectable: true, variants: [], recipient_local_send_window: true,
  }))
  const entry = (key: string, template: typeof templates[number]) => ({
    key, template_key: template.template_key, template_version_id: template.id, variant_overrides: {},
  })
  const save = await openDraft({
    ...draft, templates,
    sequence_overrides: {
      mode: 'inherit', entries: [entry('first', templates[0]), entry('omit-me', templates[1])], omitted_keys: [],
    },
  })

  // The version leads each option so a narrow native select never hides it, and the full name shows below.
  expect(Array.from(control<HTMLSelectElement>('Email 1').options, (option) => option.textContent)).toEqual(['v1 · welcome', 'v1 · reminder', 'v1 · replacement', 'v1 · follow-up'])
  expect(host.textContent).toContain('welcome · Version 1 · Recipient’s local time')
  await select('Email 1', '3')
  await act(async () => button('Omit email 2').click())
  await select('Template to add', '4')
  await act(async () => button('Add email').click())
  await act(async () => button('Save draft').click())

  expect(save.mock.calls[0][1].cohort_email_configuration.sequence_overrides).toEqual({
    mode: 'inherit', entries: [entry('first', templates[2]), entry('follow-up', templates[3])], omitted_keys: ['omit-me'],
  })
  expect(host.textContent).toContain('Draft saved.')
})

it('keeps invalid and cleared day counts out of the saved number field', async () => {
  const save = await openDraft()
  await select('Start date', 'offset')
  const days = control<HTMLInputElement>('Days before (−) or after (+)')

  await type(days, '1.5')
  expect(days.value).toBe('')
  const valueAsNumber = vi.spyOn(days, 'valueAsNumber', 'get').mockReturnValue(Number.NaN)
  await type(days, '2')
  expect(days.value).toBe('')
  valueAsNumber.mockRestore()
  await type(days, '4')
  expect(days.value).toBe('4')
  await type(days, '')
  await act(async () => button('Save draft').click())

  expect(save.mock.calls[0][1].cohort_email_configuration.phase_bindings?.live.start_anchor).toEqual({
    kind: 'offset', relative_to: 'cohort_start', days: null,
  })
  expect(control<HTMLInputElement>('Days before (−) or after (+)').value).toBe('')
})

it('keeps a malformed time out of the draft', async () => {
  const onChange = vi.fn()
  const window = draft.inherited_send_window
  await act(async () => root.render(<CohortEmailOptionsEditor draft={{ ...draft, send_window_override: window }} onChange={onChange} />))
  const from = control<HTMLInputElement>('From')
  // Bypass native sanitization to exercise a malformed value reaching the parser.
  from.type = 'text'
  await type(from, '09:invalid')
  expect(onChange).toHaveBeenLastCalledWith({ send_window_override: { ...window, start_minute: undefined } })
})

it('saves a resource with only its selected audience', async () => {
  const save = await openDraft()
  await act(async () => button('Add resource').click())
  await type(control('Resource name'), 'Handbook')
  await type(control('Resource URL'), 'https://example.test/handbook')
  await act(async () => control<HTMLInputElement>('Staff').click())
  await act(async () => button('Save draft').click())

  expect(save.mock.calls[0][1].cohort_email_configuration.approved_resource_links).toEqual([{
    key: expect.any(String), label: 'Handbook', url: 'https://example.test/handbook', allowed_audiences: ['staff'],
  }])
  expect(control<HTMLInputElement>('Staff').checked).toBe(true)
  expect(control<HTMLInputElement>('Students').checked).toBe(false)
  expect(control<HTMLInputElement>('Pending students').checked).toBe(false)
})

it('previews a staff signature, saves it separately from the draft, and removes its mapping', async () => {
  const person = { id: 42, name: 'Demo Instructor' }
  const unmapped = {
    role_key: 'program_lead', label: 'Program lead', default_title: 'Learning lead',
    staff_user_id: null, title_override: null, signature: null,
    issue: { code: 'unmapped_signer' as const, message: 'Choose a signer for Program lead.' },
  }
  const school = {
    role_key: 'school', label: 'School', default_title: 'Learning team',
    staff_user_id: null, title_override: null, signature: { name: 'Example School', title: 'Learning team' },
    issue: null,
  }
  const initial = { revision: 'initial', roles: [unmapped, school], staff: [person] }
  const mapped = {
    ...unmapped, staff_user_id: person.id, title_override: 'Program director',
    signature: { name: person.name, title: 'Program director' }, issue: null,
  }
  vi.spyOn(api, 'getCohortEmailConfiguration').mockResolvedValue({ data: draft, error: null })
  vi.spyOn(api, 'getCohortEmailRoleAssignments').mockResolvedValue({ data: initial, error: null })
  const save = vi.spyOn(api, 'saveCohortEmailRoleAssignments')
    .mockResolvedValueOnce({ data: { ...initial, revision: 'mapped', roles: [mapped, school] }, error: null })
    .mockResolvedValueOnce({ data: initial, error: null })
  await act(async () => root.render(<MemoryRouter><CohortEmailSetupPanel cohortId={17} canEdit /></MemoryRouter>))

  expect(host.textContent).toContain('Example School')
  expect(host.textContent).toContain(unmapped.issue.message)
  expect(button('Save signers').disabled).toBe(true)
  await select('Program lead', String(person.id))
  const titleInput = host.querySelector<HTMLInputElement>('[aria-label="Program lead signature title"]')!
  await type(titleInput, 'Program director')
  expect(host.textContent).toContain(person.name)
  expect(host.textContent).toContain('Program director')
  await act(async () => button('Save signers').click())
  expect(save).toHaveBeenNthCalledWith(1, 17, {
    revision: 'initial',
    assignments: { program_lead: { staff_user_id: person.id, title_override: 'Program director' } },
  })
  expect(host.textContent).toContain('Signers saved.')
  await select('Program lead', '')
  await act(async () => button('Save signers').click())
  expect(save).toHaveBeenNthCalledWith(2, 17, { revision: 'mapped', assignments: { program_lead: null } })
  expect(host.textContent).toContain(unmapped.issue.message)
})

it('highlights an unavailable signer and preserves the draft when the signer revision is stale', async () => {
  const error = "This cohort's signer setup changed after this screen was opened. Refresh the latest version before saving."
  const unavailable = 'Choose a current staff member for Mentor.'
  const initial = {
    revision: 'loaded',
    roles: [{
      role_key: 'mentor', label: 'Mentor', default_title: null, staff_user_id: 41,
      title_override: null, signature: null, issue: { code: 'unavailable_signer' as const, message: unavailable },
    }],
    staff: [{ id: 42, name: 'Demo Instructor' }],
  }
  vi.spyOn(api, 'getCohortEmailConfiguration').mockResolvedValue({ data: draft, error: null })
  vi.spyOn(api, 'getCohortEmailRoleAssignments').mockResolvedValue({ data: initial, error: null })
  const save = vi.spyOn(api, 'saveCohortEmailRoleAssignments')
    .mockResolvedValue({ data: null, error, errorCode: 'stale_resource', status: 409 })
  await act(async () => root.render(<MemoryRouter><CohortEmailSetupPanel cohortId={17} canEdit /></MemoryRouter>))

  const issue = Array.from(host.querySelectorAll('p')).find((paragraph) => paragraph.textContent === unavailable)
  expect(issue?.classList.contains('text-danger-ink')).toBe(true)
  expect(Array.from(control<HTMLSelectElement>('Mentor').options).map((option) => [option.value, option.disabled]))
    .toEqual([['', false], ['41', true], ['42', false]])

  await select('Mentor', '42')
  await act(async () => button('Save signers').click())
  expect(save).toHaveBeenCalledWith(17, { revision: 'loaded', assignments: { mentor: { staff_user_id: 42, title_override: null } } })
  expect(host.querySelector('[role="alert"]')?.textContent).toBe(error)
  expect(control<HTMLSelectElement>('Mentor').value).toBe('42')
})

it('previews the selected saved email for an eligible learner and displays escaped copy', async () => {
  const template = { id: 10, template_key: 'welcome', name: 'Welcome note', version: 1, cohort_id: null,
    archived_at: null, selectable: true, variants: [], recipient_local_send_window: true }
  vi.spyOn(api, 'getCohortEmailConfiguration').mockResolvedValue({
    data: { ...draft, templates: [template] },
    error: null,
  })
  const learners = vi.spyOn(api, 'getCohortEmailPreviewRecipients').mockResolvedValue({
    data: { recipients: [{ user_id: 9, name: 'Demo Ada', pending: true }] }, error: null,
  })
  const preview = vi.spyOn(api, 'previewCohortEmail').mockResolvedValue({
    data: { subject: 'Hello &lt;Ada&gt;', body: '<img src=x onerror=alert(1)>See <a href="https://example.test/dashboard">class</a>',
      footer: '<p><a href="/profile?school_slug=west#cohort-email-preference">Manage school email preferences</a></p>',
      signature: { name: 'Casey <Coach>', title: 'Lead instructor' },
      timing: { status: 'frozen', send_at: '2027-03-14T23:00:00Z', send_zone: 'Pacific/Guam',
        school_zone: 'America/Chicago', school_fallback: false, target_date: '2027-03-15',
        cutoff_at: '2027-03-15T14:00:00Z', linked_lesson_access: 'locked' } },
    error: null,
  })
  await act(async () => root.render(
    <MemoryRouter><CohortEmailSetupPanel cohortId={17} canEdit={false} /></MemoryRouter>,
  ))
  await select('Email to preview', 'template:welcome')
  expect(learners).toHaveBeenCalledWith(17, { template_key: 'welcome' }, expect.any(AbortSignal))
  expect(button('Send test to me')).toBeUndefined()
  expect(control<HTMLSelectElement>('Learner').textContent).toContain('Demo Ada (pending invitation)')
  await select('Learner', '9')
  await act(async () => button('Preview for learner').click())
  expect(preview).toHaveBeenCalledWith(17, { template_key: 'welcome', recipient_user_id: 9 })
  expect(host.textContent).toContain('Subject Hello <Ada>')
  expect(host.textContent).toContain('Saved send plan')
  expect(host.textContent).toContain('Local time · Pacific/Guam')
  expect(host.textContent).toContain('School time · America/Chicago')
  expect(host.textContent).toContain('GMT+10')
  expect(host.textContent).toContain('GMT-5')
  expect(host.textContent).toContain('The linked lesson will be locked at the planned send time.')
  expect(host.textContent).toContain('Casey <Coach>')
  expect(host.textContent).toContain('Lead instructor')
  expect(host.querySelector('[aria-live="polite"] a')?.getAttribute('href')).toBe('https://example.test/dashboard')
  expect(host.querySelector('[aria-live="polite"] img')).toBeNull()
  expect(host.querySelector('[aria-live="polite"] a[href^="/profile"]')?.getAttribute('href'))
    .toBe('/profile?school_slug=west#cohort-email-preference')

  preview.mockResolvedValue({ data: { subject: 'Hello Ada', footer: '<p>This is essential class information.</p>', body: 'See you soon.\n\nCasey &lt;Coach&gt;\nLead instructor',
    signature: { name: null, title: null } }, error: null })
  await act(async () => button('Preview for learner').click())
  const previewCard = host.querySelector('[aria-live="polite"]')!
  expect(previewCard.textContent?.match(/Casey <Coach>/g)).toHaveLength(1)
  expect(previewCard.textContent?.match(/Lead instructor/g)).toHaveLength(1)
  expect(previewCard.querySelector('div:empty, p:empty')).toBeNull()
  expect(previewCard.textContent).toContain('This is essential class information.')

  preview.mockResolvedValue({
    data: { subject: 'Hello Ada', body: 'See you soon.', footer: '<p>This is essential class information.</p>', signature: { name: null, title: null },
      timing: { status: 'unresolved_date', send_at: null, send_zone: 'America/Chicago',
        school_zone: 'America/Chicago', school_fallback: false, target_date: null,
        cutoff_at: null, linked_lesson_access: null } },
    error: null,
  })
  await act(async () => button('Preview for learner').click())
  const unresolvedPreview = host.querySelector('[aria-live="polite"]')?.textContent
  expect(unresolvedPreview).toContain('The send date is unresolved.')
  expect(unresolvedPreview).not.toContain('after the triggering event')

  preview.mockResolvedValue({
    data: {
      subject: 'Hello Ada', body: 'Start: March 20, 2027', footer: '<p>This is essential class information.</p>',
      signature: { name: null, title: null },
      timing: {
        status: 'projected', send_at: '2027-03-15T16:00:00Z', send_zone: 'America/Los_Angeles',
        school_zone: 'America/Chicago', school_fallback: false, target_date: '2027-03-13',
        cutoff_at: '2027-03-16T07:00:00Z', linked_lesson_access: null,
        trigger_event: 'purchase_fulfillment', trigger_date: '2027-03-10',
        trigger_zone: 'America/Los_Angeles', personal_start_date: '2027-03-20',
      },
    },
    error: null,
  })
  await act(async () => button('Preview for learner').click())
  const personalPreview = host.querySelector('[aria-live="polite"]')?.textContent
  expect(personalPreview).toContain('Purchase fulfillment trigger · America/Los_Angeles')
  expect(personalPreview).toContain('In-app personal start · America/Chicago')
  expect(personalPreview).toContain('Mar 10, 2027')
  expect(personalPreview).toContain('Mar 20, 2027')

  preview.mockResolvedValue({
    data: {
      subject: 'Hello Ada', body: 'Start: March 20, 2027', footer: '<p>This is essential class information.</p>',
      signature: { name: null, title: null },
      timing: {
        status: 'awaiting_event', send_at: null, send_zone: 'America/Los_Angeles',
        school_zone: 'America/Chicago', school_fallback: false, target_date: null,
        cutoff_at: null, linked_lesson_access: null,
        trigger_event: 'first_course_open', trigger_date: null,
        trigger_zone: 'America/Los_Angeles', personal_start_date: '2027-03-20',
      },
    },
    error: null,
  })
  await act(async () => button('Preview for learner').click())
  const awaitingPersonal = host.querySelector('[aria-live="polite"]')?.textContent
  expect(awaitingPersonal).toContain('Awaiting personal start event')
  expect(awaitingPersonal).toContain('First course open trigger · America/Los_Angeles')
  expect(awaitingPersonal).toContain('Awaiting first course open')
  expect(awaitingPersonal).toContain('In-app personal start · America/Chicago')
  expect(awaitingPersonal).toContain('Mar 20, 2027')
})

it('sends the selected template without choosing a learner and refreshes a refused quota', async () => {
  const template = { id: 10, template_key: 'welcome', name: 'Welcome note', version: 1, cohort_id: null,
    archived_at: null, selectable: true, variants: [], recipient_local_send_window: true }
  const inbox = { recipient_email: 'sample-admin@example.test', admin_remaining: 1, school_remaining: 10, retry_after: 0 }
  const message = 'Test email limit reached. Try again after your quota resets.'
  vi.spyOn(api, 'getCohortEmailPreviewRecipients').mockResolvedValue({ data: { recipients: [] }, error: null })
  vi.spyOn(api, 'getCohortEmailTestStatus')
    .mockResolvedValueOnce({ data: inbox, error: null })
    .mockResolvedValueOnce({ data: { ...inbox, admin_remaining: 0, retry_after: 300 }, error: null })
  const send = vi.spyOn(api, 'sendCohortEmailTest').mockResolvedValue({ data: null, error: message, status: 429 })

  await openDraft({ ...draft, templates: [template] })
  await select('Email to preview', 'template:welcome')
  expect(host.textContent).toContain(inbox.recipient_email)
  expect(host.textContent).toContain('1 for you in this school')
  await act(async () => button('Send test to me').click())
  expect(send).toHaveBeenCalledExactlyOnceWith(17, { template_key: 'welcome' })
  expect(host.querySelector('[role="alert"]')?.textContent).toBe(message)
  expect(host.textContent).toContain('0 for you in this school')
  expect(button('Send test to me').disabled).toBe(true)
})

it.each([true, false])('clears test-send feedback on template change when success is %s', async (success) => {
  const template = { id: 10, template_key: 'welcome', name: 'Welcome note', version: 1, cohort_id: null,
    archived_at: null, selectable: true, variants: [], recipient_local_send_window: true }
  const reminder = { ...template, id: 11, template_key: 'reminder', name: 'Reminder' }
  const inbox = { recipient_email: 'sample-admin@example.test', admin_remaining: 2, school_remaining: 10, retry_after: 0 }
  const message = success ? `Test sent to ${inbox.recipient_email}.` : 'Could not send the test email.'
  vi.spyOn(api, 'getCohortEmailPreviewRecipients').mockResolvedValue({ data: { recipients: [] }, error: null })
  vi.spyOn(api, 'getCohortEmailTestStatus').mockResolvedValue({ data: inbox, error: null })
  vi.spyOn(api, 'sendCohortEmailTest').mockResolvedValue(success
    ? { data: inbox, error: null }
    : { data: null, error: message, status: 503 })

  await openDraft({ ...draft, templates: [template, reminder] })
  await select('Email to preview', 'template:welcome')
  await act(async () => button('Send test to me').click())
  expect(host.textContent).toContain(message)
  await select('Email to preview', 'template:reminder')
  expect(host.textContent).not.toContain(message)
})

it('updates the allowance without showing feedback for a send from the previous template', async () => {
  const template = { id: 10, template_key: 'welcome', name: 'Welcome note', version: 1, cohort_id: null,
    archived_at: null, selectable: true, variants: [], recipient_local_send_window: true }
  const reminder = { ...template, id: 11, template_key: 'reminder', name: 'Reminder' }
  const inbox = { recipient_email: 'sample-admin@example.test', admin_remaining: 2, school_remaining: 10, retry_after: 0 }
  const updated = { ...inbox, admin_remaining: 1, school_remaining: 9 }
  let resolveSend!: (result: Awaited<ReturnType<typeof api.sendCohortEmailTest>>) => void
  const pending = new Promise<Awaited<ReturnType<typeof api.sendCohortEmailTest>>>((resolve) => { resolveSend = resolve })
  vi.spyOn(api, 'getCohortEmailPreviewRecipients').mockResolvedValue({ data: { recipients: [] }, error: null })
  vi.spyOn(api, 'getCohortEmailTestStatus').mockResolvedValue({ data: inbox, error: null })
  vi.spyOn(api, 'sendCohortEmailTest').mockReturnValue(pending)

  await openDraft({ ...draft, templates: [template, reminder] })
  await select('Email to preview', 'template:welcome')
  await act(async () => button('Send test to me').click())
  await select('Email to preview', 'template:reminder')
  expect(button('Sending test…').disabled).toBe(true)

  await act(async () => resolveSend({ data: updated, error: null }))
  expect(host.textContent).toContain('1 for you in this school')
  expect(host.textContent).not.toContain('Test sent to')
  expect(button('Send test to me').disabled).toBe(false)
})
