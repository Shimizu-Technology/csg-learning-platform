// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { ConfirmProvider } from '../../../contexts/ConfirmContext'
import { EmailTemplateEditor } from './EmailTemplateEditor'
import { EmailTemplateLibrary } from './EmailTemplateLibrary'
import { SchoolEmailAuthoringDefaults } from './SchoolEmailAuthoringDefaults'
import { initialTemplate, type SchoolDefaults, type TemplateVersion } from './templateAuthoring'

const api = vi.hoisted(() => ({
  archiveCohortEmailTemplate: vi.fn(),
  getCohortEmailTemplates: vi.fn(),
  saveCohortEmailSettings: vi.fn(),
  saveCohortEmailTemplate: vi.fn(),
  validateCohortEmailTemplate: vi.fn(),
}))
vi.mock('../../../lib/api', () => ({ api }))

const defaults: SchoolDefaults = {
  roles: { school: { label: 'School' }, lead_instructor: { label: 'Lead instructor' }, mentor: { label: 'Mentor' } },
  field_alias_bindings: { instructor_name: 'mentor' },
}
const warning = {
  path: 'rules.trigger.event', code: 'first_open_access_help',
  message: 'Learners who never open the course will not receive this email from the first course open trigger.',
}
const version: TemplateVersion = {
  ...initialTemplate(), id: 10, template_key: 'welcome', version: 1,
  name: 'Welcome', subject: 'Hello', body: 'Welcome to class.',
  cohort_id: null, archived_at: null, created_at: '2026-12-04T01:00:00Z', validation_errors: [], warnings: [],
}

let host: HTMLDivElement
let root: Root
beforeEach(() => {
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
  vi.useFakeTimers()
  vi.resetAllMocks()
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})
afterEach(() => {
  act(() => root.unmount())
  host.remove()
  vi.useRealTimers()
  vi.unstubAllGlobals()
})

function select(label: string, value: string) {
  const field = [...host.querySelectorAll('label')].find(item => item.firstElementChild?.textContent === label)
  const control = field?.querySelector('select')
  expect(control).toBeDefined()
  act(() => {
    control!.value = value
    control!.dispatchEvent(new Event('change', { bubbles: true }))
  })
  return control!
}

function textControl(label: string) {
  const field = [...host.querySelectorAll('label')].find(item => item.firstElementChild?.textContent === label)
  return field!.querySelector<HTMLInputElement | HTMLTextAreaElement>('input, textarea')!
}

function input(label: string, value: string) {
  const control = textControl(label)
  act(() => {
    Object.getOwnPropertyDescriptor(Object.getPrototypeOf(control), 'value')!.set!.call(control, value)
    control.dispatchEvent(new Event('input', { bubbles: true }))
  })
  return control
}

async function click(label: string) {
  const button = [...host.querySelectorAll('button')].find(item =>
    (item.getAttribute('aria-label') ?? item.textContent?.trim()) === label)!
  await act(async () => button.click())
}

async function validateDraft() {
  await act(async () => vi.advanceTimersByTimeAsync(400))
}

it('explains automatic and inline signatures for the main and variant bodies', async () => {
  await act(async () => root.render(<EmailTemplateEditor version={{ ...version, rules: {
    ...version.rules, variants: [{
      key: 'started', progress_filter: 'started', category: 'optional', enabled: true, subject: 'Hello', body: 'Welcome.',
    }],
  } }} fields={[]} roles={defaults.roles} onSaved={vi.fn()} onClose={vi.fn()} />))

  for (const label of ['Body', 'Variant body']) {
    const description = document.getElementById(textControl(label).getAttribute('aria-describedby') ?? '')
    expect(description).not.toBeNull()
    expect(description?.textContent).toContain('The sender’s signature is added at the end unless the last non-blank line contains')
    expect(description?.textContent).toContain('{sender_name} or {sender_title}')
  }
})

it('allows blank copy in a disabled variant and requires it when re-enabled', async () => {
  api.saveCohortEmailTemplate.mockResolvedValue({ data: version })
  await act(async () => root.render(<EmailTemplateEditor version={{ ...version, rules: {
    ...version.rules, variants: [{
      key: 'started', progress_filter: 'started', category: 'optional', enabled: false, subject: '', body: '',
    }],
  } }} fields={[]} roles={defaults.roles} onSaved={vi.fn()} onClose={vi.fn()} />))
  expect(textControl('Variant subject').required).toBe(false)
  expect(textControl('Variant body').required).toBe(false)
  await click('Save new version')
  expect(api.saveCohortEmailTemplate).toHaveBeenCalledOnce()

  const enabled = [...host.querySelectorAll('label')].find(item => item.textContent?.trim() === 'Use this variant')!
  act(() => enabled.querySelector('input')!.click())
  expect(textControl('Variant subject').validity.valueMissing).toBe(true)
  expect(textControl('Variant body').validity.valueMissing).toBe(true)
  await click('Save new version')
  expect(api.saveCohortEmailTemplate).toHaveBeenCalledOnce()
})

it('validates raw copy and hides blank errors until the corresponding fields are edited', async () => {
  api.validateCohortEmailTemplate.mockResolvedValue({ data: {
    validation_errors: ['name', 'subject', 'body'].map(path => ({
      path, code: 'invalid_structure', message: `${path} can't be blank.`,
    })),
    warnings: [],
  } })
  await act(async () => root.render(<EmailTemplateEditor fields={[]} roles={defaults.roles} onSaved={vi.fn()} onClose={vi.fn()} />))

  await validateDraft()
  expect(api.validateCohortEmailTemplate).toHaveBeenLastCalledWith(expect.objectContaining({
    name: '', subject: '', body: '',
  }), expect.any(AbortSignal))
  expect(host.textContent).not.toContain("can't be blank")

  input('Template name', '  ')
  input('Subject', ' ')
  expect(host.textContent).not.toContain("can't be blank")
  await validateDraft()
  expect(api.validateCohortEmailTemplate).toHaveBeenLastCalledWith(expect.objectContaining({
    name: '  ', subject: ' ', body: '',
  }), expect.any(AbortSignal))
  expect(host.textContent).toContain("name can't be blank")
  expect(host.textContent).toContain("subject can't be blank")
  expect(host.textContent).not.toContain("body can't be blank")

  input('Body', 'Copy')
  input('Body', '')
  await validateDraft()
  expect(host.textContent).toContain("body can't be blank")
})

it('clears stale feedback on validation failure and recovers on a successful request', async () => {
  const validationError = { path: 'body', code: 'unknown_field', message: 'Unknown field {missing}.' }
  api.validateCohortEmailTemplate
    .mockResolvedValueOnce({ data: { validation_errors: [validationError], warnings: [warning] } })
    .mockResolvedValueOnce({ data: null, error: 'Network request failed' })
    .mockRejectedValueOnce(new Error('Validation request rejected'))
    .mockResolvedValueOnce({ data: { validation_errors: [], warnings: [] } })
  await act(async () => root.render(<EmailTemplateEditor version={version}
    fields={[]} roles={defaults.roles} onSaved={vi.fn()} onClose={vi.fn()} />))

  await validateDraft()
  expect(host.textContent).toContain(validationError.message)
  expect(host.textContent).toContain(warning.message)

  input('Body', 'Updated draft.')
  await validateDraft()
  expect(host.textContent).toContain('Could not validate the current draft')
  expect(host.textContent).not.toContain(validationError.message)
  expect(host.textContent).not.toContain(warning.message)

  input('Body', 'Try again.')
  await validateDraft()
  expect(host.textContent).toContain('Could not validate the current draft')

  input('Body', 'Ready to review.')
  await validateDraft()
  expect(host.textContent).not.toContain('Could not validate the current draft')
})

it('keeps a cleared offset missing and saves an explicit zero', async () => {
  api.validateCohortEmailTemplate.mockResolvedValue({ data: { validation_errors: [], warnings: [] } })
  api.saveCohortEmailTemplate.mockResolvedValue({ data: version })
  await act(async () => root.render(<EmailTemplateEditor version={version}
    fields={[]} roles={defaults.roles} onSaved={vi.fn()} onClose={vi.fn()} />))
  select('Trigger', 'personal_start')
  const days = input('Days after start', '')
  expect(days.value).toBe('')
  expect(days.validity.valueMissing).toBe(true)
  await click('Save new version')
  expect(api.saveCohortEmailTemplate).not.toHaveBeenCalled()
  await validateDraft()
  const latestDraft = api.validateCohortEmailTemplate.mock.lastCall![0]
  expect(JSON.parse(JSON.stringify(latestDraft)).rules.trigger).toEqual({
    kind: 'personal_start', event: 'purchase_fulfillment',
  })

  input('Days after start', '0')
  expect(days.validity.valid).toBe(true)
  await click('Save new version')
  expect(api.saveCohortEmailTemplate).toHaveBeenCalledWith(expect.objectContaining({
    rules: expect.objectContaining({ trigger: { kind: 'personal_start', event: 'purchase_fulfillment', offset_days: 0 } }),
  }))
})

const otherVersion = { ...version, id: 20, template_key: 'reminder', name: 'Reminder', subject: 'Remember class' }

async function renderLibrary() {
  api.getCohortEmailTemplates.mockResolvedValue({ data: {
    templates: [version, otherVersion], school_defaults: defaults, merge_field_catalog: [],
  } })
  await act(async () => root.render(<ConfirmProvider><EmailTemplateLibrary /></ConfirmProvider>))
}

// A closing modal leaves an inert copy without the dialog role while it animates out.
const openDialog = () => document.body.querySelector('[role="dialog"]')

async function clickInDialog(label: string) {
  const button = [...(openDialog()?.querySelectorAll('button') ?? [])].find(item => item.textContent?.trim() === label)
  expect(button).toBeDefined()
  await act(async () => button!.click())
}

it.each(['Reminder', 'Welcome'])('keeps the draft when the admin opens %s before an earlier save completes', async name => {
  let finishSave!: (result: { data: TemplateVersion }) => void
  api.saveCohortEmailTemplate.mockReturnValue(new Promise(resolve => { finishSave = resolve }))
  await renderLibrary()
  await click('Edit Welcome')
  await click('Save new version')
  if (name === 'Welcome') await click('Edit Reminder')
  await click(`Edit ${name}`)
  input('Subject', 'My unsaved subject')

  await act(async () => finishSave({ data: { ...version, id: 11, version: 2 } }))
  expect(textControl('Template name').value).toBe(name)
  expect(textControl('Subject').value).toBe('My unsaved subject')
  expect(host.textContent).toContain('Welcome saved as version 2')
})

it.each(['Reminder', 'Welcome'])('closes the editor after archiving Welcome only if it now shows Welcome (%s)', async name => {
  let finishArchive!: (result: { data: TemplateVersion }) => void
  api.archiveCohortEmailTemplate.mockReturnValue(new Promise(resolve => { finishArchive = resolve }))
  await renderLibrary()
  await click(name === 'Welcome' ? 'Edit Reminder' : 'Edit Welcome')
  await click('Archive Welcome')
  await click('Confirm archive')
  await click(`Edit ${name}`)
  input('Subject', 'My unsaved subject')
  api.getCohortEmailTemplates.mockResolvedValue({ data: {
    templates: [otherVersion], school_defaults: defaults, merge_field_catalog: [],
  } })

  await act(async () => finishArchive({ data: { ...version, archived_at: '2026-12-04T01:00:01Z' } }))
  if (name === 'Welcome') {
    expect(host.querySelector('[aria-label="Template editor"]')).toBeNull()
  } else {
    expect(textControl('Template name').value).toBe('Reminder')
    expect(textControl('Subject').value).toBe('My unsaved subject')
  }
})

it('starts a progress follow-up three days after the start with the optional Great start variant on', async () => {
  api.validateCohortEmailTemplate.mockResolvedValue({ data: { validation_errors: [], warnings: [] } })
  api.saveCohortEmailTemplate.mockResolvedValue({ data: { ...version, id: 30, template_key: 'progress-follow-up', name: 'Progress follow-up' } })
  await renderLibrary()
  await click('New progress follow-up')

  expect(textControl('Template name').value).toBe('Progress follow-up')
  expect(textControl('Day offset (negative for before)').value).toBe('3')
  expect(textControl('Variant subject').value).toBe('Great start in {cohort_name}')
  const enabled = [...host.querySelectorAll('label')].find(item => item.textContent?.trim() === 'Use this variant')!
  expect(enabled.querySelector('input')!.checked).toBe(true)

  select('Date anchor', 'phase_start')
  input('Phase key', 'prework')
  expect(textControl('Day offset (negative for before)').value).toBe('3')
  select('Trigger', 'personal_start')
  expect(textControl('Days after start').value).toBe('3')
  select('Trigger', 'date_offset')
  input('Day offset (negative for before)', '4')
  act(() => enabled.querySelector('input')!.click())
  await click('Save draft')
  expect(api.saveCohortEmailTemplate).toHaveBeenCalledWith(expect.objectContaining({
    name: 'Progress follow-up', template_key: undefined,
    rules: expect.objectContaining({
      category: 'required_logistics',
      trigger: { kind: 'date_offset', anchor: 'cohort_start', offset_days: 4 },
      variants: [expect.objectContaining({ key: 'great_start', progress_filter: 'started', category: 'optional', enabled: false })],
    }),
  }))
  expect(host.textContent).toContain('Progress follow-up saved as version 1')
})

it('asks before a different template or starter replaces unsaved edits', async () => {
  api.validateCohortEmailTemplate.mockResolvedValue({ data: { validation_errors: [], warnings: [] } })
  await renderLibrary()
  await click('New template')
  await click('New progress follow-up')
  expect(openDialog()).toBeNull()
  expect(textControl('Template name').value).toBe('Progress follow-up')

  input('Subject', 'My unsaved subject')
  await click('New template')
  expect(openDialog()?.textContent).toContain('Discard unsaved template changes?')
  await clickInDialog('Keep editing')
  expect(textControl('Template name').value).toBe('Progress follow-up')
  expect(textControl('Subject').value).toBe('My unsaved subject')

  await click('Edit Reminder')
  await clickInDialog('Discard changes')
  expect(textControl('Template name').value).toBe('Reminder')
  input('Subject', 'Another draft')
  await click('Edit Reminder')
  expect(openDialog()).toBeNull()
  expect(textControl('Subject').value).toBe('Another draft')
  await click('New progress follow-up')
  await clickInDialog('Discard changes')
  expect(textControl('Template name').value).toBe('Progress follow-up')
  expect(textControl('Subject').value).toBe('Need help getting started in {cohort_name}?')
})

it('keeps a saved progress follow-up open when the admin edits that template from the list', async () => {
  api.validateCohortEmailTemplate.mockResolvedValue({ data: { validation_errors: [], warnings: [] } })
  api.saveCohortEmailTemplate.mockResolvedValue({ data: { ...version, id: 30, template_key: 'progress-follow-up', name: 'Progress follow-up' } })
  await renderLibrary()
  await click('New progress follow-up')
  await click('Save draft')
  expect(host.textContent).toContain('Progress follow-up saved as version 1')

  input('Subject', 'My unsaved subject')
  await click('Edit Progress follow-up')
  expect(openDialog()).toBeNull()
  expect(textControl('Subject').value).toBe('My unsaved subject')
})

it('shows live copy and structure errors together and updates warnings with the response', async () => {
  api.validateCohortEmailTemplate
    .mockResolvedValueOnce({ data: { validation_errors: [
      { path: 'rules', code: 'invalid_structure', message: 'Progress scope is invalid.' },
      { path: 'body', code: 'unknown_field', message: 'Unknown field {missing}.' },
    ], warnings: [warning] } })
    .mockResolvedValueOnce({ data: { validation_errors: [
      { path: 'rules', code: 'invalid_structure', message: 'Progress scope is invalid.' },
    ], warnings: [] } })
  const onSaved = vi.fn()
  await act(async () => root.render(<EmailTemplateEditor version={{ ...version, body: 'Hello {missing}.' }}
    fields={[]} roles={defaults.roles} onSaved={onSaved} onClose={vi.fn()} />))
  select('Progress scope', 'phase')
  await act(async () => vi.advanceTimersByTimeAsync(400))
  expect(api.validateCohortEmailTemplate).toHaveBeenCalledWith(expect.objectContaining({
    body: 'Hello {missing}.', rules: expect.objectContaining({ progress_scope: { kind: 'phase', phase_key: '' } }),
  }), expect.any(AbortSignal))
  expect(host.textContent).toContain('Progress scope is invalid.')
  expect(host.textContent).toContain('Unknown field {missing}.')
  expect(host.textContent).toContain(warning.message)

  const body = host.querySelector('textarea')!
  act(() => {
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(body, 'Hello there.')
    body.dispatchEvent(new Event('input', { bubbles: true }))
  })
  await act(async () => vi.advanceTimersByTimeAsync(400))
  expect(host.textContent).toContain('Progress scope is invalid.')
  expect(host.textContent).not.toContain('Unknown field')
  expect(host.textContent).not.toContain(warning.message)
})

it('resets catch-up and cutoff on manual, sends the loaded version, and shows the stale response', async () => {
  const error = 'This email template changed after this screen was opened. Refresh the latest version before saving.'
  api.saveCohortEmailTemplate.mockResolvedValue({ data: null, error, errorCode: 'stale_resource', status: 409 })
  const onSaved = vi.fn()
  await act(async () => root.render(<EmailTemplateEditor version={{ ...version, warnings: [warning], rules: {
    ...version.rules, trigger: { kind: 'first_enrollment' }, late_joiner_policy: 'catch_up',
    validity: { kind: 'phase_week_end', phase_key: 'intro', week: 1 },
    variants: [{
      key: 'access', progress_filter: 'not_started', enabled: true, category: 'required_logistics',
      subject: 'Need help?', body: 'Welcome to class.',
    }],
  } }} fields={[]} roles={defaults.roles} onSaved={onSaved} onClose={vi.fn()} />))
  expect(host.textContent).toContain(warning.message)
  expect(host.textContent).toContain('Variant subject')
  expect(host.textContent).toContain('Variant body')
  select('Trigger', 'manual')
  expect(host.textContent).not.toContain('Catch up late joiners')
  expect(host.textContent).not.toContain('Send cutoff')

  await act(async () => host.querySelector<HTMLButtonElement>('button[type=submit]')!.click())
  expect(api.saveCohortEmailTemplate).toHaveBeenCalledWith(expect.objectContaining({
    template_key: 'welcome', base_version: 1, rules: expect.objectContaining({
      trigger: { kind: 'manual' }, late_joiner_policy: 'skip', validity: { kind: 'first_eligible_day' },
    }),
  }))
  expect(host.querySelector('[role=alert]')?.textContent).toBe(error)
  expect(onSaved).not.toHaveBeenCalled()
})

it('shows the resolved role after resetting a field alias to its default', async () => {
  api.saveCohortEmailSettings.mockResolvedValue({ data: {} })
  const updated = { ...defaults, field_alias_bindings: { instructor_name: 'lead_instructor' } }
  const render = (settings: SchoolDefaults) => root.render(
    <SchoolEmailAuthoringDefaults defaults={settings} onSaved={vi.fn()} />,
  )
  await act(async () => render(defaults))
  const control = select('Use sender role', '')
  await act(async () => control.form!.querySelector<HTMLButtonElement>('button[type=submit]')!.click())
  expect(api.saveCohortEmailSettings).toHaveBeenCalledWith({ defaults: { field_alias_bindings: { instructor_name: null } } })
  await act(async () => render(updated))
  expect([...host.querySelectorAll('select')].at(-1)?.value).toBe('lead_instructor')
})

it('asks before Close editor drops unsaved edits and closes without asking when nothing changed', async () => {
  api.validateCohortEmailTemplate.mockResolvedValue({ data: { validation_errors: [], warnings: [] } })
  await renderLibrary()
  await click('Edit Welcome')
  await click('Close editor')
  expect(openDialog()).toBeNull()
  expect(host.querySelector('[aria-label="Template editor"]')).toBeNull()

  await click('Edit Welcome')
  input('Subject', 'My unsaved subject')
  await click('Close editor')
  expect(openDialog()?.textContent).toContain('Discard unsaved template changes?')
  await clickInDialog('Keep editing')
  expect(textControl('Subject').value).toBe('My unsaved subject')

  await click('Close editor')
  await clickInDialog('Discard changes')
  expect(host.querySelector('[aria-label="Template editor"]')).toBeNull()
  await click('Edit Welcome')
  expect(textControl('Subject').value).toBe('Hello')
})

it('warns before save when the School sender can’t fill {sender_title} and adds a fallback on request', async () => {
  api.validateCohortEmailTemplate.mockResolvedValue({ data: { validation_errors: [], warnings: [] } })
  const signed = { ...version, body: 'See you soon.\n{sender_name}\n{sender_title}' }
  await act(async () => root.render(<EmailTemplateEditor version={signed} fields={[{ key: 'sender_title', label: 'Sender title' }]}
    roles={defaults.roles} onSaved={vi.fn()} onClose={vi.fn()} />))
  expect(host.textContent).toContain('The School sender has no title')
  expect(host.textContent).toContain('This template uses {sender_title}')

  await click('Add a fallback')
  expect(host.querySelector('details')?.open).toBe(true)
  input('Sender title', 'Admissions team')
  expect(host.textContent).not.toContain('The School sender has no title')

  select('Sender role', 'lead_instructor')
  input('Sender title', '')
  expect(host.textContent).not.toContain('The School sender has no title')
})

it('does not warn when the School role has a title or the body has no title field', async () => {
  api.validateCohortEmailTemplate.mockResolvedValue({ data: { validation_errors: [], warnings: [] } })
  const titled = { ...defaults.roles, school: { label: 'School', title: 'Admissions' } }
  await act(async () => root.render(<EmailTemplateEditor version={{ ...version, body: 'Hi.\n{sender_title}' }} fields={[]}
    roles={titled} onSaved={vi.fn()} onClose={vi.fn()} />))
  expect(host.textContent).not.toContain('The School sender has no title')
  await act(async () => root.render(<EmailTemplateEditor key="plain" version={{ ...version, body: 'Hi.\n{sender_name}' }} fields={[]}
    roles={defaults.roles} onSaved={vi.fn()} onClose={vi.fn()} />))
  expect(host.textContent).not.toContain('The School sender has no title')
})

it('disables selecting Staff on event-trigger templates and lets existing drafts turn Staff off', async () => {
  api.validateCohortEmailTemplate.mockResolvedValue({ data: { validation_errors: [], warnings: [] } })
  const staffCheckbox = () => [...host.querySelectorAll('label')]
    .find(item => item.textContent?.trim() === 'Staff')!
    .querySelector<HTMLInputElement>('input')!

  await act(async () => root.render(<EmailTemplateEditor version={version}
    fields={[]} roles={defaults.roles} onSaved={vi.fn()} onClose={vi.fn()} />))
  expect(staffCheckbox().disabled).toBe(false)
  expect(host.textContent).not.toContain('Event-triggered emails only send to learners, not staff.')

  for (const trigger of ['personal_start', 'first_enrollment', 'certificate_issued']) {
    select('Trigger', trigger)
    expect(staffCheckbox().disabled).toBe(true)
    expect(staffCheckbox().checked).toBe(false)
    expect(host.textContent).toContain('Event-triggered emails only send to learners, not staff.')
  }

  select('Trigger', 'date_offset')
  expect(staffCheckbox().disabled).toBe(false)
  expect(host.textContent).not.toContain('Event-triggered emails only send to learners, not staff.')

  // Existing draft with Staff already checked can uncheck it on an event trigger, after which it disables.
  act(() => staffCheckbox().click())
  expect(staffCheckbox().checked).toBe(true)
  select('Trigger', 'personal_start')
  expect(staffCheckbox().checked).toBe(true)
  expect(staffCheckbox().disabled).toBe(false)

  act(() => staffCheckbox().click())
  expect(staffCheckbox().checked).toBe(false)
  expect(staffCheckbox().disabled).toBe(true)
})
